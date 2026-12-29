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
 *   GET /api/version   -> build version + uptime
 *   GET /api/info      -> hostname, OS pretty name, kernel, arch, version
 *   GET /api/status    -> memory, load, uptime, SoC temperature read from /proc
 *   GET /api/history   -> one hour of sampled metrics (in-memory ring buffer)
 *   GET /api/storage   -> mounted disk filesystems with sizes/usage (statvfs)
 *   GET /api/network   -> interfaces with IP, state, RX counters (getifaddrs)
 *   GET /api/processes -> top processes by memory, with CPU % (from /proc)
 *   GET /api/store     -> module catalog + installed state
 *   POST /api/store/{name}/{install|remove} -> runs the module script
 *
 * The store re-uses the exact same catalog and scripts as the Go backend
 * (modstore/ directory), so either backend can drive the same modules.
 *
 * Build: see Makefile (fetches the Mongoose amalgamated source once).
 * Compatible with Mongoose 7.x (tested against 7.14).
 */
#include <arpa/inet.h>
#include <dirent.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <sys/mount.h>
#include <sys/statvfs.h>
#include <sys/utsname.h>
#include <unistd.h>
#include <time.h>

#include "mongoose.h"

/* Build version: injected with -DSS_VERSION="..." by the Makefile. Exposed
   via GET /api/version so the web UI footer and scripts can self-identify. */
#ifndef SS_VERSION
#define SS_VERSION "1.2.0"
#endif

static const char *s_http_addr = "http://0.0.0.0:8080";
static const char *s_root_dir = "./www";
static const char *s_base_dir = "."; /* directory containing catalog.json + modules/ */
static time_t s_boot; /* process start, for /api/version uptime */

static volatile sig_atomic_t s_stop = 0;
static void on_term(int sig) { (void) sig; s_stop = 1; }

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

/* Cached store reply: building it runs one status.sh per module (16 fork+bash
   shells), too heavy to repeat on every dashboard refresh on a Pi Zero 2 W.
   Cache the JSON for STORE_TTL seconds; invalidate after install/remove. */
#define STORE_TTL 30
static char s_store_cache[8192];
static long s_store_cache_at = -999;

static void store_invalidate(void) { s_store_cache_at = -999; }

static void store_json_cached(char *buf, size_t bufsz) {
  long now = (long) time(NULL);
  if (now - s_store_cache_at >= STORE_TTL) {
    store_json(s_store_cache, sizeof(s_store_cache));
    s_store_cache_at = now;
  }
  snprintf(buf, bufsz, "%s", s_store_cache);
}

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

/* GET /api/storage: mounted disk filesystems with sizes and usage. */
static void storage_json(char *buf, size_t bufsz) {
  size_t off = 0;
  int count = 0;
  off += snprintf(buf + off, bufsz - off, "{\"items\":[");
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
      off += (size_t) snprintf(buf + off, bufsz - off,
                               "%s{\"device\":\"%s\",\"mount\":\"%s\",\"type\":\"%s\","
                               "\"total_kb\":%llu,\"used_kb\":%llu,\"free_kb\":%llu,"
                               "\"used_pct\":%u}",
                               count ? "," : "", dev, path, type, total >> 10,
                               (total - avail) >> 10, avail >> 10,
                               total > 0 ? (unsigned) ((total - avail) * 100 / total) : 0);
      count++;
      if (off >= bufsz - 512) break;
    }
    fclose(m);
  }
#else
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
  snprintf(buf + off, bufsz - off, "],\"count\":%d}", count);
}

/* RX bytes per interface from /proc/net/dev. */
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
    if (strcmp(p, name) == 0) { rx = atoll(colon + 1); break; }
  }
  fclose(f);
  return rx;
}

/* GET /api/network: interfaces with IP, state and RX counters. */
static void network_json(char *buf, size_t bufsz) {
  struct ifaddrs *ifa = NULL, *it;
  if (getifaddrs(&ifa) != 0) {
    snprintf(buf, bufsz, "{\"items\":[],\"count\":0,\"error\":\"getifaddrs failed\"}");
    return;
  }
  size_t off = 0;
  int count = 0;
  off += snprintf(buf + off, bufsz - off, "{\"items\":[");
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
  snprintf(buf + off, bufsz - off, "],\"count\":%d}", count);
}

/* GET /api/processes: top processes by RSS with a CPU-% estimate. Reads
   /proc/<pid>/stat directly — no fork, no ps(1), cheap on a Pi Zero 2 W. */
#define P_MAX 256
struct pinfo { long long ticks, rss_kb; double cpu_pct; int pid; char name[44]; };
static struct pinfo s_pprev[P_MAX];
static int s_pprev_n;
static long long s_ptotal_prev = -1;
static long s_ptime_prev = 0;

static int pinfo_by_rss(const void *a, const void *b) {
  long long ra = ((const struct pinfo *) a)->rss_kb;
  long long rb = ((const struct pinfo *) b)->rss_kb;
  return rb > ra ? 1 : rb < ra ? -1 : 0;
}

static long long cpu_total(void) {
  FILE *f = fopen("/proc/stat", "r");
  if (f == NULL) return -1;
  long long total = 0, v;
  int ch = fgetc(f);
  if (ch == 'c') while (fscanf(f, "%lld", &v) == 1) total += v;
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

  DIR *d = opendir("/proc");
  if (d != NULL) {
    struct dirent *e;
    while ((e = readdir(d)) != NULL && n < P_MAX) {
      char *end;
      long pid = strtol(e->d_name, &end, 10);
      if (*end != '\0' || pid <= 0) continue;
      char path[64];
      snprintf(path, sizeof(path), "/proc/%ld/stat", pid);
      FILE *f = fopen(path, "r");
      if (f == NULL) continue;
      char line[1024];
      if (fgets(line, sizeof(line), f) == NULL) { fclose(f); continue; }
      fclose(f);
      char *lp = strchr(line, '(');
      char *rp = strrchr(line, ')');
      if (lp == NULL || rp == NULL || rp <= lp) continue;
      *rp = '\0';
      struct pinfo *p = &cur[n];
      snprintf(p->name, sizeof(p->name), "%s", lp + 1);
      long long ut = 0, st = 0, rss = 0;
      if (sscanf(rp + 2,
                 "%*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u"
                 "%lld %lld %*d %*d %*d %*d %*d %*u %*u %*u %lld",
                 &ut, &st, &rss) != 3)
        continue;
      p->pid = (int) pid;
      p->ticks = ut + st;
      p->rss_kb = rss * page / 1024;
      p->cpu_pct = 0.0;
      for (int i = 0; i < s_pprev_n; i++)
        if (s_pprev[i].pid == p->pid) {
          long long dd = p->ticks - s_pprev[i].ticks;
          p->cpu_pct = (scale > 0.0 && dd > 0) ? (double) dd / scale : 0.0;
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
  for (int i = 0; i < n && i < 24 && off < bufsz - 384; i++) {
    off += (size_t) snprintf(buf + off, bufsz - off,
                             "%s{\"pid\":%d,\"name\":\"%s\",\"rss_kb\":%lld,"
                             "\"cpu_pct\":%.1f}",
                             count ? "," : "", cur[i].pid, cur[i].name,
                             cur[i].rss_kb, cur[i].cpu_pct);
    count++;
  }
  snprintf(buf + off, bufsz - off, "],\"count\":%d}", count);

  memcpy(s_pprev, cur, sizeof(cur[0]) * (size_t) n);
  s_pprev_n = n;
  s_ptotal_prev = total_now;
  s_ptime_prev = now;
}

/* GET /api/info: appliance identity card — hostname, OS pretty name from
   /etc/os-release (SimplePi OS on the appliance), kernel release, arch and
   build version. Lets the dashboard header say WHAT it is talking to. */
static void info_json(char *buf, size_t bufsz) {
  char hn[64] = "unknown";
  if (gethostname(hn, sizeof(hn) - 1) != 0) snprintf(hn, sizeof(hn), "unknown");
  hn[sizeof(hn) - 1] = '\0';
  struct utsname u;
  memset(&u, 0, sizeof(u));
  uname(&u);
  char os[96] = "unknown";
  FILE *f = fopen("/etc/os-release", "r");
  if (f != NULL) {
    char line[160];
    while (fgets(line, sizeof(line), f)) {
      if (strncmp(line, "PRETTY_NAME=", 12) == 0) {
        char *s = line + 12, *e = s + strlen(s);
        while (e > s && (e[-1] == '\n' || e[-1] == '\r' || e[-1] == '"')) e--;
        if (*s == '"') s++;
        size_t n = (size_t) (e - s);
        if (n >= sizeof(os)) n = sizeof(os) - 1;
        memcpy(os, s, n);
        os[n] = '\0';
        break;
      }
    }
    fclose(f);
  }
  snprintf(buf, bufsz,
           "{\"hostname\":\"%s\",\"os\":\"%s\",\"kernel\":\"%s\","
           "\"arch\":\"%s\",\"version\":\"%s\",\"uptime_s\":%ld}",
           hn, os, u.release[0] ? u.release : "unknown",
           u.machine[0] ? u.machine : "unknown", SS_VERSION,
           (long) time(NULL) - s_boot);
}

static void fn(struct mg_connection *c, int ev, void *ev_data) {
  if (ev != MG_EV_HTTP_MSG) return;
  struct mg_http_message *hm = (struct mg_http_message *) ev_data;
  static char buf[8192];

  if (mg_match(hm->uri, mg_str("/api/version"), NULL)) {
    static char vbuf[160];
    snprintf(vbuf, sizeof(vbuf),
             "{\"name\":\"simple-server-webui\",\"version\":\"%s\","
             "\"uptime_s\":%ld}",
             SS_VERSION, (long) time(NULL) - s_boot);
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", vbuf);
  } else if (mg_match(hm->uri, mg_str("/api/info"), NULL)) {
    info_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/status"), NULL)) {
    status_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/history"), NULL)) {
    history_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/storage"), NULL)) {
    storage_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/network"), NULL)) {
    network_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/processes"), NULL)) {
    processes_json(buf, sizeof(buf));
    mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", buf);
  } else if (mg_match(hm->uri, mg_str("/api/store"), NULL)) {
    store_json_cached(buf, sizeof(buf));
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
      store_invalidate(); /* installed state changed — drop the cache */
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
  signal(SIGPIPE, SIG_IGN);
  s_boot = time(NULL);
  /* Graceful shutdown: systemd sends SIGTERM on stop; leave the loop. */
  struct sigaction sa = {.sa_handler = on_term};
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);
  struct mg_mgr mgr;
  mg_mgr_init(&mgr);
  mg_log_set(MG_LL_ERROR);
  if (mg_http_listen(&mgr, s_http_addr, fn, NULL) == NULL) {
    fprintf(stderr, "cannot listen on %s\n", s_http_addr);
    return 1;
  }
  printf("simple-server web UI v%s listening on %s (www=%s, base=%s)\n",
         SS_VERSION, s_http_addr, s_root_dir, s_base_dir);
  /* Sample node health into the history buffer every 5s (~56 KB RAM total). */
  hist_timer(NULL);
  mg_timer_add(&mgr, 5000, MG_TIMER_REPEAT, hist_timer, NULL);
  while (!s_stop) mg_mgr_poll(&mgr, 200);
  fprintf(stderr, "simple-server web UI: shutting down\n");
  mg_mgr_free(&mgr);
  return 0;
}
