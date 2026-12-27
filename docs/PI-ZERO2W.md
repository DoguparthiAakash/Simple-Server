# Simple-Server on Raspberry Pi Zero 2 W

The Pi Zero 2 W (Quad A53 @ 1 GHz, **512 MB RAM**, Broadcom BCM2710A1) boots
**only the Linux kernel** — its SoC has no BSD boot path, so a "fused
Linux/BSD kernel" is not physically possible on this board. Simple-Server
takes the portable-Unix approach instead: everything above the kernel is
POSIX and runs unchanged on Linux (Pi), the BSDs, and macOS, with the Linux
kernel + drivers as the default underlying layer on the Pi and BSD userland
available on machines that can boot it. Stability on the Pi comes from the
hybrid-Unix-style layering below: one process per concern, hard cgroup
memory ceilings, and auto-restart — the same isolation philosophy XNU and
the BSDs apply.

## 1. Memory budget (512 MB total)

| Component | Ceiling (cgroup `MemoryMax`) | Typical RSS |
|---|---|---|
| Linux kernel + GPU split (`gpu_mem=16`) | ~64 MB | — |
| C orchestrator (`orchestrator`) | 16 MB | ~1 MB |
| Rust `sys-daemon` | 48 MB | 3–8 MB |
| C/Mongoose web UI (`webui`) | 16 MB | < 2 MB |
| Left for your workloads / page cache | ~430 MB | — |

Settings applied by the shipped units: `OOMScoreAdjust` kills the orchestrator
before the kernel thrashes, `Restart=always` brings everything back in
seconds. The orchestrator is pure C (Mongoose event loop) — it replaced the
former Go build, which idled at 40–70 MB RSS; the C build idles at ~1 MB, so
the orchestrator's ceiling dropped from 128 MB to 16 MB.

## 2. Build (cross-compile from any x86_64 host)

```bash
# C orchestrator — any Pi OS (armv6/armv7/aarch64), just switch the compiler
sudo apt install gcc-arm-linux-gnueabihf        # or -aarch64-linux-gnu
cd orchestrator && make CC=arm-linux-gnueabihf-gcc

# Rust sys-daemon
rustup target add armv7-unknown-linux-gnueabihf   # or aarch64-unknown-linux-gnu
cargo build --release --target armv7-unknown-linux-gnueabihf -p sys-daemon

# C/Mongoose web UI
cd ui-c && make CC=arm-linux-gnueabihf-gcc
```

orchestrator: ~140 KB. webui: ~150 KB. sys-daemon: ~1–2 MB.

## 3. Install on the Pi

```bash
sudo useradd -r -s /usr/sbin/nologin simpleserver
sudo mkdir -p /opt/simple-server /etc/simple-server
sudo rsync -a orchestrator/orchestrator sys-daemon ui-c/webui /opt/simple-server/
sudo rsync -a modstore/ /opt/simple-server/modstore/     # or /etc/simple-server
sudo cp deploy/simple-server-pi.service deploy/sys-daemon-pi.service \
        deploy/webui-pi.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now simple-server sys-daemon webui-pi
```

Then open `http://<pi-ip>:8080` (light UI) or `http://<pi-ip>:9090` (full UI)
from any machine on the network.

## 4. SD-card tuning for 512 MB

Add to `/boot/firmware/cmdline.txt` (single line):

```
cgroup_enable=cpuset cgroup_memory=1 cgroup_enable=memory quiet
```

And to `/boot/firmware/config.txt`:

```
gpu_mem=16
```

Enable 512 MB zram swap instead of SD swap (SD cards are slow and wear out):

```bash
sudo apt install zram-tools
# /etc/default/zramswap: PERCENT=50, ALGO=zstd
sudo systemctl restart zramswap
```

## 5. Module Store on the Pi

The store installs/removes optional services through idempotent scripts in
`modstore/modules/<name>/{install,remove,status}.sh`. Because the orchestrator
runs as the unprivileged `simpleserver` user, grant it narrow sudo rights:

```
# /etc/sudoers.d/simple-server
simpleserver ALL=(root) NOPASSWD: /opt/simple-server/modstore/modules/*/install.sh, \
                                  /opt/simple-server/modstore/modules/*/remove.sh
```

Add a new module = add three scripts + one JSON entry. Nothing else to build.

## 6. Metrics History & Dashboard

The orchestrator (`orchestrator/orchestrator.c`) samples node health every 5 s into an
in-memory ring buffer: memory %, 1-min load, SoC
temperature (`/sys/class/thermal/thermal_zone0/temp`), process count and its
own RSS. 720 samples ≈ 46 KB of RAM — nothing is written to the SD card.

- `GET /api/v1/metrics/history` — full ring buffer as JSON
- `GET /api/v1/metrics/stream` — SSE, one sample every 5 s
- `GET /api/v1/processes` — top processes by RSS with a CPU-% estimate,
  parsed straight from `/proc/<pid>/stat` (no fork, no `ps(1)`)
- The C web UI (`ui-c/`) draws the same history as a canvas sparkline and
  keeps its own independent copy of the buffer (56 KB), so it works with the
  orchestrator disabled.

Auth is enabled by setting `SIMPLE_SERVER_TOKEN` in
`/etc/default/simple-server`; login (`POST /api/v1/auth/login`) then issues
24 h HMAC session tokens, and the initial admin comes from
`SIMPLE_SERVER_USER` / `SIMPLE_SERVER_PASSWORD`.
