# custom-os — bootable images and installer ISOs

This directory produces the two bootable deliverables:

| Script | Output | Target |
|---|---|---|
| `build-pi-image.sh` | Bootable `.img` for the SD card | Raspberry Pi Zero 2 W / any Pi (arm64 or armhf) |
| `build-server-iso.sh` | Bootable `.iso` installer | Any x86_64 server OS |

## Why Alpine as the ISO base

The Pi Zero 2 W can only boot the Linux kernel (no BSD boot path on its
SoC), so the "hybrid Unix" layering is done the portable way: the ISO boots
a tiny Linux installer that carries the Simple-Server POSIX binaries, which
then run unmodified on Linux, the BSDs and macOS. The Linux kernel + drivers
are the default underlying layer on the Pi; on hardware that boots BSD, the
same binaries run under BSD userland with `install-bsd.sh`.

## Requirements

- Linux host with root, `curl`, `xzcat`, `openssl`, `xorriso`, loop devices
- Built binaries first: `cd orchestrator && make`, `cd ui-c && make`, and the
  Rust `sys-daemon` (see `docs/PI-ZERO2W.md` §2). The scripts check for all
  three and exit with a message if one is missing.

## The Pi image: headless PuTTY + WiFi pairing

The Pi image needs no monitor or keyboard. Configure the pairing by copying
`pairing.conf.example` to `pairing.conf` (or exporting the variables):

```bash
cp custom-os/pairing.conf.example custom-os/pairing.conf
$EDITOR custom-os/pairing.conf   # WiFi SSID/password, SSH user/password
sudo bash custom-os/build-pi-image.sh             # armhf default — best fit for the 512 MB Zero 2 W
# (add "arm64" as the first argument for a 64-bit userland image)
```

What the builder bakes into the image:

- `ssh` marker + `userconf.txt` → **SSH is enabled on port 22**; connect with
  PuTTY to `<pi-ip>` and log in with the `SS_USER` / `SS_PASS` from the config.
- `wpa_supplicant.conf` on the boot partition → the Pi **pairs with your WiFi**
  on first boot (skip it and use Ethernet; the address is announced either way).
- A `ss-firstboot.service` oneshot copies the WiFi config, expands the rootfs
  and writes the Pi's IP + PuTTY/UI addresses to `/var/log/ss-firstboot.log`.
- Simple-Server services are enabled at boot: light UI `:8080`, full API `:9090`.

Flash and connect:

```bash
dd if=simple-server-pi-arm64.img of=/dev/sdX bs=4M conv=fsync status=progress
# after boot, find the Pi (router DHCP list or mDNS):
ssh pi@simpleserver.local        # PuTTY: host simpleserver.local, port 22
cat /var/log/ss-firstboot.log    # prints the exact PuTTY / UI / API URLs
```

## Flash (server ISO)

```bash
sudo bash custom-os/build-server-iso.sh simple-server-installer.iso
# write with dd, Ventoy, Rufus, or burn to a CD/USB
```

First boot: UI at `http://<device-ip>:8080` (light C/Mongoose UI) and
`http://<device-ip>:9090` (full API, same auth as anywhere: set
`SIMPLE_SERVER_TOKEN`, or log in via `POST /api/v1/auth/login`).
Change the default SSH password immediately after the first login.
