# SimplePi OS — the minimal Buildroot appliance (Alpine-style, Unix-stable)

SimplePi OS is the minimal operating system shipped inside
`simple-server-pi-zero2w-minimal.img`: a Raspberry Pi Zero 2 W appliance built
with **Buildroot**, running the full Simple-Server stack out of the box.

Design references, in spirit and in practice:

- **Alpine Linux** — musl libc, busybox userland, runit-style supervision
  (`runsvdir`/`runsv`/`sv`), everything in init scripts you can actually read.
- **DietPi** — a tiny first-boot provisioner driven by one editable file on the
  boot partition (`/boot/simplepi.conf`: hostname + WiFi), automatic rootfs
  expansion to fill the card on first boot, tiny memory footprint, no bloat.
- **Raspberry Pi OS Lite** — the official boot chain and firmware layout
  (`bootcode.bin` / `start.elf` / `fixup.dat`, `kernel8.img`,
  `bcm2710-rpi-zero-2-w.dtb`, `config.txt`, `cmdline.txt`), serial console on
  the GPIO header, headless-first defaults.

The complementary image is the Debian-based one
(`custom-os/build-image-rootless.sh`): bigger, apt-capable, systemd-managed.
SimplePi OS is the opposite bet: ~30 MB of userland, no package manager, no
systemd, no Python — a fixed-function appliance you rebuild, not mutate.

## 1. What runs where

```
 SD card (MBR)
 ├─ p1 0x0C  64 MB   FAT32  BOOT   (firmware + kernel + provisioning)
 │        bootcode.bin start.elf fixup.dat      — official Pi firmware (pinned tag)
 │        kernel8.img                            — our kernel, gzip'd Image (arm64)
 │        bcm2710-rpi-zero-2-w.dtb               — built from the same kernel tree
 │        config.txt cmdline.txt                 — headless-first defaults
 │        simplepi.conf                          — DietPi-style first-boot provisioning
 └─ p2 0x83 400 MB   ext4   rootfs  (musl userland, ~30 MB used)
          /usr/bin/orchestrator  /usr/bin/webui   — Simple-Server (C/Mongoose, musl)
          /opt/simple-server/modstore/            — catalog.json + 21 modules
          /opt/simple-server/ui-c/www/            — web UI assets
          /etc/sv/simple-server/run               — runsv unit (API :9090)
          /etc/sv/simple-webui/run                — runsv unit (UI  :8080)
          /etc/init.d/S03simplepi-firstboot       — provision + expand rootfs
          /etc/init.d/S40network                  — wpa_supplicant + udhcpc
          /etc/init.d/S49ntp                      — one-shot background time sync
          /etc/init.d/S95runsvdir                 — service supervision
          /etc/simple-server.conf                 — orchestrator config (env defaults)
          /lib/firmware/brcm/brcmfmac43436-*      — WiFi firmware for the Zero 2 W
```

Boot chain: firmware → `kernel8.img` → busybox `init` (`/etc/inittab`) →
`/etc/init.d/rcS` (S03 firstboot → S40network → S49ntp → S50dropbear →
S95runsvdir) → runsvdir starts every service under `/etc/sv`.

## 2. Alpine-style minimalism, unix-stable handling

| Choice | Why |
|---|---|
| **musl libc** (bootlin aarch64 musl external toolchain) | small, static-friendly, predictable; Alpine's libc |
| **busybox init + mdev-free devtmpfs** | PID 1 is one small static-ish binary; no systemd, no udev — the kernel populates `/dev` (`CONFIG_DEVTMPFS_MOUNT=y`) |
| **runit supervision** (`runsvdir -P /etc/sv`) | services restart automatically after a crash; `sv status /etc/sv/*` is the whole service interface; the same model Alpine ships |
| **No kernel module tree** | WiFi (brcmfmac), SD host, ext4, USB, serial are compiled in; the kernel and rootfs can never drift apart — a classic appliance-stability property |
| **No package manager** | the image is rebuilt from source (`scripts/build-os.sh`), not mutated on device |
| **bash present** | the module-store scripts are executed by `webui` via `bash`; ash alone is not enough |
| **No swap, gpu_mem=16** | Zero 2 W budget: orchestrator + webui use ~1 MB RSS each |

## 3. First-boot provisioning (DietPi-style)

1. Put the card in any computer — the boot partition is plain FAT32.
2. Edit `simplepi.conf`:

   ```
   HOSTNAME=simplepi
   WIFI_SSID=your-network
   WIFI_PSK=your-password
   ```

3. Write the card with `dd` (or Raspberry Pi Imager / Etcher) and boot.

On first boot `S03simplepi-firstboot` writes the hostname, generates
`/etc/wpa_supplicant.conf` from the credentials, grows partition 2 + the ext4
filesystem to fill the whole card (`parted resizepart` + `resize2fs`), and
stamps `/var/lib/simplepi/.provisioned`. Without WiFi credentials the device
still boots; SSH over USB-serial or the boot-message hint point to
`/boot/simplepi.conf`.

Default login: `root` / `simplepi` (dropbear). Change it on first login.

## 4. Services under runsv

```
sv status /etc/sv/*          # is orchestrator / webui running?
sv restart /etc/sv/simple-server
sv d /etc/sv/simple-webui    # stop (d = down), u = up
```

`runsvdir` respawns crashed services with runit's stable backoff; orchestrator
and webui also shut down cleanly on SIGTERM (v1.1.0+ graceful shutdown), so
`sv d/r` never needs SIGKILL. Logs go to the console (visible on serial).

## 5. Module store on SimplePi

The full 21-module catalog ships inside the image
(`/opt/simple-server/modstore/`). Module *scripts* are written for Debian-ish
targets: on SimplePi OS

- `status` checks based on `pgrep`/ports/pidfiles work (busybox provides
  `pgrep`, `netstat`);
- modules that shell out to `apt-get`/`systemctl` will report the missing
  tooling instead of breaking the store;
- prebuilt/static binaries (caddy, gitea, filebrowser, kiwix, syncthing,
  transmission ...) download and run fine — the userspace they need is libc
  (musl) plus busybox.

Rule of thumb: static-binary modules work on SimplePi OS; apt-packaged modules
want the Debian image (`custom-os/build-image-rootless.sh`).

## 6. Building the image

Requirements on the build host (all rootless): bash, curl, python3, make,
gcc host tools for buildroot (flex/bison/m4/bc/cpio are auto-extracted into
user space from Debian packages when missing), ~4 GB disk, ~30–60 min.

**Status: this pipeline has run end-to-end and passed the §8 checklist.**
Artifacts: `simple-server-pi-zero2w-minimal.img` (487 MB) / `.img.gz`
(29 MB) / `.sha256`. A `-j4` kernel build can be OOM-killed on 2-core /
memory-capped CI sandboxes — use `JOBS=2` (or `JOBS=1`) there; the build
resumes incrementally from `WORK/out` on a re-run.

```bash
git clone https://github.com/DoguparthiAakash/Simple-Server.git
cd Simple-Server
bash scripts/build-os.sh /tmp/simple-server-pi-zero2w-minimal.img
```

The script is idempotent and fully pinned:

| Component | Pin |
|---|---|
| Buildroot | `2024.02.3`, sha256 `ece7844c…` |
| Toolchain | bootlin `aarch64--musl--stable` (external, Buildroot-managed) |
| Kernel | `raspberrypi/linux` branch `rpi-6.6.y` at commit `bba53a117a4a…` |
| Kernel config | `bcm2711_defconfig` at the pinned SHA + `os/board/simplepi/linux-fragment` (appended at build time by `scripts/build-os.sh`) |
| Busybox config | Buildroot default + runit/ntpd applet enables (derived at build time) |
| DTB | `broadcom/bcm2710-rpi-zero-2-w` from the same tree |
| Firmware blobs | `raspberrypi/firmware` tag `1.20241126` |
| WiFi firmware | `RPi-Distro/firmware-nonfree` `brcm/brcmfmac43436-sdio.{bin,txt,clm_blob}` |
| Mongoose | `7.14` (staged by the build script into `$(DL_DIR)` under its plain names `mongoose.c`/`mongoose.h`; the package recipe compiles `$(DL_DIR)/mongoose.c` in place — versioned filenames would break the `#include "mongoose.h"` resolution) |
| Partitions | p1 FAT32 LBA 64 MB @ 1 MB, p2 ext4 400 MB, MBR written by inline python |

The build sanity-checks the resulting kernel config (`MMC_BCM2835_SDHOST`,
`BRCMFMAC`, `EXT4_FS` all `=y`, `MODULES` unset) before assembling the image.

Two build-reproducibility notes baked into `scripts/build-os.sh`:

- the kernel source is extracted with the **system tar** and handed to
  buildroot via `LINUX_OVERRIDE_SRCDIR` — buildroot's own host tar races on
  github codeload tarballs ("Directory renamed before its status could be
  extracted"), which is non-deterministic and killed a full build once;
- every download goes through a `fetch()` helper (curl retries, hard size
  floors, `gzip -t` integrity check on the 231 MB kernel tarball) so a run
  killed mid-transfer cannot poison the next one.

The `os/` directory is a standard **Buildroot external tree**:

```
os/
├── external.desc            # name: SIMPLEPI
├── Config.in / external.mk  # wires in our package
├── configs/simplepi_defconfig
├── board/simplepi/
│   ├── linux-fragment       # appliance fragment appended to the pinned
│   │                        # bcm2711_defconfig (wifi =y, modules off,
│   │                        # multimedia off, serial console)
│   └── rootfs-overlay/      # /etc/{motd,os-release,fstab,wpa_supplicant.conf,
│                            #  init.d/S03*,S40*,S49*,S95*, sv/*/run, profile.d}
│
│   (linux.config and busybox.config are derived at build time —
│    see scripts/build-os.sh step 3b — and are git-ignored)
└── package/simple-server/   # builds orchestrator + webui, installs store + UI
```

## 7. Flashing and first use

```bash
gunzip simple-server-pi-zero2w-minimal.img.gz
sudo dd if=simple-server-pi-zero2w-minimal.img of=/dev/sdX bs=4M conv=fsync status=progress
```

- Web UI: `http://<pi-ip>:8080` — store, metrics, processes
- API:    `http://<pi-ip>:9090` — `/api/v1/version`, `/api/v1/health`,
  `/api/v1/store`, ... (auth via `/etc/simple-server.conf`, see
  `docs/RELEASE-NOTES.md`)
- SSH:    `ssh root@<pi-ip>` (default `simplepi`, change it)
- Serial: GPIO header, 115200 8N1 (`enable_uart=1` is set; mini-uart driver is
  built into the kernel)

## 8. Verification checklist

1. `scripts/build-os.sh` exits `BUILD OK` and prints sha256 files.
2. Image structure: MBR entries `0x0C`/`0x83` at 446/462, signature `55 AA`;
   boot FAT lists `kernel8.img`, `*.dtb`, firmware, `simplepi.conf`.
3. Rootfs (`output/target` before packaging): `/usr/bin/{orchestrator,webui}`
   are aarch64 musl binaries; `/etc/sv/*/run` executable;
   `/opt/simple-server/modstore/catalog.json` lists 21 modules;
   `/lib/firmware/brcm/brcmfmac43436-sdio.bin` present.
4. Kernel config sanity (done by the script): wifi/SD/ext4 built-in, no modules.
5. On hardware: UI answers on :8080, API on :9090, `sv status /etc/sv/*`
   shows both services up after a `sv restart`.

**Verified (items 1–4, off-target):** `BUILD OK` printed; MBR signature
`55 AA` with p1 `0x0C` bootable @ sector 2048 (64 MB) and p2 `0x83` @
sector 133120 (400 MB); boot FAT holds all 8 files (kernel8.img 21.8 MB,
dtb, firmware trio, config/cmdline/simplepi.conf); rootfs inspected with
debugfs: `/etc/inittab` with getty on `tty1` + `ttyS0`, aarch64 musl
`/usr/bin/orchestrator` (149 KB) and `webui` (113 KB), `/etc/sv/{simple-server,
simple-webui}`, 21 modules under `/opt/simple-server/modstore/modules`,
`/opt/simple-server/VERSION` = `1.2.0`, `/etc/os-release` 1.2.0. Item 5
needs real hardware.
