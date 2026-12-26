/*
 * Simple-Server ultra-light web interface (C + Mongoose).
 *
 * Target platform: Raspberry Pi Zero 2 W (512 MB RAM, armv7/aarch64) and any
 * POSIX system (Linux/BSD/macOS). This binary serves a single static page
 * plus two tiny JSON endpoints, so users can operate the node from the
 * network without running any JS framework, Node.js or build step.
 *
 * Endpoints:
 *   GET /              -> ./www/index.html (static)
 *   GET /api/status    -> memory, load, uptime, SoC temperature read from /proc
 *   GET /api/history   -> one hour of sampled metrics (in-memory ring buffer)
 *   GET /api/store     -> module catalog + installed state
 *   POST /api/store/{name}/{install|remove} -> runs the module script
 *
 * The store re-uses the exact same catalog and scripts as the C orchestrator
 * (modstore/ directory), so either backend can drive the same modules.
 *
 * Build: see Makefile (fetches the Mongoose amalgamated source once).
 * Compatible with Mongoose 7.x (tested against 7.14).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "mongoose.h"

static const char *s_http_addr = "http://0.0.0.0:8080";
static const char *s_root_dir = "./www";
static const char *s_base_dir = "."; /* directory containing catalog.json + modules/ */

static char *read_file(const char *path, long *len) {
  FILE *f = fopen(path, "rb");
  if (f == NULL) return NULL;
  fseek(f, 0, SEEK_END);
  *len = ftell(f);
  fseek(f, 0, SEEK_SET);
  char *buf = (char *) malloc((size_t) *len + 1);
  if (buf == NULL) { fclose(f); return NULL; }
  if (fread(buf, 1, (size_t) *len, f) != (size_t) *len) { free(buf); fclose(f); return NULL; }
  buf[*len] = '\0';
  fclose(f);
  return buf;
}

/* One health observation of the node. */
struct sample {
  long t;            /* unix seconds */
  double load1;      /* 1-minute load average */
  double up_s;       /* uptime seconds */
  long mem_total;    /* kB */
  long mem_used_pct; /* percent of MemTotal */
  double temp_c;     /* SoC temperature, celsius (0 if unknown) */
};

#define HIST_CAP 720 /* 720 samples x 5s = one hour of history */
static struct sample s_hist[HIST_CAP];
static long s_hist_n = 0; /* total samples written (monotonic) */

/* SoC temperature in celsius from the thermal zone (Pi: thermal_zone0). */
static double soc_temp_c(void) {
  static const char *paths[] = {"/sys/class/thermal/thermal_zone0/temp",
                                "/sys/devices/virtual/thermal/thermal_zone0/temp"};
  for (int i = 0; i < 2; i++) {
    FILE *f = fopen(paths[i], "r");
    if (f == NULL) continue;
    long mv = 0;
    if (fscanf(f, "%ld", &mv) == 1 && mv > 0) {
      fclose(f);
      return (double) mv / 1000.0;
    }
    fclose(f);
  }
  return 0;
}

/* Read load, uptime and memory from /proc into a sample. */
static void read_sample(struct sample *s) {
  double load1 = 0, up_s = 0;
  long mem_total = 0, mem_avail = 0;

  FILE *f = fopen("/proc/loadavg", "r");
  if (f) { if (fscanf(f, "%lf", &load1) != 1) load1 = 0; fclose(f); }
  f = fopen("/proc/uptime", "r");
  if (f) { if (fscanf(f, "%lf", &up_s) != 1) up_s = 0; fclose(f); }
  f = fopen("/proc/meminfo", "r");
  if (f) {
    char key[64];
    long val;
    while (fscanf(f, "%63s %ld", key, &val) == 2) {
      if (strcmp(key, "MemTotal:") == 0) mem_total = val;
      if (strcmp(key, "MemAvailable:") == 0) mem_avail = val;
      int ch;
      while ((ch = fgetc(f)) != '\n' && ch != EOF) {}
    }
    fclose(f);
  }
  long used_pct = 0;
  if (mem_total > 0) used_pct = 100L - (mem_avail * 100L / mem_total);
  memset(s, 0, sizeof(*s));
  s->t = (long) time(NULL);
  s->load1 = load1;
  s->up_s = up_s;
  s->mem_total = mem_total;
  s->mem_used_pct = used_pct;
  s->temp_c = soc_temp_c();
}

/* Format one sample as a JSON object (used by /api/status and /api/history). */
static void sample_json(const struct sample *s, char *buf, size_t bufsz) {
  snprintf(buf, bufsz,
           "{\"t\":%ld,\"load1\":%.2f,\"uptime_s\":%.0f,\"mem_total_kb\":%ld,"
           "\"mem_used_pct\":%ld,\"temp_c\":%.1f}",
           s->t, s->load1, s->up_s, s->mem_total, s->mem_used_pct, s->temp_c);
}

static void status_json(char *buf, size_t bufsz) {
  struct sample s;
  read_sample(&s);
  sample_json(&s, buf, bufsz);
}

/* Timer callback: sample the node into the in-memory history ring buffer. */
static void hist_timer(void *arg) {
  (void) arg;
  struct sample s;
  read_sample(&s);
  s_hist[s_hist_n % HIST_CAP] = s;
  s_hist_n++;
}

/* Emit the history ring buffer as JSON for the dashboard sparklines:
   {"now":{...},"samples":[{"t":..,"mem_pct":..,"load1":..,"temp_c":..},..]} */
static void history_json(char *buf, size_t bufsz) {
  size_t off = 0;
  struct sample now;
  read_sample(&now);
  char one[256];
  sample_json(&now, one, sizeof(one));
  off += snprintf(buf + off, bufsz - off, "{\"now\":%s,\"samples\":[", one);
  long start = s_hist_n > HIST_CAP ? s_hist_n - HIST_CAP : 0;
  for (long i = start; i < s_hist_n && off < bufsz - 128; i++) {
    const struct sample *s = &s_hist[i % HIST_CAP];
    off += snprintf(buf + off, bufsz - off,
                    "%s{\"t\":%ld,\"mem_pct\":%ld,\"load1\":%.2f,\"temp_c\":%.1f}",
                    i > start ? "," : "", s->t, s->mem_used_pct, s->load1,
                    s->temp_c);
  }
  snprintf(buf + off, bufsz - off, "]}");
}

/* Run "bash <base>/modules/<name>/<script>" and capture output. */
static int run_module_script(const char *name, const char *script,
                             char *out, size_t outsz) {
  if (name[0] == '\0' || strlen(name) > 64 ||
      strchr(name, '/') || strchr(name, '\\') || strchr(name, '.') ||
      strchr(name, ' ')) {
    snprintf(out, outsz, "invalid module name");
    return -1;
  }
  char cmd[512];
  snprintf(cmd, sizeof(cmd), "bash %s/modules/%s/%s 2>&1",
           s_base_dir, name, script);
  FILE *p = popen(cmd, "r");
  if (p == NULL) { snprintf(out, outsz, "popen failed"); return -1; }
  size_t n = fread(out, 1, outsz - 1, p);
  out[n] = '\0';
  int rc = pclose(p);
  return rc == 0 ? 0 : -1;
}

/* Escape a C string into a JSON string body (quotes, backslashes, newlines). */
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

/* Build a JSON array of modules from catalog.json (Mongoose 7.x JSON API). */
static void store_json(char *buf, size_t bufsz) {
  long len;
  char catpath[512];
  snprintf(catpath, sizeof(catpath), "%s/catalog.json", s_base_dir);
  char *cat = read_file(catpath, &len);
  if (cat == NULL) {
    snprintf(buf, bufsz, "{\"error\":\"catalog.json not found (run from the "
                         "repo root or pass -d <base dir>)\"}");
    return;
  }
  struct mg_str js = mg_str_n(cat, (size_t) len);
  size_t off = 0;
  off += snprintf(buf + off, bufsz - off, "{\"modules\":[");
  for (int i = 0; off < bufsz - 256; i++) {
    char path[64];
    snprintf(path, sizeof(path), "$.modules[%d].name", i);
    char *name = mg_json_get_str(js, path);
    if (name == NULL) break;
    snprintf(path, sizeof(path), "$.modules[%d].description", i);
    char *desc = mg_json_get_str(js, path);
    snprintf(path, sizeof(path), "$.modules[%d].version", i);
    char *ver = mg_json_get_str(js, path);

    char stbuf[512], esc[1100], edesc[400], ever[40];
    int rc = run_module_script(name, "status.sh", stbuf, sizeof(stbuf));
    json_escape(stbuf, esc, sizeof(esc));
    json_escape(desc ? desc : "", edesc, sizeof(edesc));
    json_escape(ver ? ver : "", ever, sizeof(ever));

    off += snprintf(buf + off, bufsz - off,
                    "%s{\"name\":\"%s\",\"description\":\"%s\","
                    "\"version\":\"%s\",\"installed\":%s,\"detail\":\"%s\"}",
                    i ? "," : "", name, edesc, ever,
                    rc == 0 ? "true" : "false", esc);
    free(name);
    free(desc);
    free(ver);
  }
  snprintf(buf + off, bufsz - off, "]}");
  free(cat);
}

static void fn(struct mg_connection *c, int ev, void *ev_data) {
  if (ev != MG_EV_HTTP_MSG) return;
  struct mg_http_message *hm = (struct mg_http_message *) ev_data;
  static char buf[8192];

  if (mg_match(hm->uri, mg_str("/api/status"), NULL)) {
    status_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/history"), NULL)) {
    history_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/store"), NULL)) {
    store_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/store/#"), NULL)) {
    /* /api/store/<name>[/install|/remove|/status] */
    const char *p = hm->uri.buf + strlen("/api/store/");
    size_t plen = hm->uri.len - strlen("/api/store/");
    char name[80] = "", action[16] = "status";
    size_t i = 0;
    while (i < plen && i < sizeof(name) - 1 && p[i] != '/') i++;
    memcpy(name, p, i);
    if (i < plen) {
      size_t k = 0;
      for (size_t j = i + 1; j < plen && k < sizeof(action) - 1; j++, k++)
        action[k] = p[j];
      action[k] = '\0';
    }

    if (strcmp(action, "install") == 0 || strcmp(action, "remove") == 0) {
      const char *script = strcmp(action, "install") == 0 ? "install.sh" : "remove.sh";
      int rc = run_module_script(name, script, buf, sizeof(buf));
      char esc[8300];
      json_escape(buf, esc, sizeof(esc));
      mg_http_reply(c, rc == 0 ? 200 : 500,
                    "Content-Type: application/json\r\n",
                    "{\"module\":\"%s\",\"action\":\"%s\",\"ok\":%s,"
                    "\"output\":\"%s\"}",
                    name, action, rc == 0 ? "true" : "false", esc);
    } else if (strcmp(action, "status") == 0) {
      int rc = run_module_script(name, "status.sh", buf, sizeof(buf));
      char esc[8300];
      json_escape(buf, esc, sizeof(esc));
      mg_http_reply(c, 200, "Content-Type: application/json\r\n",
                    "{\"module\":\"%s\",\"installed\":%s,\"output\":\"%s\"}",
                    name, rc == 0 ? "true" : "false", esc);
    } else {
      mg_http_reply(c, 400, "Content-Type: application/json\r\n",
                    "{\"error\":\"unknown action\"}");
    }
  } else {
    struct mg_http_serve_opts opts = {.root_dir = s_root_dir};
    mg_http_serve_dir(c, hm, &opts);
  }
}

int main(int argc, char *argv[]) {
  for (int i = 1; i + 1 < argc; i += 2) {
    if (strcmp(argv[i], "-l") == 0) s_http_addr = argv[i + 1];
    if (strcmp(argv[i], "-d") == 0) s_base_dir = argv[i + 1];
    if (strcmp(argv[i], "-w") == 0) s_root_dir = argv[i + 1];
  }
  struct mg_mgr mgr;
  mg_mgr_init(&mgr);
  mg_log_set(MG_LL_ERROR);
  if (mg_http_listen(&mgr, s_http_addr, fn, NULL) == NULL) {
    fprintf(stderr, "cannot listen on %s\n", s_http_addr);
    return 1;
  }
  printf("simple-server web UI listening on %s (www=%s, base=%s)\n",
         s_http_addr, s_root_dir, s_base_dir);
  /* Sample node health into the history buffer every 5s (~56 KB RAM total). */
  hist_timer(NULL);
  mg_timer_add(&mgr, 5000, MG_TIMER_REPEAT, hist_timer, NULL);
  for (;;) mg_mgr_poll(&mgr, 200);
  mg_mgr_free(&mgr);
  return 0;
}
