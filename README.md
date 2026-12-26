# Simple-Server

**Simple-Server** is a modern, ultra-lightweight server management platform. It combines the powerful virtualization and container management capabilities of a system like Proxmox with the streamlined, user-friendly experience of modern cloud computing platforms.

Whether you're managing a home lab, a small business infrastructure, or deploying cloud resources, Simple-Server is designed with **simplicity** and an **excellent user interface** as its primary goals.

![Logo](Logo.png)

## 🌟 Key Features

- **Proxmox Meets the Cloud**: Combines robust hypervisor/container management with intuitive cloud-like elasticity and ease of use.
- **Beautiful, Intuitive UI**: No more clunky, outdated interfaces. Managing your infrastructure is visually clean, responsive, and straightforward.
- **Ultra-Lightweight**: Built as a single-binary **C** orchestrator (Mongoose event loop) with minimal overhead. It won't consume all your server resources just to run the management layer.
- **Effortless Deployment**: Just drop the binary on your server and run it. No complex database setups or dependency nightmares.
- **API First**: Everything you can do in the UI can be done via our clean,RESTful HTTP API.
- **Raspberry Pi Zero 2 W ready**: hardened systemd profile, cross-compile targets and a 512 MB memory budget — see [`docs/PI-ZERO2W.md`](docs/PI-ZERO2W.md).
- **App Store**: install/remove optional services — disc servers (samba, nfs), media (jellyfin, minidlna), game servers (cuberite, minetest), office (nextcloud, kiwix), network (pihole, wireguard), and more from the UI or `POST /api/v1/store/<name>/install`.
- **Metrics History**: the orchestrator samples memory/load/SoC temperature every 5 s into an in-memory ring buffer (~46 KB of RAM, no database) — `GET /api/v1/metrics/history`, live SSE on `/api/v1/metrics/stream`.
- **Login Rate Limiting**: brute-force protection on `POST /api/v1/auth/login` — 5 failed attempts per client IP within 60 s get HTTP 429 until the window expires; a successful login clears the counter.
- **Real Storage & Network Data**: `GET /api/v1/storage` lists every mounted disk filesystem with sizes and usage (statvfs), `GET /api/v1/network` lists every interface with its IP, state and RX counters (getifaddrs) — real live data, not placeholders.
- **Process Monitor**: `GET /api/v1/processes` returns the top memory consumers with a per-process CPU estimate, read directly from `/proc/<pid>/stat` — no `fork(2)`, no `ps(1)`, so it is cheap even on the Pi Zero 2 W. The web UI shows the same list on the dashboard, refreshed every 10 s.
- **Portable Unix**: one POSIX layer above the kernel — Linux by default on the Pi, BSD/macOS supported by the same binaries.

## 🚀 Getting Started

### Prerequisites
- A 64-bit OS (Linux, macOS, Windows, or BSD)
- `git` to clone the repo

### Quick Install

| Platform | Command |
|---|---|
| **Linux** (Debian/Ubuntu/Fedora/Arch) | `sudo bash install.sh` |
| **Raspberry Pi Zero 2 W** | cross-compile + `deploy/*-pi.service`, see [`docs/PI-ZERO2W.md`](docs/PI-ZERO2W.md) |
| **macOS** (Monterey 12+) | `sudo bash install-mac.sh` |
| **Windows** (Win10/11, PowerShell) | `powershell -ExecutionPolicy Bypass -File install.ps1` |
| **FreeBSD** | `sudo sh install-bsd.sh` |
| **OpenBSD** | `sudo sh install-bsd.sh` |
| **NetBSD** | `sudo sh install-bsd.sh` |

> **Run from the source directory.** The installer auto-detects your OS, installs a C compiler + Rust, builds both binaries, and registers them as a background service.

### Build

```bash
# Build the C orchestrator (requires any C compiler + POSIX; no Go toolchain)
cd orchestrator && make

# Build the Rust sys-daemon
make build-daemon

# Build the ultra-light C/Mongoose web UI (Pi-friendly, <2 MB RSS)
cd ui-c && make
```

### Run (Manual)
```bash
./orchestrator/orchestrator
# or run on a custom port
SIMPLE_SERVER_PORT=9090 ./orchestrator/orchestrator

# Pi-grade lightweight UI only (no orchestrator needed):
cd ui-c && make run
```

Once running, navigate to `http://<your-server-ip>:9090` in your web browser
(or `http://<your-server-ip>:8080` for the C/Mongoose light UI).

## 📦 Architecture

- **C (Mongoose) Orchestrator** (`orchestrator/`): The central brain. A single-threaded event loop handles the REST API, HMAC session authentication, and the module store — ~1 MB RSS, ~140 KB binary, no GC and no language runtime. Replaces the former Go implementation for the memory/CPU budget.
- **Rust `sys-daemon`**: High-performance, low-level hardware daemon utilizing Assembly for deep hardware telemetry (RDTSC) and control.
- **C/Mongoose web UI** (`ui-c/`): A sub-2 MB web interface for network operation of the node — status + module store, zero JS frameworks, ideal for the Pi Zero 2 W.
- **Module Store** (`orchestrator/orchestrator.c`, `modstore/`): JSON catalog + idempotent `install.sh` / `remove.sh` / `status.sh` scripts per module. Add a module by adding three scripts and one JSON entry.
- **custom-os** (`custom-os/`): Scripts that produce a bootable Pi SD-card image and a universal x86_64 installer ISO carrying Simple-Server for use on any server OS.
- **Web UI**: Modern, responsive dark glassmorphism design optimized for all devices (Desktop, Tablet, Mobile/IoT).

## 🛠️ Module Store

```bash
curl -s localhost:9090/api/v1/store | jq            # list + installed state
curl -s -X POST localhost:9090/api/v1/store/nginx/install
curl -s -X POST localhost:9090/api/v1/store/nginx/remove
```

The C UI exposes the same store (reading the same `modstore/` directory), so
either backend can drive the same modules.

## 📈 Metrics & Dashboard

The orchestrator keeps one hour of node health in memory
(`orchestrator/orchestrator.c`: memory %, 1-min load, SoC temperature from
`/sys/class/thermal/thermal_zone0`, process count, own RSS):

```bash
curl -s localhost:8081/api/v1/metrics/history | jq   # ring buffer as JSON
# text/event-stream, one sample every 5 s:
curl -N localhost:8081/api/v1/metrics/stream -H "Authorization: Bearer <token>"
```

The C UI dashboard draws the same history as a live sparkline (plain
`<canvas>`, no chart library) and shows the SoC temperature. Auth: `POST
/api/v1/auth/login` returns an HMAC session token; set
`SIMPLE_SERVER_TOKEN` (and `SIMPLE_SERVER_USER` / `SIMPLE_SERVER_PASSWORD`)
to enable auth — unset, the API runs in dev mode without protection.

## 🛠️ Customization & Extensibility

- **System Service**: Easily enable Simple-Server on boot using the included `deploy/` systemd templates (Pi-tuned variants included).

```bash
sudo make install
sudo systemctl enable --now simple-server
sudo systemctl enable --now sys-daemon
```

## 🤝 Contributing
Contributions to improve the UI, add new hypervisor integrations, or enhance simplicity are always welcome!
