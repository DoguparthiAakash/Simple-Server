#!/usr/bin/env bash
# custom-os/build-image-rootless.sh — assemble the bootable Raspberry Pi
# Zero 2 W SD-card image WITHOUT root: a Debian (bookworm) arm64 rootfs from
# custom-os/build-debian-rootfs.sh, an FAT32 boot partition filled by mtools,
# an ext4 rootfs created with mkfs.ext4 -d and a hand-written MBR. No loop
# devices, no chroot, no sudo.
#
# Requirements on the build host (all installable from Debian/Ubuntu packages,
# used in user space): an aarch64 cross gcc (default: the Buildroot toolchain
# pointed to by CROSS_CC), dpkg-deb, curl, python3, gzip, and the
# user-space e2fsprogs/dosfstools/mtools binaries (they are only needed as
# binaries; pass them via the MKFS_EXT4/MKFS_VFAT/MTOOLS_* variables).
#
# Usage:
#   bash custom-os/build-image-rootless.sh <output.img>
#
# Environment:
#   REPO         repo checkout (default: script's parent dir)
#   CROSS_CC     aarch64 gcc (default: aarch64-linux-gnu-gcc)
#   MKFS_EXT4    default: mkfs.ext4
#   MKFS_VFAT    default: mkfs.vfat
#   MTOOLS       mtools prefix (default: m), used as ${MTOOLS}copy etc.
#   BOOT_MB/ROOT_MB  partition sizes (default 64 / 400)
#   SS_WIFI_SSID / SS_WIFI_PASS / SS_HOSTNAME / SS_PASS  passed through to
#                build-debian-rootfs.sh (WiFi + users baked into the image)
set -euo pipefail

IMG="${1:-simple-server-pi-zero2w-debian.img}"
REPO="${REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
CROSS_CC="${CROSS_CC:-aarch64-linux-gnu-gcc}"
MKFS_EXT4="${MKFS_EXT4:-mkfs.ext4}"
MKFS_VFAT="${MKFS_VFAT:-mkfs.vfat}"
MTOOLS="${MTOOLS:-m}"
BOOT_MB="${BOOT_MB:-64}"
ROOT_MB="${ROOT_MB:-400}"
WORK="${WORK:-$(mktemp -d)}"
trap 'rm -rf "$WORK"' EXIT

echo "==> 1/5 Debian arm64 rootfs (downloads ~100 MB of .debs)"
bash "$REPO/custom-os/build-debian-rootfs.sh" "$WORK/rootfs"
R="$WORK/rootfs"

echo "==> 2/5 cross-compiling Simple-Server (aarch64)"
MG_C="$WORK/mongoose.c"; MG_H="$WORK/mongoose.h"
curl -sf https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.c -o "$MG_C"
curl -sf https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.h -o "$MG_H"
mkdir -p "$WORK/bin"
"$CROSS_CC" -std=gnu11 -Os -I"$WORK" -DSS_VERSION="\"1.1.0\"" \
    -o "$WORK/bin/orchestrator" "$REPO/orchestrator/orchestrator.c" "$MG_C"
"$CROSS_CC" -std=gnu11 -Os -DSS_VERSION="\"1.1.0\"" \
    -o "$WORK/bin/webui" "$REPO/ui-c/webui.c" "$MG_C"
file "$WORK/bin/orchestrator" | grep -q ARM || {
  echo "!! $CROSS_CC did not produce an ARM binary"; exit 1; }

echo "==> 3/5 populating rootfs + boot partition"
mkdir -p "$R"/{opt/simple-server/{modstore,ui-c/www},var/lib/simple-server,var/log,boot}
cp "$WORK/bin/orchestrator" "$WORK/bin/webui" "$R/opt/simple-server/"
chmod +x "$R/opt/simple-server/orchestrator" "$R/opt/simple-server/webui"
cp "$REPO/modstore/catalog.json" "$R/opt/simple-server/modstore/"
cp -r "$REPO/modstore/modules"   "$R/opt/simple-server/modstore/"
cp "$REPO/ui-c/www/index.html"   "$R/opt/simple-server/ui-c/www/"
# Config-file template (see orchestrator load_config_file()).
cat > "$R/etc/simple-server.conf" <<'EOF'
# /etc/simple-server.conf — system-wide defaults for the Simple-Server
# orchestrator. One KEY=value per line; environment variables win.
#SIMPLE_SERVER_PORT=9090
#SIMPLE_SERVER_TOKEN=change-me
EOF
chmod 644 "$R/etc/simple-server.conf"

# Boot partition: the Debian tree already carries /boot with kernel8.img,
# bootcode.bin, start.elf, fixup.dat and the .dtb files — reuse those so
# kernel and /lib/modules always match.
mkdir -p "$WORK/bootfat"
cp "$R"/boot/kernel8.img "$WORK/bootfat/" 2>/dev/null || { echo "!! kernel8.img missing from the Debian tree"; exit 1; }
for f in bootcode.bin start.elf fixup.dat bcm2710-rpi-zero-2-w.dtb; do
  cp "$R/boot/$f" "$WORK/bootfat/" 2>/dev/null || true
done
cat > "$WORK/bootfat/config.txt" <<'EOF'
# Simple-Server Pi Zero 2 W boot config
gpu_mem=16
enable_uart=1
arm_64bit=1
kernel=kernel8.img
dtparam=audio=off
EOF
cat > "$WORK/bootfat/cmdline.txt" <<'EOF'
console=serial0,115200 console=tty1 root=/dev/mmcblk0p2 rootwait rw quiet loglevel=4 cgroup_enable=cpuset cgroup_memory=1 cgroup_enable=memory
EOF

echo "==> 4/5 creating filesystem images (mkfs.ext4 -d + mtools)"
truncate -s "${ROOT_MB}M" "$WORK/rootfs.img"
"$MKFS_EXT4" -F -q -L rootfs -I 256 \
    -E lazy_itable_init=0,lazy_journal_init=0 -d "$R" "$WORK/rootfs.img"
truncate -s "${BOOT_MB}M" "$WORK/boot.img"
"$MKFS_VFAT" -F 32 -n BOOT "$WORK/boot.img" $((BOOT_MB * 1024))
# Copy the boot files into the FAT image with mtools.
MTOOLSRC="$WORK/mtoolsrc" ${MTOOLS}copy -s -i "$WORK/boot.img" \
    "$WORK/bootfat/"* ::/ || {
  echo "!! mcopy failed — is mtools installed? (set MTOOLS=<prefix>)"; exit 1; }

echo "==> 5/5 writing the MBR and assembling $IMG"
python3 - "$WORK" "$IMG" "$BOOT_MB" "$ROOT_MB" <<'PYEOF'
import sys, struct
work, img, boot_mb, root_mb = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(img, 'wb') as f:
    f.truncate((1 + boot_mb + root_mb) * 1024 * 1024)
    boot_start = 2048                      # sectors (1 MB in)
    boot_size  = boot_mb * 2048
    root_start = boot_start + boot_size
    root_size  = root_mb * 2048
    def entry(start, size, ptype, bootable):
        return bytes([bootable]) + bytes((0xFE, 0xFF, 0xFF)) + bytes([ptype]) \
             + bytes((0xFE, 0xFF, 0xFF)) + struct.pack('<II', start, size)
    mbr = bytearray(512)
    mbr[446:462] = entry(boot_start, boot_size, 0x0C, 0x80)  # FAT32 LBA, bootable
    mbr[462:478] = entry(root_start, root_size, 0x83, 0x00)  # Linux ext4
    mbr[510:512] = b'\x55\xaa'
    f.seek(0); f.write(mbr)
    with open(work + '/boot.img', 'rb') as b: f.seek(boot_start * 512); f.write(b.read())
    with open(work + '/rootfs.img', 'rb') as r: f.seek(root_start * 512); f.write(r.read())
PYEOF
ls -la "$IMG"
echo "BUILD OK: dd if=$IMG of=/dev/sdX bs=4M conv=fsync status=progress"
