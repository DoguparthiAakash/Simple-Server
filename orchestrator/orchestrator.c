/*
 * Simple-Server orchestrator — pure C port of the former Go orchestrator.
 *
 * Why C? The Go binary idles at 15–25 MB RSS because of the Go runtime and
 * GC. On a Raspberry Pi Zero 2 W (512 MB RAM shared with the GPU, the
 * sys-daemon and the kernel) that is waste: this C build serves the exact
 * same REST API from a single-threaded event loop and idles at ~1 MB RSS
 * with near-zero CPU. No Go toolchain is needed to build or deploy it.
 *
 * Endpoints (identical to the Go implementation, drop-in replacement):
 *   POST /api/v1/auth/login            -> session cookie + token
 *   GET  /api/v1/{vms,lxc,storage,network,sdn,ingress,vpc,namespaces,hardware,
 *        cluster/nodes,storage/vsan/disks,...}
 *   GET  /api/v1/metrics/history       -> one hour of sampled node health
 *   GET  /api/v1/metrics/stream        -> SSE feed, one sample every 5 s
 *   GET  /api/v1/store                 -> module catalog + installed state
 *   POST /api/v1/store/{name}/{install|remove|status}
 *
 * Auth: HMAC-SHA256 session tokens (base64url("user.expiry") + "." +
 * base64url(hmac)), simple_server_session cookie or Bearer header, raw
 * admin token accepted. Same token format as the Go version.
 *
 * Build: see Makefile (reuses the Mongoose source vendored in ui-c).
 * Compatible with Mongoose 7.x (tested against 7.14).
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "mongoose.h"

/* Build version: injected with -DSS_VERSION="..." by the Makefile; the
   default keeps hand-rolled `cc` builds self-describing. Exposed via
   GET /api/v1/version and GET /api/v1/health. */
#ifndef SS_VERSION
#define SS_VERSION "1.2.0"
#endif

/* ---------------- configuration (env, same vars as the Go version) ------- */

static struct {
  int http_port;
  char auth_token[128];   /* SIMPLE_SERVER_TOKEN, empty = auth disabled */
  char jwt_secret[256];   /* SIMPLE_SERVER_JWT_SECRET or derived from token */
  int max_conns;
  char data_dir[256];     /* SIMPLE_SERVER_DATA_DIR */
  char base_dir[256];     /* SIMPLE_SERVER_BASE_DIR (module store) */
} cfg;

static const char *env_str(const char *k, const char *def) {
  const char *v = getenv(k);
  return (v && v[0]) ? v : def;
}

/* Read a KEY=value config file (default /etc/simple-server.conf) into the
   process environment with setenv(3) in overwrite-never mode, so the same
   SIMPLE_SERVER_* variables keep working: real environment variables win,
   the config file provides system-wide defaults. Blank lines and #-comments
   are ignored; trailing whitespace is trimmed. Lines without '=' are skipped. */
static void load_config_file(void) {
  const char *p = getenv("SIMPLE_SERVER_CONFIG");
  const char *paths[] = {p && p[0] ? p : "/etc/simple-server.conf",
                         "simple-server.conf"};
  for (int i = 0; i < 2; i++) {
    FILE *f = fopen(paths[i], "r");
    if (f == NULL) continue;
    char line[512];
    int loaded = 0;
    while (fgets(line, sizeof(line), f)) {
      char *s = line;
      while (*s == ' ' || *s == '\t') s++;
      if (*s == '#' || *s == '\n' || *s == '\0') continue;
      char *eq = strchr(s, '=');
      if (eq == NULL) continue;
      *eq = '\0';
      char *k = s, *v = eq + 1;
      char *e = v + strlen(v);
      while (e > v && (e[-1] == '\n' || e[-1] == '\r' || e[-1] == ' ' ||
                       e[-1] == '\t')) *--e = '\0';
      while (*v == ' ' || *v == '\t') v++;
      char *ke = k + strlen(k);
      while (ke > k && (ke[-1] == ' ' || ke[-1] == '\t')) *--ke = '\0';
      if (k[0] == '\0' || v[0] == '\0') continue;
      if (getenv(k) == NULL) { setenv(k, v, 0); loaded++; }
    }
    fclose(f);
    if (loaded > 0)
      fprintf(stderr, "config: loaded %d settings from %s\n", loaded, paths[i]);
    break;
  }
}

static void load_config(void) {
  load_config_file();
  cfg.http_port = atoi(env_str("SIMPLE_SERVER_PORT", "8081"));
  cfg.max_conns = atoi(env_str("SIMPLE_SERVER_MAX_CONNS", "32"));
  snprintf(cfg.auth_token, sizeof(cfg.auth_token), "%s",
           getenv("SIMPLE_SERVER_TOKEN") ? getenv("SIMPLE_SERVER_TOKEN") : "");
  snprintf(cfg.jwt_secret, sizeof(cfg.jwt_secret), "%s",
           getenv("SIMPLE_SERVER_JWT_SECRET")
               ? getenv("SIMPLE_SERVER_JWT_SECRET") : "");
  snprintf(cfg.data_dir, sizeof(cfg.data_dir), "%s",
           env_str("SIMPLE_SERVER_DATA_DIR", "/var/lib/simple-server"));
  snprintf(cfg.base_dir, sizeof(cfg.base_dir), "%s",
           env_str("SIMPLE_SERVER_BASE_DIR", "/etc/simple-server"));
  if (cfg.jwt_secret[0] == '\0' && cfg.auth_token[0] != '\0') {
    /* Same derivation as the Go version so login works out of the box. */
    snprintf(cfg.jwt_secret, sizeof(cfg.jwt_secret), "%s:simple-server",
             cfg.auth_token);
  }
}

/* ---------------- tiny utils --------------------------------------------- */

static long now_unix(void) { return (long) time(NULL); }

static time_t s_boot_time; /* process start, for /api/v1/ping uptime */

static void http_log(const char *method, const char *uri, int status,
                     long micros) {
  fprintf(stderr, "%s %s -> %d (%ldus)\n", method, uri, status, micros);
}

/* Read a whole small file; caller frees. Returns NULL on error. */
static char *read_file(const char *path, long *len) {
  FILE *f = fopen(path, "rb");
  if (f == NULL) return NULL;
  fseek(f, 0, SEEK_END);
  *len = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (*len < 0 || *len > (1 << 20)) { fclose(f); return NULL; }
  char *buf = (char *) malloc((size_t) *len + 1);
  if (buf == NULL) { fclose(f); return NULL; }
  if (*len > 0 && fread(buf, 1, (size_t) *len, f) != (size_t) *len) {
    free(buf); fclose(f); return NULL;
  }
  buf[*len] = '\0';
  fclose(f);
  return buf;
}

/* Escape a C string into a JSON string body. */
static void json_escape(const char *in, char *out, size_t outsz) {
  size_t e = 0;
  for (const char *p = in; *p && e < outsz - 6; p++) {
    if (*p == '"' || *p == '\\') { out[e++] = '\\'; out[e++] = *p; continue; }
    if (*p == '\n') { out[e++] = '\\'; out[e++] = 'n'; continue; }
    if (*p == '\r') continue;
    if ((unsigned char) *p < 0x20) { out[e++] = ' '; continue; }
    out[e++] = *p;
  }
  out[e] = '\0';
}

/* ---------------- SHA-256 + HMAC-SHA256 (public-domain style, compact) ---- */

typedef struct { uint32_t s[8]; uint64_t n; uint8_t buf[64]; size_t len; } sha256_ctx;

static const uint32_t K256[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};

static uint32_t ror(uint32_t x, int r) { return (x >> r) | (x << (32 - r)); }

static void sha256_compress(sha256_ctx *c, const uint8_t *p) {
  uint32_t w[64], a, b, d, e, f, g, h, t1, t2;
  uint32_t cc = c->s[2];
  a = c->s[0]; b = c->s[1]; d = c->s[3]; e = c->s[4]; f = c->s[5]; g = c->s[6]; h = c->s[7];
  for (int i = 0; i < 16; i++)
    w[i] = ((uint32_t) p[i*4] << 24) | ((uint32_t) p[i*4+1] << 16) |
           ((uint32_t) p[i*4+2] << 8) | (uint32_t) p[i*4+3];
  for (int i = 16; i < 64; i++) {
    uint32_t s0 = ror(w[i-15],7) ^ ror(w[i-15],18) ^ (w[i-15] >> 3);
    uint32_t s1 = ror(w[i-2],17) ^ ror(w[i-2],19) ^ (w[i-2] >> 10);
    w[i] = w[i-16] + s0 + w[i-7] + s1;
  }
  for (int i = 0; i < 64; i++) {
    uint32_t S1 = ror(e,6) ^ ror(e,11) ^ ror(e,25);
    t1 = h + S1 + ((e & f) ^ (~e & g)) + K256[i] + w[i];
    uint32_t S0 = ror(a,2) ^ ror(a,13) ^ ror(a,22);
    t2 = S0 + ((a & b) ^ (a & cc) ^ (b & cc));
    h = g; g = f; f = e; e = d + t1; d = cc; cc = b; b = a; a = t1 + t2;
  }
  c->s[0] += a; c->s[1] += b; c->s[2] += cc; c->s[3] += d;
  c->s[4] += e; c->s[5] += f; c->s[6] += g; c->s[7] += h;
}

static void sha256_init(sha256_ctx *c) {
  c->s[0]=0x6a09e667;c->s[1]=0xbb67ae85;c->s[2]=0x3c6ef372;c->s[3]=0xa54ff53a;
  c->s[4]=0x510e527f;c->s[5]=0x9b05688c;c->s[6]=0x1f83d9ab;c->s[7]=0x5be0cd19;
  c->n = 0; c->len = 0;
}

static void sha256_update(sha256_ctx *c, const void *data, size_t n) {
  const uint8_t *p = (const uint8_t *) data;
  c->n += n;
  while (n > 0) {
    size_t k = 64 - c->len; if (k > n) k = n;
    memcpy(c->buf + c->len, p, k);
    c->len += k; p += k; n -= k;
    if (c->len == 64) { sha256_compress(c, c->buf); c->len = 0; }
  }
}

static void sha256_final(sha256_ctx *c, uint8_t out[32]) {
  uint64_t bits = c->n * 8;
  uint8_t pad = 0x80;
  sha256_update(c, &pad, 1);
  uint8_t z = 0;
  while (c->len != 56) sha256_update(c, &z, 1);
  uint8_t b[8];
  for (int i = 0; i < 8; i++) b[i] = (uint8_t) (bits >> (56 - i * 8));
  sha256_update(c, b, 8); /* does not overflow: buf holds exactly 64 */
  for (int i = 0; i < 8; i++) {
    out[i*4]   = (uint8_t) (c->s[i] >> 24); out[i*4+1] = (uint8_t) (c->s[i] >> 16);
    out[i*4+2] = (uint8_t) (c->s[i] >> 8);  out[i*4+3] = (uint8_t) (c->s[i]);
  }
}

static void hmac_sha256(const void *key, size_t klen, const char *msg,
                        size_t mlen, uint8_t out[32]) {
  uint8_t k[64], ipad[64], opad[64], kb[32];
  sha256_ctx c;
  if (klen > 64) {
    sha256_init(&c); sha256_update(&c, key, klen); sha256_final(&c, kb);
    key = kb; klen = 32;
  }
  memset(k, 0, sizeof(k));
  memcpy(k, key, klen);
  for (int i = 0; i < 64; i++) { ipad[i] = k[i] ^ 0x36; opad[i] = k[i] ^ 0x5c; }
  sha256_init(&c); sha256_update(&c, ipad, 64); sha256_update(&c, msg, mlen);
  sha256_final(&c, out);
  sha256_ctx c2; sha256_init(&c2);
  sha256_update(&c2, opad, 64); sha256_update(&c2, out, 32);
  sha256_final(&c2, out);
}

static void sha256_hex(const char *s, size_t n, char out[65]) {
  sha256_ctx c; sha256_init(&c); sha256_update(&c, s, n);
  uint8_t d[32]; sha256_final(&c, d);
  static const char *hx = "0123456789abcdef";
  for (int i = 0; i < 32; i++) {
    out[i*2] = hx[d[i] >> 4]; out[i*2+1] = hx[d[i] & 15];
  }
  out[64] = '\0';
}

/* base64url (RFC 4648, unpadded) encode. */
static const char *B64U = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
static void b64url_encode(const uint8_t *in, size_t n, char *out) {
  size_t o = 0;
  for (size_t i = 0; i < n; i += 3) {
    uint32_t v = (uint32_t) in[i] << 16;
    if (i + 1 < n) v |= (uint32_t) in[i+1] << 8;
    if (i + 2 < n) v |= (uint32_t) in[i+2];
    int rem = (int) (n - i);
    out[o++] = B64U[(v >> 18) & 63];
    out[o++] = B64U[(v >> 12) & 63];
    if (rem > 1) out[o++] = B64U[(v >> 6) & 63];
    if (rem > 2) out[o++] = B64U[v & 63];
  }
  out[o] = '\0';
}

/* base64url decode (unpadded); returns decoded length or -1. */
static int b64url_decode(const char *in, size_t n, uint8_t *out) {
  static int8_t T[256];
  static int init = 0;
  if (!init) {
    memset(T, -1, sizeof(T));
    for (int i = 0; i < 64; i++) T[(unsigned char) B64U[i]] = (int8_t) i;
    init = 1;
  }
  uint32_t v = 0; int bits = 0; size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    int8_t d = T[(unsigned char) in[i]];
    if (d < 0) return -1;
    v = (v << 6) | (uint32_t) d; bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out[o++] = (uint8_t) (v >> bits);
    }
  }
  return (int) o;
}

/* ---------------- user store (users.json, same format as Go) -------------- */

#define MAX_USERS 16
struct user { char name[64]; char pass_hash[65]; char salt[40]; };
static struct user s_users[MAX_USERS];
static int s_nusers = 0;
static char s_users_path[512];

static void db_save(void);

static void db_bootstrap(void) {
  struct stat st;
  if (stat(cfg.data_dir, &st) != 0) {
    if (mkdir(cfg.data_dir, 0700) != 0 && errno != EEXIST) {
      fprintf(stderr, "db: cannot create %s, falling back to ./data\n",
              cfg.data_dir);
      snprintf(cfg.data_dir, sizeof(cfg.data_dir), "data");
      mkdir(cfg.data_dir, 0700);
    }
  }
  snprintf(s_users_path, sizeof(s_users_path), "%s/users.json", cfg.data_dir);
  long len;
  char *data = read_file(s_users_path, &len);
  if (data == NULL) {
    /* First boot: create the initial admin from the environment. */
    const char *name = env_str("SIMPLE_SERVER_USER", "admin");
    const char *pass = env_str("SIMPLE_SERVER_PASSWORD", "admin");
    snprintf(s_users[0].name, sizeof(s_users[0].name), "%s", name);
    snprintf(s_users[0].salt, sizeof(s_users[0].salt), "%lx", (unsigned long) now_unix() * 1000003L);
    char raw[256];
    snprintf(raw, sizeof(raw), "%s:%s", s_users[0].salt, pass);
    sha256_hex(raw, strlen(raw), s_users[0].pass_hash);
    s_nusers = 1;
    db_save();
    fprintf(stderr, "db: bootstrapped user store with initial admin \"%s\"\n",
            name);
    return;
  }
  /* Parse [{"name":..,"pass_hash":..,"salt":..},...] with Mongoose JSON. */
  struct mg_str js = mg_str_n(data, (size_t) len);
  for (int i = 0; i < MAX_USERS; i++) {
    char path[48];
    snprintf(path, sizeof(path), "$[%d].name", i);
    char *n = mg_json_get_str(js, path);
    if (n == NULL) break;
    snprintf(path, sizeof(path), "$[%d].pass_hash", i);
    char *h = mg_json_get_str(js, path);
    snprintf(path, sizeof(path), "$[%d].salt", i);
    char *sa = mg_json_get_str(js, path);
    if (h == NULL || sa == NULL) { free(n); break; }
    snprintf(s_users[i].name, sizeof(s_users[i].name), "%s", n);
    snprintf(s_users[i].pass_hash, sizeof(s_users[i].pass_hash), "%s", h);
    snprintf(s_users[i].salt, sizeof(s_users[i].salt), "%s", sa);
    free(n); free(h); free(sa);
    s_nusers = i + 1;
  }
  free(data);
}

static void db_save(void);

static int db_check(const char *name, const char *pass) {
  for (int i = 0; i < s_nusers; i++) {
    if (strcmp(s_users[i].name, name) != 0) continue;
    char raw[300], hex[65];
    snprintf(raw, sizeof(raw), "%s:%s", s_users[i].salt, pass);
    sha256_hex(raw, strlen(raw), hex);
    return strcmp(hex, s_users[i].pass_hash) == 0;
  }
  return 0;
}

static void db_save(void) {
  FILE *f = fopen(s_users_path, "w");
  if (f == NULL) return;
  fprintf(f, "[");
  for (int i = 0; i < s_nusers; i++) {
    fprintf(f, "%s\n  {\"name\":\"%s\",\"pass_hash\":\"%s\",\"salt\":\"%s\"}",
            i ? "," : "", s_users[i].name, s_users[i].pass_hash, s_users[i].salt);
  }
  fprintf(f, "\n]\n");
  fclose(f);
  chmod(s_users_path, 0600);
}

/* ---------------- auth (same token format as Go) -------------------------- */

#define SESSION_TTL 86400

/* Sign: payload + "." + base64url(hmac(payload)). */
static void auth_sign(const char *payload, char *out, size_t outsz) {
  uint8_t mac[32]; char b64[64];
  hmac_sha256(cfg.jwt_secret, strlen(cfg.jwt_secret), payload, strlen(payload), mac);
  b64url_encode(mac, 32, b64);
  snprintf(out, outsz, "%s.%s", payload, b64);
}

static void auth_issue_token(const char *user, char *out, size_t outsz) {
  char payload[160];
  snprintf(payload, sizeof(payload), "%s.%ld", user, now_unix() + SESSION_TTL);
  auth_sign(payload, out, outsz);
}

/* Verify signature + expiry; writes user into out. Returns 1 on success. */
static int auth_verify_token(const char *tok, char *out, size_t outsz) {
  const char *dot = strrchr(tok, '.');
  if (dot == NULL || dot == tok || dot[1] == '\0') return 0;
  size_t plen = (size_t) (dot - tok);
  uint8_t mac[64];
  int n = b64url_decode(dot + 1, strlen(dot + 1), mac);
  if (n != 32) return 0;
  uint8_t want[32];
  hmac_sha256(cfg.jwt_secret, strlen(cfg.jwt_secret), tok, plen, want);
  if (memcmp(mac, want, 32) != 0) return 0;
  /* payload = "user.expiry" */
  const char *udot = memchr(tok, '.', plen);
  if (udot == NULL) return 0;
  long exp = atol(udot + 1);
  if (exp <= 0 || now_unix() > exp) return 0;
  size_t ulen = (size_t) (udot - tok);
  if (ulen >= outsz) ulen = outsz - 1;
  memcpy(out, tok, ulen); out[ulen] = '\0';
  return 1;
}

/* Extract the session token: Bearer header or session cookie. */
static int auth_token_of(struct mg_http_message *hm, char *tok, size_t toksz) {
  struct mg_str *h = mg_http_get_header(hm, "Authorization");
  if (h != NULL && h->len > 7 && memcmp(h->buf, "Bearer ", 7) == 0) {
    size_t n = h->len - 7;
    if (n >= toksz) n = toksz - 1;
    memcpy(tok, h->buf + 7, n); tok[n] = '\0';
    return 1;
  }
  struct mg_str *ck = mg_http_get_header(hm, "Cookie");
  if (ck != NULL) {
    const char *k = "simple_server_session=";
    const char *p = NULL;
    for (const char *q = ck->buf;
         (size_t) (q - ck->buf) + strlen(k) <= ck->len; q++) {
      if (memcmp(q, k, strlen(k)) == 0) { p = q + strlen(k); break; }
    }
    if (p != NULL) {
      size_t i = 0;
      /* The header is a view into the request buffer, NOT NUL-terminated:
         bound the copy by the header length, stop at ';' or space. */
      while (i < toksz - 1 && p[i] != ';' && p[i] != ' ' &&
             (size_t) (p + i - ck->buf) < ck->len) i++;
      memcpy(tok, p, i); tok[i] = '\0';
      return tok[0] != '\0';
    }
  }
  return 0;
}

/* StatusOK: valid signed token, or the raw admin token. */
static int auth_ok(struct mg_http_message *hm) {
  char tok[512];
  if (!auth_token_of(hm, tok, sizeof(tok))) return 0;
  if (cfg.auth_token[0] && strcmp(tok, cfg.auth_token) == 0) return 1;
  if (cfg.jwt_secret[0] == '\0') return 0;
  char user[128];
  return auth_verify_token(tok, user, sizeof(user));
}

/* Protected-route guard. Auth is disabled when no admin token is configured
   (dev mode), matching the Go RequireAuth behavior. */
static int auth_guard(struct mg_connection *c, struct mg_http_message *hm) {
  if (cfg.auth_token[0] == '\0' || cfg.jwt_secret[0] == '\0' || auth_ok(hm))
    return 1;
  mg_http_reply(c, 401, "Content-Type: application/json\r\n",
                "{\"error\":\"unauthorized\"}\n");
  return 0;
}

/* ---------------- metrics ring buffer ------------------------------------- */

struct sample {
  long t;
  double mem_pct, load1, temp_c, heap_mb;
  long procs, routines; /* routines: thread count of this process */
};

#define HIST_CAP 720
static struct sample s_hist[HIST_CAP];
static long s_hist_n = 0;

static double soc_temp_c(void) {
  static const char *paths[] = {"/sys/class/thermal/thermal_zone0/temp",
                                "/sys/devices/virtual/thermal/thermal_zone0/temp"};
  for (int i = 0; i < 2; i++) {
    FILE *f = fopen(paths[i], "r");
    if (f == NULL) continue;
    long mv = 0;
    if (fscanf(f, "%ld", &mv) == 1 && mv > 0) { fclose(f); return mv / 1000.0; }
    fclose(f);
  }
  return 0;
}

/* Process RSS in MB from /proc/self/statm (the Go version reported heap). */
static double self_rss_mb(void) {
  FILE *f = fopen("/proc/self/statm", "r");
  if (f == NULL) return 0;
  long tot = 0, rss = 0;
  if (fscanf(f, "%ld %ld", &tot, &rss) != 2) rss = 0;
  fclose(f);
  return rss * 4.0 / 1024.0; /* pages of 4 KB -> MB */
}

static int self_threads(void) {
  FILE *f = fopen("/proc/self/status", "r");
  if (f == NULL) return 1;
  char key[64];
  int val = 1, n = 1;
  while (fscanf(f, "%63s %d", key, &val) == 2) {
    if (strcmp(key, "Threads:") == 0) n = val;
    int ch;
    while ((ch = fgetc(f)) != '\n' && ch != EOF) {}
  }
  fclose(f);
  return n;
}

static void sample_now(struct sample *s) {
  double load1 = 0, mem_pct = 0;
  long procs = 0;
  FILE *f = fopen("/proc/loadavg", "r");
  if (f) {
    char f4[64] = "";
    if (fscanf(f, "%lf %*f %*f %63s", &load1, f4) < 1) load1 = 0;
    const char *slash = strchr(f4, '/');
    if (slash) procs = atol(slash + 1);
    fclose(f);
  }
  long total = 0, avail = 0;
  f = fopen("/proc/meminfo", "r");
  if (f) {
    char key[64]; long val;
    while (fscanf(f, "%63s %ld", key, &val) == 2) {
      if (strcmp(key, "MemTotal:") == 0) total = val;
      if (strcmp(key, "MemAvailable:") == 0) avail = val;
      int ch;
      while ((ch = fgetc(f)) != '\n' && ch != EOF) {}
    }
    fclose(f);
  }
  if (total > 0) mem_pct = (double) (total - avail) * 100.0 / (double) total;
  memset(s, 0, sizeof(*s));
  s->t = now_unix();
  s->mem_pct = mem_pct;
  s->load1 = load1;
  s->procs = procs;
  s->temp_c = soc_temp_c();
  s->heap_mb = self_rss_mb();
  s->routines = self_threads();
}

static void sampler_tick(void *arg) {
  (void) arg;
  struct sample s;
  sample_now(&s);
  s_hist[s_hist_n % HIST_CAP] = s;
  s_hist_n++;
}

static void sample_json(const struct sample *s, char *buf, size_t bufsz) {
  snprintf(buf, bufsz,
           "{\"t\":%ld,\"mem_pct\":%.1f,\"load1\":%.2f,\"temp_c\":%.1f,"
           "\"procs\":%ld,\"heap_mb\":%.2f,\"routines\":%ld}",
           s->t, s->mem_pct, s->load1, s->temp_c, s->procs, s->heap_mb,
           s->routines);
}

/* One hour of history: {"now":{...},"count":N,"samples":[...]} — the shape
   the web UI sparklines already consume. */
static void history_json(char *buf, size_t bufsz) {
  size_t off = 0;
  struct sample last;
  char one[256];
  long start = s_hist_n > HIST_CAP ? s_hist_n - HIST_CAP : 0;
  if (s_hist_n > start) last = s_hist[(s_hist_n - 1) % HIST_CAP];
  else { sample_now(&last); }
  sample_json(&last, one, sizeof(one));
  off += snprintf(buf + off, bufsz - off, "{\"now\":%s,\"count\":%ld,\"samples\":[",
                  one, s_hist_n - start);
  for (long i = start; i < s_hist_n && off < bufsz - 128; i++) {
    const struct sample *s = &s_hist[i % HIST_CAP];
    off += snprintf(buf + off, bufsz - off,
                    "%s{\"t\":%ld,\"mem_pct\":%.1f,\"load1\":%.2f,\"temp_c\":%.1f}",
                    i > start ? "," : "", s->t, s->mem_pct, s->load1, s->temp_c);
  }
  snprintf(buf + off, bufsz - off, "]}");
}

/* ---------------- SSE stream ---------------------------------------------- */

static void sse_tick(void *arg) {
  struct mg_mgr *mgr = (struct mg_mgr *) arg;
  struct sample s;
  sample_now(&s);
  char one[256];
  sample_json(&s, one, sizeof(one));
  for (struct mg_connection *c = mgr->conns; c != NULL; c = c->next) {
    if (c->data[0] == 'S' && !c->is_closing) {
      char ev[300];
      int n = snprintf(ev, sizeof(ev), "data: %s\n\n", one);
      mg_http_write_chunk(c, ev, (size_t) n); /* chunked framing + CRLF */
    }
  }
}

/* ---------------- module store -------------------------------------------- */

/* Wait for a module script child, sleeping in 1 s steps; SIGKILL after
   timeout_s (Go exec.CommandContext). status.sh gets a short budget so the
   single-threaded event loop is never blocked for minutes by a slow dpkg
   query; install/remove keep the full 5 minutes. */
static int wait_module_child(pid_t pid, int timeout_s, char *out, size_t outsz) {
  for (int i = 0; i < timeout_s; i++) {
    int status;
    pid_t w = waitpid(pid, &status, WNOHANG);
    if (w == pid) return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : -1;
    sleep(1);
  }
  kill(pid, SIGKILL);
  waitpid(pid, NULL, 0);
  snprintf(out, outsz, "timed out after %ds", timeout_s);
  return -1;
}

#define STATUS_TIMEOUT 15   /* seconds for status.sh */
#define ACTION_TIMEOUT 300  /* seconds for install.sh / remove.sh */

/* Run "bash <base>/modules/<name>/<script>" with a timeout,
   capture combined output. Serialized: single-threaded event loop. */
static int run_module_script_t(const char *name, const char *script,
                               int timeout_s, char *out, size_t outsz) {
  if (name[0] == '\0' || strlen(name) > 64 ||
      strchr(name, '/') || strchr(name, '\\') || strchr(name, '.') ||
      strchr(name, ' ') || name[0] == '$') {
    snprintf(out, outsz, "invalid module name");
    return -1;
  }
  char path[640];
  snprintf(path, sizeof(path), "%s/modules/%s/%s", cfg.base_dir, name, script);
  struct stat st;
  if (stat(path, &st) != 0) {
    snprintf(out, outsz, "unknown module");
    return -1;
  }
  int outp[2];
  if (pipe(outp) != 0) { snprintf(out, outsz, "pipe failed"); return -1; }
  pid_t pid = fork();
  if (pid < 0) { close(outp[0]); close(outp[1]); snprintf(out, outsz, "fork failed"); return -1; }
  if (pid == 0) {
    close(outp[0]);
    dup2(outp[1], 1); dup2(outp[1], 2);
    close(outp[1]);
    execlp("bash", "bash", path, (char *) NULL);
    _exit(127);
  }
  close(outp[1]);
  /* Deadline-bounded read: poll() so a hung script cannot block the
     single-threaded event loop forever (the old plain read() could). */
  long deadline = now_unix() + timeout_s;
  size_t n = 0;
  for (;;) {
    int left = (int) (deadline - now_unix());
    if (left <= 0) break;
    struct pollfd pfd = {.fd = outp[0], .events = POLLIN};
    int pr = poll(&pfd, 1, left * 1000);
    if (pr <= 0) break;                 /* timeout or poll error */
    ssize_t r = read(outp[0], out + n, outsz - 1 - n);
    if (r <= 0) break;                  /* EOF (child exited) or error */
    n += (size_t) r;
  }
  close(outp[0]);
  out[n] = '\0';
  /* Trim trailing whitespace (Go used strings.TrimSpace). */
  while (n > 0 && (out[n-1] == '\n' || out[n-1] == ' ' || out[n-1] == '\t' || out[n-1] == '\r')) out[--n] = '\0';
  return wait_module_child(pid, timeout_s, out, outsz);
}

/* Status checks default to the short budget. */
static int run_module_script(const char *name, const char *script,
                             char *out, size_t outsz) {
  return run_module_script_t(name, script, STATUS_TIMEOUT, out, outsz);
}

/* ---------------- HTTP helpers -------------------------------------------- */

#define REPLY_BIG (1 << 20) /* history of 720 samples needs ~150 KB */

static void reply_json(struct mg_connection *c, int code, const char *body) {
  mg_http_reply(c, code, "Content-Type: application/json\r\n", "%s", body);
}

static void reply_err(struct mg_connection *c, int code, const char *msg) {
  reply_json(c, code, mg_mprintf("{\"error\":\"%s\"}\n", msg));
}

/* Empty resource family, until the engines are wired in (same JSON shape). */
static void reply_resource_list(struct mg_connection *c, const char *kind) {
  reply_json(c, 200, mg_mprintf("{\"kind\":\"%s\",\"items\":[],\"count\":0}\n", kind));
}

/* ---------------- module store reply cache -------------------------------- */

#define STORE_TTL 60 /* seconds a /api/v1/store reply stays valid */
static char *s_store_cache = NULL;
static long s_store_cache_at = -999;

static void store_invalidate(void) {
  free(s_store_cache);
  s_store_cache = NULL;
  s_store_cache_at = -999;
}

/* ---------------- real storage data (statvfs + /proc/mounts) --------------- */

/* True when fstype is a real disk filesystem (skip procfs, tmpfs, ...). */
static int real_fs(const char *type) {
  static const char *virt[] = {"proc", "procfs", "sysfs", "tmpfs", "devtmpfs",
                               "devpts", "squashfs", "cgroup", "cgroup2", "pstore",
                               "debugfs", "tracefs", "bpf", "securityfs", "configfs",
                               "fusectl", "mqueue", "hugetlbfs", "ramfs", "overlay",
                               "nsfs", "autofs", "binfmt_misc", "efivarfs", NULL};
  for (int i = 0; virt[i]; i++)
    if (strcmp(type, virt[i]) == 0) return 0;
  return 1;
}

/* GET /api/v1/storage: every mounted disk filesystem with sizes and usage,
   read live from /proc/mounts + statvfs (POSIX). */
static void storage_json(char *buf, size_t bufsz) {
  size_t off = 0;
  int count = 0;
  off += (size_t) snprintf(buf + off, bufsz - off,
                           "{\"kind\":\"storage\",\"items\":[");
#ifdef __linux__
  FILE *m = fopen("/proc/mounts", "r");
  if (m != NULL) {
    char dev[128], path[256], type[64], opts[256];
    while (fscanf(m, "%127s %255s %63s %255s", dev, path, type, opts) == 4) {
      int ch;
      while ((ch = fgetc(m)) != '\n' && ch != EOF) {}
      if (!real_fs(type)) continue;
      struct statvfs st;
      if (statvfs(path, &st) != 0) continue;
      unsigned long long total = (unsigned long long) st.f_blocks * st.f_frsize;
      unsigned long long avail = (unsigned long long) st.f_bavail * st.f_frsize;
      unsigned long long used = total - avail;
      unsigned used_pct = total > 0 ? (unsigned) (used * 100 / total) : 0;
      off += (size_t) snprintf(buf + off, bufsz - off,
                               "%s{\"device\":\"%s\",\"mount\":\"%s\",\"type\":\"%s\","
                               "\"total_kb\":%llu,\"used_kb\":%llu,\"free_kb\":%llu,"
                               "\"used_pct\":%u}",
                               count ? "," : "", dev, path, type, total >> 10,
                               used >> 10, avail >> 10, used_pct);
      count++;
      if (off >= bufsz - 512) break;
    }
    fclose(m);
  }
#else
  /* BSD/macOS: getmntent(3) is available but the fields differ; report the
     root filesystem so the UI still has data. */
  struct statvfs st;
  if (statvfs("/", &st) == 0) {
    unsigned long long total = (unsigned long long) st.f_blocks * st.f_frsize;
    unsigned long long avail = (unsigned long long) st.f_bavail * st.f_frsize;
    off += (size_t) snprintf(buf + off, bufsz - off,
                             "{\"device\":\"/\",\"mount\":\"/\",\"type\":\"rootfs\","
                             "\"total_kb\":%llu,\"used_kb\":%llu,\"free_kb\":%llu,"
                             "\"used_pct\":%u}",
                             total >> 10, (total - avail) >> 10, avail >> 10,
                             (unsigned) ((total - avail) * 100 / total));
    count = 1;
  }
#endif
  snprintf(buf + off, bufsz - off, "],\"count\":%d}\n", count);
}

/* ---------------- real network data (getifaddrs + /proc/net/dev) ----------- */

/* Per-interface counters from /proc/net/dev into two parallel lookups. */
static long long iface_rx(const char *name) {
  FILE *f = fopen("/proc/net/dev", "r");
  if (f == NULL) return -1;
  char line[512];
  long long rx = -1;
  while (fgets(line, sizeof(line), f)) {
    char *colon = strchr(line, ':');
    if (colon == NULL) continue;
    *colon = '\0';
    char *p = line;
    while (*p == ' ') p++;
    if (strcmp(p, name) != 0) continue;
    /* rx bytes is the first field after the colon */
    rx = atoll(colon + 1);
    break;
  }
  fclose(f);
  return rx;
}

/* GET /api/v1/network: every interface with its IPv4/IPv6 address, state and
   RX byte counter (getifaddrs is POSIX — also works on the BSDs and macOS). */
static void network_json(char *buf, size_t bufsz) {
  struct ifaddrs *ifa = NULL, *it;
  if (getifaddrs(&ifa) != 0) {
    snprintf(buf, bufsz, "{\"kind\":\"network\",\"items\":[],\"count\":0,\"error\":\"getifaddrs failed\"}\n");
    return;
  }
  size_t off = 0;
  int count = 0;
  off += (size_t) snprintf(buf + off, bufsz - off,
                           "{\"kind\":\"network\",\"items\":[");
  for (it = ifa; it != NULL && off < bufsz - 512; it = it->ifa_next) {
    if (it->ifa_addr == NULL || it->ifa_name == NULL) continue;
    int fam = it->ifa_addr->sa_family;
    if (fam != AF_INET && fam != AF_INET6) continue;
    char ip[64] = "";
    if (fam == AF_INET) {
      struct sockaddr_in *a = (struct sockaddr_in *) it->ifa_addr;
      inet_ntop(AF_INET, &a->sin_addr, ip, sizeof(ip));
    } else {
      struct sockaddr_in6 *a = (struct sockaddr_in6 *) it->ifa_addr;
      inet_ntop(AF_INET6, &a->sin6_addr, ip, sizeof(ip));
      if (strncmp(ip, "fe80", 4) == 0) continue; /* skip link-local v6 noise */
    }
    int up = (it->ifa_flags & IFF_UP) ? 1 : 0;
    off += (size_t) snprintf(buf + off, bufsz - off,
                             "%s{\"name\":\"%s\",\"ip\":\"%s\",\"family\":\"%s\","
                             "\"up\":%s,\"rx_bytes\":%lld}",
                             count ? "," : "", it->ifa_name, ip,
                             fam == AF_INET ? "ipv4" : "ipv6",
                             up ? "true" : "false",
                             fam == AF_INET ? iface_rx(it->ifa_name) : -1);
    count++;
  }
  freeifaddrs(ifa);
  snprintf(buf + off, bufsz - off, "],\"count\":%d}\n", count);
}

/* ---------------- real process data (/proc — top CPU + memory) ------------- */
/* Feeds GET /api/v1/processes: the top memory consumers with a CPU-percentage
   estimate. Everything is read straight from /proc, no fork(2), no ps(1) —
   important on the Pi Zero 2 W where forking is expensive. */

#define P_MAX 512    /* processes tracked per scan */

struct pinfo { long long ticks, rss_kb; double cpu_pct; int pid; char name[44]; };

static struct pinfo s_pprev[P_MAX];        /* previous scan, for CPU deltas */
static int s_pprev_n;
static long long s_ptotal_prev = -1;       /* previous /proc/stat cpu total */
static long s_ptime_prev = 0;              /* previous scan wall-clock */

static int pinfo_by_rss(const void *a, const void *b) {
  long long ra = ((const struct pinfo *) a)->rss_kb;
  long long rb = ((const struct pinfo *) b)->rss_kb;
  return rb > ra ? 1 : rb < ra ? -1 : 0;
}

/* Cumulative CPU jiffies across all cores ("cpu " line of /proc/stat). */
static long long cpu_total(void) {
  FILE *f = fopen("/proc/stat", "r");
  if (f == NULL) return -1;
  long long total = 0, v;
  int c = fgetc(f);
  if (c == 'c')                                   /* first line starts "cpu " */
    while (fscanf(f, "%lld", &v) == 1) total += v;
  fclose(f);
  return total;
}

static void processes_json(char *buf, size_t bufsz) {
  static struct pinfo cur[P_MAX];
  int n = 0;
  long page = 1;
#ifdef _SC_PAGESIZE
  page = sysconf(_SC_PAGESIZE);
#endif
  long long total_now = cpu_total();
  long now = time(NULL);
  long dt = s_ptime_prev > 0 ? now - s_ptime_prev : 0;
  long long dtotal = (s_ptotal_prev >= 0 && total_now > s_ptotal_prev)
                         ? total_now - s_ptotal_prev : 0;
  double scale = (dtotal > 0 && dt > 0) ? (double) dtotal / dt / 100.0 : 0.0;
  /* per-core jiffies accumulate across cores; dt is wall seconds, so scale
     divides core-seconds by wall-seconds*100 — a full core pinned = 100%. */

  DIR *d = opendir("/proc");
  if (d != NULL) {
    struct dirent *e;
    while ((e = readdir(d)) != NULL && n < P_MAX) {
      char *end;
      long pid = strtol(e->d_name, &end, 10);
      if (*end != '\0' || pid <= 0) continue;     /* numeric dirs only */
      char path[64];
      snprintf(path, sizeof(path), "/proc/%ld/stat", pid);
      FILE *f = fopen(path, "r");
      if (f == NULL) continue;                    /* exited between scans */
      char line[1024];
      if (fgets(line, sizeof(line), f) == NULL) { fclose(f); continue; }
      fclose(f);
      char *lp = strchr(line, '(');
      char *rp = strrchr(line, ')');              /* comm may contain ')' */
      if (lp == NULL || rp == NULL || rp <= lp) continue;
      *rp = '\0';
      struct pinfo *p = &cur[n];
      snprintf(p->name, sizeof(p->name), "%s", lp + 1);
      long long ut = 0, st = 0, rss = 0;
      /* after ')': state ppid pgrp session tty tpgid flags minflt cminflt
         majflt cmajflt | utime stime | cutime cstime prio nice nthr itreal
         starttime vsize | rss */
      if (sscanf(rp + 2,
                 "%*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u"
                 "%lld %lld %*d %*d %*d %*d %*d %*u %*u %*u %lld",
                 &ut, &st, &rss) != 3)
        continue;
      p->pid = (int) pid;
      p->ticks = ut + st;
      p->rss_kb = rss * page / 1024;
      p->cpu_pct = 0.0;
      for (int i = 0; i < s_pprev_n; i++)         /* CPU delta vs last scan */
        if (s_pprev[i].pid == p->pid) {
          long long d = p->ticks - s_pprev[i].ticks;
          p->cpu_pct = (scale > 0.0 && d > 0)
                           ? (double) d / scale : 0.0;
          if (p->cpu_pct > 400.0) p->cpu_pct = 400.0;
          break;
        }
      n++;
    }
    closedir(d);
  }

  if (n > 1) qsort(cur, (size_t) n, sizeof(cur[0]), pinfo_by_rss);

  size_t off = 0;
  int count = 0;
  off += (size_t) snprintf(buf + off, bufsz - off,
                           "{\"kind\":\"processes\",\"items\":[");
  for (int i = 0; i < n && i < 32 && off < bufsz - 512; i++) {
    off += (size_t) snprintf(buf + off, bufsz - off,
                             "%s{\"pid\":%d,\"name\":\"%s\",\"rss_kb\":%lld,"
                             "\"cpu_pct\":%.1f}",
                             count ? "," : "", cur[i].pid, cur[i].name,
                             cur[i].rss_kb, cur[i].cpu_pct);
    count++;
  }
  snprintf(buf + off, bufsz - off, "],\"count\":%d}\n", count);

  memcpy(s_pprev, cur, sizeof(cur[0]) * (size_t) n);
  s_pprev_n = n;
  s_ptotal_prev = total_now;
  s_ptime_prev = now;
}

/* ---------------- login rate limiting (brute-force protection) ------------- */
/* Fixed-window per-IP limiter: RL_FAILS failed logins within RL_WINDOW
   seconds block new attempts from that address (typical PuTTY/SSH-style
   bots hit /api/v1/auth/login within seconds). In-memory, no lock file. */
#define RL_MAX 32      /* tracked client addresses */
#define RL_FAILS 5     /* allowed failures per window */
#define RL_WINDOW 60   /* window length in seconds */

static struct { char ip[48]; int fails; long window_start; } s_rl[RL_MAX];
static int s_rl_n;

static int login_blocked(const char *ip) {
  long now = now_unix();
  for (int i = 0; i < s_rl_n; i++)
    if (strcmp(s_rl[i].ip, ip) == 0 &&
        now - s_rl[i].window_start < RL_WINDOW &&
        s_rl[i].fails >= RL_FAILS)
      return 1;
  return 0;
}

static void login_fail(const char *ip) {
  long now = now_unix();
  for (int i = 0; i < s_rl_n; i++)
    if (strcmp(s_rl[i].ip, ip) == 0) {
      if (now - s_rl[i].window_start >= RL_WINDOW) {
        s_rl[i].fails = 1; s_rl[i].window_start = now;
      } else {
        s_rl[i].fails++;
      }
      return;
    }
  for (int i = 0; i < s_rl_n; i++)               /* reuse an expired slot */
    if (now - s_rl[i].window_start >= RL_WINDOW) {
      snprintf(s_rl[i].ip, sizeof(s_rl[i].ip), "%s", ip);
      s_rl[i].fails = 1; s_rl[i].window_start = now;
      return;
    }
  if (s_rl_n < RL_MAX) {                         /* append (table is tiny) */
    snprintf(s_rl[s_rl_n].ip, sizeof(s_rl[s_rl_n].ip), "%s", ip);
    s_rl[s_rl_n].fails = 1; s_rl[s_rl_n].window_start = now;
    s_rl_n++;
  }
}

static void login_ok(const char *ip) {           /* success clears the counter */
  for (int i = 0; i < s_rl_n; i++)
    if (strcmp(s_rl[i].ip, ip) == 0) s_rl[i].fails = 0;
}

/* Client address of a connection as "a.b.c.d" or "xx:..:xx" (no port). */
static void conn_ip(struct mg_connection *c, char *buf, size_t bufsz) {
  if (c->rem.is_ip6) {
    inet_ntop(AF_INET6, c->rem.ip, buf, (socklen_t) bufsz);
  } else {
    snprintf(buf, bufsz, "%u.%u.%u.%u", c->rem.ip[0], c->rem.ip[1],
             c->rem.ip[2], c->rem.ip[3]);
  }
}

/* ---------------- main HTTP handler --------------------------------------- */

static void fn(struct mg_connection *c, int ev, void *ev_data) {
  if (ev == MG_EV_CLOSE) {
    if (c->data[0] == 'S') c->data[0] = 0;
    return;
  }
  if (ev != MG_EV_HTTP_MSG) return;
  struct mg_http_message *hm = (struct mg_http_message *) ev_data;
  struct timeval t0, t1;
  gettimeofday(&t0, NULL);
  int status = 200;

  char uri[256];
  size_t ul = hm->uri.len < sizeof(uri) - 1 ? hm->uri.len : sizeof(uri) - 1;
  memcpy(uri, hm->uri.buf, ul);
  uri[ul] = '\0';

  /* --- public: unauthenticated health probe (load balancers / the UI) ------ */
  if (strcmp(uri, "/api/v1/ping") == 0) {
    char one[192];
    snprintf(one, sizeof(one), "{\"ping\":\"pong\",\"t\":%ld,\"uptime_s\":%ld}\n",
             now_unix(), (long) time(NULL) - s_boot_time);
    reply_json(c, 200, one);
  }
  /* --- public: build version (client UI footer, monitoring scripts) -------- */
  else if (strcmp(uri, "/api/v1/version") == 0) {
    char one[160];
    snprintf(one, sizeof(one),
             "{\"name\":\"simple-server\",\"version\":\"%s\","
             "\"uptime_s\":%ld}\n",
             SS_VERSION, (long) time(NULL) - s_boot_time);
    reply_json(c, 200, one);
  }
  /* --- public: uptime + load averages (watchdogs, monitoring scripts) -------
     One cheap read of /proc/uptime + /proc/loadavg: system uptime, the
     process uptime, the boot epoch derived from the two, and the three
     load averages. No auth needed — same class of data as /health. */
  else if (strcmp(uri, "/api/v1/uptime") == 0) {
    double sys_up = 0;
    double l1 = 0, l5 = 0, l15 = 0;
    FILE *f = fopen("/proc/uptime", "r");
    if (f) { if (fscanf(f, "%lf", &sys_up) != 1) sys_up = 0; fclose(f); }
    f = fopen("/proc/loadavg", "r");
    if (f) {
      if (fscanf(f, "%lf %lf %lf", &l1, &l5, &l15) != 3) l1 = l5 = l15 = 0;
      fclose(f);
    }
    reply_json(c, 200,
               mg_mprintf("{\"system_uptime_s\":%.0f,\"proc_uptime_s\":%ld,"
                          "\"boot_time\":%ld,\"load1\":%.2f,\"load5\":%.2f,"
                          "\"load15\":%.2f,\"version\":\"%s\"}\n",
                          sys_up, (long) time(NULL) - s_boot_time,
                          (long) (time(NULL) - sys_up),
                          l1, l5, l15, SS_VERSION));
  }
  /* --- public: health probe for load balancers and watchdogs ----------------
     "ok" while memory and root disk are under 90%, "degraded" otherwise. */
  else if (strcmp(uri, "/api/v1/health") == 0) {
    struct sample s;
    sample_now(&s);
    unsigned long long total = 0, avail = 0;
    struct statvfs st;
    if (statvfs("/", &st) == 0) {
      total = (unsigned long long) st.f_blocks * st.f_frsize;
      avail = (unsigned long long) st.f_bavail * st.f_frsize;
    }
    unsigned disk_pct = total > 0 ? (unsigned) ((total - avail) * 100 / total) : 0;
    const char *state = (s.mem_pct > 90.0 || disk_pct > 90) ? "degraded" : "ok";
    reply_json(c, 200,
               mg_mprintf("{\"status\":\"%s\",\"version\":\"%s\","
                          "\"mem_pct\":%.1f,\"disk_pct\":%u,\"load1\":%.2f,"
                          "\"temp_c\":%.1f,\"uptime_s\":%ld}\n",
                          state, SS_VERSION, s.mem_pct, disk_pct, s.load1,
                          s.temp_c, (long) time(NULL) - s_boot_time));
  }
  /* --- public: login (rate-limited against brute force) -------------------- */
  else if (strcmp(uri, "/api/v1/auth/login") == 0) {
    char ip[48];
    conn_ip(c, ip, sizeof(ip));                  /* "1.2.3.4" or IPv6 text */
    if (mg_strcmp(hm->method, mg_str("POST")) != 0) {
      status = 405;
      reply_err(c, 405, "use POST");
    } else if (login_blocked(ip)) {
      status = 429;
      reply_err(c, 429, "too many failed logins; wait a minute");
      fprintf(stderr, "rate-limited login from %s\n", ip);
    } else if (hm->body.len > 4096) {
      status = 400;
      reply_err(c, 400, "invalid JSON body");
    } else {
      struct mg_str js = hm->body;
      char *user = mg_json_get_str(js, "$.username");
      char *pass = mg_json_get_str(js, "$.password");
      if (!db_check(user ? user : "", pass ? pass : "")) {
        status = 401;
        login_fail(ip);
        reply_err(c, 401, "bad credentials");
      } else {
        login_ok(ip);
        char tok[512];
        auth_issue_token(user, tok, sizeof(tok));
        char hdr[768];
        snprintf(hdr, sizeof(hdr),
                 "Set-Cookie: simple_server_session=%s; Path=/; HttpOnly; "
                 "Max-Age=%d\r\nContent-Type: application/json\r\n",
                 tok, SESSION_TTL);
        mg_http_reply(c, 200, hdr, "{\"token\":\"%s\",\"user\":\"%s\"}\n",
                      tok, user);
      }
      free(user);
      free(pass);
    }
  }
  /* --- SSE metrics stream -------------------------------------------------- */
  else if (strcmp(uri, "/api/v1/metrics/stream") == 0) {
    if (!auth_guard(c, hm)) { status = 401; }
    else {
      c->data[0] = 'S';
      mg_printf(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                   "Cache-Control: no-cache\r\nTransfer-Encoding: chunked\r\n\r\n");
      struct sample s;
      sample_now(&s);
      char one[256];
      sample_json(&s, one, sizeof(one));
      char ev[300];
      int n = snprintf(ev, sizeof(ev), "data: %s\n\n", one);
      mg_http_write_chunk(c, ev, (size_t) n);
    }
  }
  /* --- protected GET routes ------------------------------------------------ */
  else if (strcmp(uri, "/api/v1/vms") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "vm"); else status = 401;
  } else if (strcmp(uri, "/api/v1/lxc") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "lxc"); else status = 401;
  } else if (strcmp(uri, "/api/v1/storage") == 0) {
    if (auth_guard(c, hm)) {
      char *big = (char *) malloc(REPLY_BIG);
      if (big != NULL) {
        storage_json(big, REPLY_BIG);
        reply_json(c, 200, big);
        free(big);
      } else {
        status = 500;
        reply_err(c, 500, "out of memory");
      }
    } else status = 401;
  } else if (strcmp(uri, "/api/v1/network") == 0) {
    if (auth_guard(c, hm)) {
      char *big = (char *) malloc(REPLY_BIG);
      if (big != NULL) {
        network_json(big, REPLY_BIG);
        reply_json(c, 200, big);
        free(big);
      } else {
        status = 500;
        reply_err(c, 500, "out of memory");
      }
    } else status = 401;
  } else if (strcmp(uri, "/api/v1/processes") == 0) {
    if (auth_guard(c, hm)) {
      char *big = (char *) malloc(REPLY_BIG);
      if (big != NULL) {
        processes_json(big, REPLY_BIG);
        reply_json(c, 200, big);
        free(big);
      } else {
        status = 500;
        reply_err(c, 500, "out of memory");
      }
    } else status = 401;
  } else if (strcmp(uri, "/api/v1/network/sdn") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "sdn"); else status = 401;
  } else if (strcmp(uri, "/api/v1/network/ingress") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "ingress"); else status = 401;
  } else if (strcmp(uri, "/api/v1/network/vpcs") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "vpc"); else status = 401;
  } else if (strcmp(uri, "/api/v1/namespaces") == 0) {
    if (auth_guard(c, hm)) reply_resource_list(c, "namespace"); else status = 401;
  } else if (strcmp(uri, "/api/v1/hardware") == 0) {
    if (auth_guard(c, hm)) {
      struct sample s;
      sample_now(&s);
      char model[128] = "unknown";
      long len;
      char *ci = read_file("/proc/cpuinfo", &len);
      if (ci != NULL) {
        char *m = strstr(ci, "Model\t");
        if (m == NULL) m = strstr(ci, "model name\t");
        if (m != NULL) {
          const char *colon = strchr(m, ':');
          if (colon != NULL) {
            colon++;
            while (*colon == ' ') colon++;
            size_t i = 0;
            while (colon[i] && colon[i] != '\n' && i < sizeof(model) - 1) {
              model[i] = colon[i]; i++;
            }
            model[i] = '\0';
          }
        }
        free(ci);
      }
      double up_s = 0;
      FILE *f = fopen("/proc/uptime", "r");
      if (f) { if (fscanf(f, "%lf", &up_s) != 1) up_s = 0; fclose(f); }
      long ncpu = (long) sysconf(_SC_NPROCESSORS_ONLN);
      char hostname[128] = "unknown";
      gethostname(hostname, sizeof(hostname) - 1);
      reply_json(c, 200,
                 mg_mprintf("{\"hostname\":\"%s\",\"os\":\"%s\",\"cpus\":%ld,"
                            "\"cpu_model\":\"%s\",\"mem_pct\":%.1f,\"load1\":%.2f,"
                            "\"temp_c\":%.1f,\"procs\":%ld,\"heap_mb\":%.2f,"
                            "\"routines\":%ld,\"uptime_s\":%.0f}\n",
                            hostname, "linux/c", ncpu, model, s.mem_pct, s.load1,
                            s.temp_c, s.procs, s.heap_mb, s.routines, up_s));
    } else status = 401;
  } else if (strcmp(uri, "/api/v1/metrics/history") == 0) {
    if (auth_guard(c, hm)) {
      char *big = (char *) malloc(REPLY_BIG);
      if (big != NULL) {
        history_json(big, REPLY_BIG);
        reply_json(c, 200, big);
        free(big);
      } else {
        status = 500;
        reply_err(c, 500, "out of memory");
      }
    } else status = 401;
  }
  /* --- module store --------------------------------------------------------- */
  else if (strcmp(uri, "/api/v1/store") == 0) {
    if (!auth_guard(c, hm)) { status = 401; }
    /* Cached: building the reply runs one status.sh per module (16 fork+bash
       shells). Cache for STORE_TTL seconds so a Pi Zero 2 W does not fork
       16 shells on every dashboard refresh; invalidated on install/remove. */
    else if (s_store_cache != NULL &&
             now_unix() - s_store_cache_at < STORE_TTL) {
      reply_json(c, 200, s_store_cache);
    }
    else {
      char catpath[512];
      snprintf(catpath, sizeof(catpath), "%s/catalog.json", cfg.base_dir);
      long len;
      char *cat = read_file(catpath, &len);
      if (cat == NULL) {
        status = 500;
        reply_err(c, 500, "read catalog: catalog.json not found");
      } else {
        struct mg_str js = mg_str_n(cat, (size_t) len);
        char *mods[64];
        int nmods = 0;
        for (int i = 0; i < 64; i++) {
          char path[48];
          snprintf(path, sizeof(path), "$.modules[%d].name", i);
          char *n = mg_json_get_str(js, path);
          if (n == NULL) break;
          mods[nmods++] = n;
        }
        size_t cap = nmods * 2048 + 256;
        char *big = (char *) malloc(cap);
        if (big != NULL) {
          size_t off = 0;
          off += (size_t) snprintf(big + off, cap - off, "{\"modules\":[");
          for (int i = 0; i < nmods && off < cap - 2048; i++) {
            char stbuf[512], esc[1100];
            int rc = run_module_script(mods[i], "status.sh", stbuf, sizeof(stbuf));
            json_escape(stbuf, esc, sizeof(esc));
            off += (size_t) snprintf(big + off, cap - off,
                                     "%s{\"name\":\"%s\",\"installed\":%s,"
                                     "\"output\":\"%s\"}",
                                     i ? "," : "", mods[i],
                                     rc == 0 ? "true" : "false", esc);
          }
          snprintf(big + off, cap - off, "]}\n");
          store_invalidate();
          s_store_cache = big; /* keep the reply as the fresh cache entry */
          s_store_cache_at = now_unix();
          reply_json(c, 200, s_store_cache);
        } else {
          status = 500;
          reply_err(c, 500, "out of memory");
        }
        for (int i = 0; i < nmods; i++) free(mods[i]);
      }
      free(cat);
    }
  } else if (strncmp(uri, "/api/v1/store/", 14) == 0) {
    /* /api/v1/store/{name}          GET -> status
       /api/v1/store/{name}/{action} GET/POST -> install|remove|status */
    if (!auth_guard(c, hm)) { status = 401; }
    else if (mg_strcmp(hm->method, mg_str("GET")) != 0 && mg_strcmp(hm->method, mg_str("POST")) != 0) {
      status = 405;
      reply_err(c, 405, "use GET or POST");
    } else {
      const char *rest = uri + 14;
      char name[80] = "", action[16] = "";
      size_t i = 0;
      while (rest[i] && rest[i] != '/' && i < sizeof(name) - 1) i++;
      memcpy(name, rest, i);
      if (rest[i] == '/') {
        size_t k = 0, j = i + 1;
        while (rest[j] && k < sizeof(action) - 1) action[k++] = rest[j++];
        action[k] = '\0';
      }
      char out[4096];
      if (action[0] == '\0' || strcmp(action, "status") == 0) {
        char big[10240];
        int rc = run_module_script(name, "status.sh", out, sizeof(out));
        char esc[8300];
        json_escape(out, esc, sizeof(esc));
        snprintf(big, sizeof(big),
                 "{\"status\":[{\"module\":\"%s\",\"installed\":%s,\"output\":\"%s\"}]}\n",
                 name, rc == 0 ? "true" : "false", esc);
        reply_json(c, 200, big);
      } else if (strcmp(action, "install") == 0 || strcmp(action, "remove") == 0) {
        int rc = run_module_script_t(name,
                                     strcmp(action, "install") == 0 ? "install.sh" : "remove.sh",
                                     ACTION_TIMEOUT, out, sizeof(out));
        store_invalidate(); /* installed state changed — drop the cache */
        char esc[8300];
        json_escape(out, esc, sizeof(esc));
        if (rc == 0) {
          reply_json(c, 200,
                     mg_mprintf("{\"module\":\"%s\",\"action\":\"%s\",\"output\":\"%s\"}\n",
                                name, action, esc));
        } else {
          status = 500;
          reply_json(c, 500,
                     mg_mprintf("{\"error\":\"%s of %s failed\",\"output\":\"%s\"}\n",
                                action, name, esc));
        }
      } else {
        status = 400;
        reply_err(c, 400, "unknown action");
      }
    }
  }
  /* --- pending action families ---------------------------------------------- */
  else if (strncmp(uri, "/api/v1/vms/", 12) == 0 || strncmp(uri, "/api/v1/lxc/", 12) == 0 ||
           strncmp(uri, "/api/v1/storage/", 16) == 0 || strncmp(uri, "/api/v1/network/", 16) == 0 ||
           strncmp(uri, "/api/v1/namespaces/", 19) == 0) {
    if (auth_guard(c, hm)) {
      status = 501;
      reply_err(c, 501, "actions are not implemented yet");
    } else status = 401;
  }
  /* --- unknown --------------------------------------------------------------- */
  else {
    status = 404;
    reply_err(c, 404, "not found");
  }

  gettimeofday(&t1, NULL);
  http_log(mg_strcmp(hm->method, mg_str("GET")) == 0 ? "GET" : "POST", uri, status,
           (t1.tv_sec - t0.tv_sec) * 1000000L + (t1.tv_usec - t0.tv_usec));
}

/* ---------------- main ------------------------------------------------------ */

static volatile sig_atomic_t s_stop = 0;
static void on_term(int sig) { (void) sig; s_stop = 1; }

int main(void) {
  signal(SIGPIPE, SIG_IGN);
  s_boot_time = time(NULL);
  /* Graceful shutdown: systemd sends SIGTERM on stop; finish the loop. */
  struct sigaction sa = {.sa_handler = on_term};
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);
  load_config();
  db_bootstrap();

  struct mg_mgr mgr;
  mg_mgr_init(&mgr);
  mg_log_set(MG_LL_ERROR);

  char addr[64];
  snprintf(addr, sizeof(addr), "http://0.0.0.0:%d", cfg.http_port);
  if (mg_http_listen(&mgr, addr, fn, NULL) == NULL) {
    fprintf(stderr, "cannot listen on %s\n", addr);
    return 1;
  }
  fprintf(stderr, "simple-server orchestrator v%s listening on :%d (data=%s, auth=%s)\n",
          SS_VERSION, cfg.http_port, cfg.data_dir,
          cfg.auth_token[0] ? "enabled" : "disabled (dev mode)");

  /* Fill one sample immediately so the API is never empty at boot, then
     sample every 5 s (ring buffer ~46 KB, matches the Go cadence). */
  sampler_tick(NULL);
  mg_timer_add(&mgr, 5000, MG_TIMER_REPEAT, sampler_tick, NULL);
  mg_timer_add(&mgr, 5000, MG_TIMER_REPEAT, sse_tick, &mgr);

  while (!s_stop) mg_mgr_poll(&mgr, 200);
  fprintf(stderr, "simple-server orchestrator: shutting down\n");
  mg_mgr_free(&mgr);
  return 0;
}
