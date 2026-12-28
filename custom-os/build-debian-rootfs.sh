#!/usr/bin/env bash
# custom-os/build-debian-rootfs.sh — assemble a Debian (bookworm) arm64 rootfs
# for the Simple-Server Raspberry Pi Zero 2 W image, fully in user space
# (no root, no loop devices, no qemu):
#
#   1. Download the Debian Packages index for bookworm (main + non-free-firmware,
#      arm64) plus the Raspberry Pi OS archive index (kernel + bootloaders).
#   2. Resolve the dependency closure of a small seed list with a BFS over the
#      Depends: fields, download every .deb and extract it with dpkg-deb -x
#      (works fine for foreign architectures).
#   3. Generate /etc from scratch: users, fstab, hostname, apt sources, dpkg
#      status database, a busybox init setup and a first-boot script that
#      generates SSH host keys and brings up WiFi.
#
# The result is a real Debian userland: bash, apt/dpkg (install anything with
# `apt install` on the Pi), openssh-server, e2fsprogs, procps — combined with
# the tiny static busybox for /sbin/init. Simple-Server binaries are copied
# in afterwards by custom-os/build-pi-image.sh.
#
# Usage:  bash custom-os/build-debian-rootfs.sh <output-rootfs-dir>
#         SS_WIFI_SSID="..." SS_WIFI_PASS="..." bash custom-os/...
set -euo pipefail

OUT="$1"
MIRROR="${MIRROR:-http://deb.debian.org/debian}"
RPIMIRROR="${RPIMIRROR:-http://archive.raspberrypi.org/debian}"
SUITE="${SUITE:-bookworm}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> fetching Debian Packages index ($SUITE arm64)"
curl -sf "$MIRROR/dists/$SUITE/main/binary-arm64/Packages.gz" -o "$WORK/pkgs-main.gz"
curl -sf "$MIRROR/dists/$SUITE/non-free-firmware/binary-arm64/Packages.gz" \
     -o "$WORK/pkgs-fw.gz" || echo "    (no non-free-firmware index — skipping)"
curl -sf "$RPIMIRROR/dists/$SUITE/main/binary-arm64/Packages.gz" -o "$WORK/pkgs-rpi.gz" \
     || echo "    (no Raspberry Pi archive index — kernel stays as-is)"

python3 - "$WORK" <<'PYEOF'
import gzip, os, sys
work = sys.argv[1]
pkgs = {}  # name -> dict
for name, src in [("pkgs-main", "http://deb.debian.org/debian/"),
                  ("pkgs-fw", "http://deb.debian.org/debian/"),
                  ("pkgs-rpi", "http://archive.raspberrypi.org/debian/")]:
    p = os.path.join(work, name + ".gz")
    if not os.path.exists(p):
        continue
    try:
        text = gzip.open(p, "rt", errors="replace").read()
    except OSError:
        continue
    for stanza in text.split("\n\n"):
        fields = {}
        for line in stanza.splitlines():
            if ": " in line:
                k, v = line.split(": ", 1)
                fields[k] = v
        if "Package" in fields and "Filename" in fields:
            n = fields["Package"]
            # Debian index first; RPi archive only fills gaps (kernel/bootloader)
            if n not in pkgs or name != "pkgs-main":
                fields["_base"] = src
                pkgs.setdefault(n, fields)
import json
with open(os.path.join(work, "index.json"), "w") as f:
    json.dump(pkgs, f)
print(f"    index: {len(pkgs)} packages")
PYEOF

# Seed list: minimal Debian userland + apt + ssh + Pi firmware.
SEEDS="base-files base-passwd gcc-12-base bash dash coreutils tar gzip sed grep \
findutils diffutils util-linux login passwd debianutils hostname netbase \
e2fsprogs procps dpkg apt gpgv debian-archive-keyring perl-base \
openssh-server openssh-client firmware-brcm80211 raspi-firmware \
raspberrypi-bootloader raspberrypi-kernel wpasupplicant"

python3 - "$WORK" "$OUT" "$SEEDS" <<'PYEOF'
import json, os, subprocess, sys
work, out, seeds = sys.argv[1], sys.argv[2], sys.argv[3].split()

def deps(field):
    # "a (>= 1), b | c, d" -> ["a", "b", "d"]  (first alternative wins)
    result = []
    for grp in field.split(","):
        alt = grp.strip().split("|")[0].strip()
        name = alt.split(" ")[0].strip()
        if name:
            result.append(name)
    return result

pkgs = json.load(open(os.path.join(work, "index.json")))
seen, order, missing = set(), [], []
queue = [s for s in seeds if s in pkgs]
for s in seeds:
    if s not in pkgs:
        missing.append(s)
while queue:
    n = queue.pop(0)
    if n in seen or n not in pkgs:
        continue
    seen.add(n)
    order.append(n)
    for d in deps(pkgs[n].get("Depends", "")):
        if d not in seen:
            queue.append(d)
print(f"    resolving: {len(order)} packages (missing seeds: {missing or 'none'})")
os.makedirs(out, exist_ok=True)
ok = fail = 0
for n in order:
    p = pkgs[n]
    fn = os.path.join(work, os.path.basename(p["Filename"]))
    url = p["_base"] + p["Filename"]
    try:
        subprocess.run(["curl", "-sf", url, "-o", fn], check=True)
        subprocess.run(["dpkg-deb", "-x", fn, out], check=True)
        ok += 1
    except subprocess.CalledProcessError:
        print(f"    WARN: {n} failed to download/extract")
        fail += 1
print(f"    extracted {ok} packages ({fail} failed)")
# Build a minimal dpkg status database so apt knows what is installed.
st = []
for n in order:
    p = pkgs[n]
    st.append("Package: %s\nStatus: install ok installed\nVersion: %s\nArchitecture: %s\n"
              % (n, p.get("Version", "0"), p.get("Architecture", "arm64")))
os.makedirs(os.path.join(out, "var/lib/dpkg"), exist_ok=True)
open(os.path.join(out, "var/lib/dpkg/status"), "w").write("\n".join(st))
os.makedirs(os.path.join(out, "var/lib/dpkg/updates"), exist_ok=True)
open(os.path.join(out, "var/lib/dpkg/available"), "w").write("")
PYEOF

echo "==> generating /etc"
mkdir -p "$OUT"/{etc/init.d,etc/network,etc/apt,root,var/log,run,tmp,dev,proc,sys,mnt/media}
chmod 1777 "$OUT/tmp"

HOSTNAME="${SS_HOSTNAME:-simpleserver}"
echo "$HOSTNAME" > "$OUT/etc/hostname"
printf "127.0.0.1\tlocalhost\n127.0.1.1\t$HOSTNAME\n" > "$OUT/etc/hosts"
printf "nameserver 8.8.8.8\nnameserver 1.1.1.1\n" > "$OUT/etc/resolv.conf"
printf "/dev/mmcblk0p1\t/boot\tvfat\tdefaults\t0 2\n" > "$OUT/etc/fstab"
printf "deb $MIRROR $SUITE main non-free-firmware\ndeb $MIRROR $SUITE-updates main\n" \
    > "$OUT/etc/apt/sources.list"
printf "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n" > "$OUT/etc/profile"

# Users: root + pi (uid 1000). Password hash is generated on the build host.
PI_PASS="${SS_PASS:-changeme}"
PASS_HASH="$(openssl passwd -6 "$PI_PASS" 2>/dev/null || echo '\$6\$rounds')"
cat > "$OUT/etc/passwd" <<EOF
root:x:0:0:root:/root:/bin/bash
daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
bin:x:2:2:bin:/bin:/usr/sbin/nologin
sys:x:3:3:sys:/dev:/usr/sbin/nologin
sshd:x:100:65534::/run/sshd:/usr/sbin/nologin
pi:x:1000:1000:pi user:/home/pi:/bin/bash
EOF
cat > "$OUT/etc/group" <<EOF
root:x:0:
daemon:x:1:
bin:x:2:
sys:x:3:
adm:x:4:
tty:x:5:
disk:x:6:
shadow:x:42:
ssh:x:101:
pi:x:1000:
EOF
cat > "$OUT/etc/shadow" <<EOF
root:$PASS_HASH:19000:0:99999:7:::
sshd:!:19000:0:99999:7:::
pi:$PASS_HASH:19000:0:99999:7:::
EOF
chmod 640 "$OUT/etc/shadow"; chown 0:42 "$OUT/etc/shadow" 2>/dev/null || true
mkdir -p "$OUT/home/pi" && chmod 755 "$OUT/home/pi" 2>/dev/null || true

# Init: static busybox as PID 1 (tiny, proven on 512 MB), Debian binaries below.
cat > "$OUT/etc/inittab" <<'EOF'
::sysinit:/etc/init.d/rcS
tty1::respawn:/bin/login -f pi
ttyS0::respawn:-/bin/sh
::ctrlaltdel:/sbin/reboot
EOF
cat > "$OUT/etc/init.d/rcS" <<'EOF'
#!/bin/sh
# Simple-Server Debian rootfs boot script (busybox init).
/bin/busybox --install -s /bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev || mdev -s
mkdir -p /dev/pts /run/sshd /var/run
mount -t devpts devpts /dev/pts
hostname -F /etc/hostname
ip link set lo up
ldconfig 2>/dev/null || true
# Generate SSH host keys on first boot (openssh needs them).
if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then ssh-keygen -A 2>/dev/null; fi
# Networking: udhcpc on wlan0 (Pi Zero 2 W has no ethernet port).
if grep -q brcmfmac /proc/modules 2>/dev/null || [ -d /sys/class/net/wlan0 ]; then
  modprobe brcmfmac 2>/dev/null || true
  sleep 3
  ip link set wlan0 up 2>/dev/null || true
  wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant.conf 2>/dev/null || true
  udhcpc -i wlan0 -q -t 10 -n 2>/dev/null || true
fi
udhcpc -i eth0 -q -t 5 2>/dev/null || true
/etc/init.d/ss-boot 2>/dev/null || true
EOF
chmod +x "$OUT/etc/init.d/rcS"

# First-boot services: sshd + Simple-Server, logged to the serial console.
cat > "$OUT/etc/init.d/ss-boot" <<'EOF'
#!/bin/sh
echo "[ss] starting Simple-Server services"
mkdir -p /var/lib/simple-server /etc/simple-server
export SIMPLE_SERVER_PORT=9090
export SIMPLE_SERVER_BASE_DIR=/opt/simple-server/modstore
export SIMPLE_SERVER_DATA_DIR=/var/lib/simple-server
( cd /opt/simple-server && ./orchestrator >/var/log/orchestrator.log 2>&1 & )
( cd /opt/simple-server && ./webui -l http://0.0.0.0:8080 \
    -d /opt/simple-server/modstore -w /opt/simple-server/ui-c/www \
    >/var/log/webui.log 2>&1 & )
[ -x /usr/sbin/sshd ] && /usr/sbin/sshd 2>/dev/null
IP=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1)
echo "[ss] UI:  http://$IP:8080"
echo "[ss] API: http://$IP:9090"
echo "[ss] SSH: ssh pi@$IP   (password: the one set at build time)"
EOF
chmod +x "$OUT/etc/init.d/ss-boot"

# WiFi credentials can be baked in (empty = configure later over serial).
if [ -n "${SS_WIFI_SSID:-}" ]; then
  cat > "$OUT/etc/wpa_supplicant.conf" <<EOF
country=US
network={
  ssid="$SS_WIFI_SSID"
  psk="$SS_WIFI_PASS"
}
EOF
  chmod 600 "$OUT/etc/wpa_supplicant.conf"
else
  cat > "$OUT/etc/wpa_supplicant.conf" <<'EOF'
country=US
network={
  ssid="CHANGE-ME"
  psk="CHANGE-ME"
}
EOF
fi

# ldconfig cache for the target libraries (host ldconfig just scans files).
ldconfig -r "$OUT" 2>/dev/null || true
mkdir -p "$OUT/lib/modules"

echo "==> Debian rootfs ready: $OUT"
du -sh "$OUT" 2>/dev/null || true
