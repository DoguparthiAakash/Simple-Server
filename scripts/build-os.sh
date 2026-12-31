#!/usr/bin/env bash
# scripts/build-os.sh — build SimplePi OS: a minimal Buildroot-based
# Raspberry Pi Zero 2 W appliance image (musl + busybox + runit supervision,
# Alpine-style userland). Fully rootless: no sudo, no loop devices, no chroot.
#
# Pipeline:
#   1. host tool check (flex/bison/m4/bc/cpio/mkfs.vfat/mcopy — extracted
#      user-space from Debian packages via apt-get download + dpkg -x when
#      missing, same pattern as the custom-os pipelines)
#   2. Buildroot 2024.02.3 (pinned + sha256-verified) with the os/ external
#      tree -> bootlin aarch64 musl toolchain, kernel raspberrypi/linux
#      rpi-6.6.y pinned by SHA, wifi compiled in, no /lib/modules,
#      400 MB ext4 rootfs carrying the full Simple-Server stack
#   3. boot FAT32 via mtools: kernel8.img + bcm2710-rpi-zero-2-w.dtb + Pi
#      firmware blobs (pinned tag) + config.txt + cmdline.txt + the
#      DietPi-style /boot/simplepi.conf provisioning file
#   4. MBR assembly in python (same proven layout as
#      custom-os/build-image-rootless.sh: p1 FAT32 LBA 64 MB @ 1 MB,
#      p2 ext4 400 MB, signature 0x55AA)
#   5. <out>.img + <out>.img.gz + .sha256
#
# Usage: bash scripts/build-os.sh [output.img]
# Env overrides: BR (buildroot dir), WORK, JOBS
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$PWD/simple-server-pi-zero2w-minimal.img}"
WORK="${WORK:-$REPO/../work/os-build}"
JOBS="${JOBS:-$(nproc)}"
BOOT_MB=64
ROOT_MB=400
KERNEL_SHA="bba53a117a4a5c29da892962332ff1605990e17a"   # raspberrypi/linux rpi-6.6.y
FW_TAG="1.20241126"                                     # raspberrypi/firmware
BR_VERSION="2024.02.3"
BR_SHA256="ece7844cb9485422705c2b7f3dc07521fd2fbd1a612e835d204b200234103ca3"

mkdir -p "$WORK"

# ---- 1. host tools (user-space extraction, no root) ----------------------
ensure_tool() { # <cmd> <deb pkg...>
    command -v "$1" >/dev/null 2>&1 && return 0
    echo "[os] host tool '$1' missing — extracting user-space copy"
    local d="$WORK/hosttools" p
    mkdir -p "$d" && cd "$d"
    for p in "${@:2}"; do apt-get download "$p" >/dev/null 2>&1 || true; done
    for deb in ./*.deb; do dpkg -x "$deb" "$d" 2>/dev/null || true; done
    cd - >/dev/null
}
for pair in "flex:flex" "bison:bison" "m4:m4" "bc:bc" "cpio:cpio"; do
    ensure_tool "${pair%%:*}" "${pair##*:}"
done
ensure_tool mkfs.vfat dosfstools
ensure_tool mcopy mtools
export PATH="$WORK/hosttools/usr/bin:$WORK/hosttools/usr/sbin:$WORK/hosttools/sbin:$PATH"
# buildroot rejects empty components (::) in LD_LIBRARY_PATH/PATH — normalize
LD_LIBRARY_PATH="$WORK/hosttools/usr/lib/x86_64-linux-gnu:$WORK/hosttools/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_LIBRARY_PATH="$(printf '%s' "$LD_LIBRARY_PATH" | sed 's|::*:|:|g; s|^:||; s|:$||')"
export PATH="$(printf '%s' "$PATH" | sed 's|::*:|:|g; s|^:||; s|:$||')"

# ---- 2. buildroot --------------------------------------------------------
# fetch <url> <dest> <min_bytes> — unix-stable download: curl retries on
# transient network failures, then a hard size floor catches truncated
# responses (a previous run killed mid-transfer used to leave a 42 MB
# "kernel tarball" that broke tar). rm on any failure so the next run
# starts clean.
fetch() {
    local url="$1" dest="$2" min="${3:-1}"
    mkdir -p "$(dirname "$dest")"
    curl -sfL --retry 5 --retry-delay 3 --retry-all-errors -o "$dest" "$url" || {
        rm -f "$dest"; echo "!! download failed: $url"; return 1; }
    [ "$(stat -c%s "$dest" 2>/dev/null || echo 0)" -ge "$min" ] || {
        rm -f "$dest"; echo "!! download truncated/too small: $dest"; return 1; }
    return 0
}

BR="${BR:-$WORK/buildroot-$BR_VERSION}"
if [ ! -f "$BR/Makefile" ]; then
    echo "[os] fetching buildroot $BR_VERSION"
    fetch "https://buildroot.org/downloads/buildroot-$BR_VERSION.tar.gz" \
        "$WORK/buildroot-$BR_VERSION.tar.gz" 5000000
    echo "$BR_SHA256  $WORK/buildroot-$BR_VERSION.tar.gz" | sha256sum -c -
    mkdir -p "$BR"
    tar xzf "$WORK/buildroot-$BR_VERSION.tar.gz" -C "$BR" --strip-components=1
    # Host-GCC compat: buildroot 2024.02.3's m4 recipe (1.4.19) cannot build
    # on hosts whose gcc defaults to -std=gnu23 (>= 15, i.e. ubuntu-latest
    # runners) — the vendored gnulib mis-detects the C standard and host-m4
    # dies with "gl_oset.h: expected identifier or '(' before 'int'"
    # (CI runs #1-#3). Two-part fix, staged over the shipped recipe:
    #   1. bump the package to m4 1.4.21 (buildroot master's own recipe +
    #      hash, commits d9aabc1a + 875d6aed; tarball PGP-checked upstream);
    #   2. when host gcc >= 15, force -std=gnu17 for host-m4 (supported
    #      since gcc 8) — the same workaround upstream buildroot stable
    #      ships (commit 7a07a9d), so the vendored gnulib takes the plain
    #      __attribute__ path on ANY future default-std bump.
    mkdir -p "$BR/package/m4"
    cat > "$BR/package/m4/m4.mk" <<'EOF'
################################################################################
#
# m4
#
################################################################################

M4_VERSION = 1.4.21
M4_SOURCE = m4-$(M4_VERSION).tar.xz
M4_SITE = $(BR2_GNU_MIRROR)/m4
M4_LICENSE = GPL-3.0+
M4_LICENSE_FILES = COPYING
M4_CPE_ID_VENDOR = gnu
EOF
    if [ "$(gcc -dumpversion 2>/dev/null | cut -d. -f1)" -ge 15 ] 2>/dev/null; then
        echo 'HOST_M4_CONF_ENV = CFLAGS="$(HOST_CFLAGS) -std=gnu17"' \
            >> "$BR/package/m4/m4.mk"
        echo "[os] host gcc >= 15: forcing -std=gnu17 for host-m4"
    fi
    cat > "$BR/package/m4/m4.hash" <<'EOF'
# Locally calculated after checking pgp signature
sha256  f25c6ab51548a73a75558742fb031e0625d6485fe5f9155949d6486a2408ab66  m4-1.4.21.tar.xz
# License files, locally calculated
sha256  3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986  COPYING
EOF
    echo '$(eval $(host-autotools-package))' >> "$BR/package/m4/m4.mk"
fi

# ---- 3. firmware blobs ---------------------------------------------------
FW="$WORK/fw"; mkdir -p "$FW/brcm"
if [ ! -s "$FW/start.elf" ]; then
    echo "[os] fetching Pi firmware blobs ($FW_TAG)"
    for f in bootcode.bin start.elf fixup.dat; do
        fetch "https://raw.githubusercontent.com/raspberrypi/firmware/$FW_TAG/boot/$f" \
            "$FW/$f" 5000
    done
fi
if [ "$(stat -c%s "$FW/brcm/brcmfmac43436-sdio.bin" 2>/dev/null || echo 0)" -lt 100000 ]; then
    echo "[os] fetching brcmfmac43436 wifi firmware (RPi-Distro/firmware-nonfree)"
    for f in brcmfmac43436-sdio.bin brcmfmac43436-sdio.txt brcmfmac43436-sdio.clm_blob; do
        fetch "https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/master/brcm/$f" \
            "$FW/brcm/$f" 500
    done
fi

# ---- 3b. derive pinned kernel + busybox configs (keeps the repo small) ----
# linux.config   = bcm2711_defconfig at the pinned SHA + our appliance fragment
# busybox.config = buildroot's default busybox.config + runit/ntpd applet enables
BOARD="$REPO/os/board/simplepi"
echo "[os] deriving kernel + busybox configs"
fetch "https://raw.githubusercontent.com/raspberrypi/linux/$KERNEL_SHA/arch/arm64/configs/bcm2711_defconfig" \
    "$BOARD/linux.config" 1000
grep -q '^CONFIG_' "$BOARD/linux.config" || { echo "!! linux.config does not look like a kernel defconfig"; exit 1; }
cat "$BOARD/linux-fragment" >> "$BOARD/linux.config"
cp "$BR/package/busybox/busybox.config" "$BOARD/busybox.config"
for sym in RUNSV RUNSVDIR SV SVLOGD NTPD PGREP PKILL NETSTAT; do
    sed -i "s|^# CONFIG_$sym is not set|CONFIG_$sym=y|" "$BOARD/busybox.config"
    grep -qs "^CONFIG_$sym=" "$BOARD/busybox.config" || \
        echo "CONFIG_$sym=y" >> "$BOARD/busybox.config"
done

# ---- 3c. pre-extract the kernel with the SYSTEM tar -----------------------
# Buildroot builds its own host tar and that tar races on github codeload
# tarballs with --strip-components ("Directory renamed before its status
# could be extracted") — non-deterministic, it killed a full build once.
# Instead: extract here with the system tar, and hand the tree to buildroot
# via LINUX_OVERRIDE_SRCDIR (the official local-source mechanism): buildroot
# rsyncs it into out/build/linux-custom, no tar involved.
KTARB="$WORK/dl/linux/linux-$KERNEL_SHA.tar.gz"
KSRC="$WORK/ksrc/linux-$KERNEL_SHA"
FRESH_KSRC=0
if [ ! -d "$KSRC" ]; then
    FRESH_KSRC=1
    echo "[os] pre-extracting kernel source (system tar)"
    mkdir -p "$WORK/dl/linux" "$WORK/ksrc"
    # Intact 231 MB gzip tarball, or re-download: a partial transfer from an
    # interrupted run is detected with gzip -t and discarded.
    if [ -s "$KTARB" ] && gzip -t "$KTARB" 2>/dev/null; then
        echo "[os] kernel tarball intact ($(du -h "$KTARB" | cut -f1))"
    else
        rm -f "$KTARB"
        fetch "https://github.com/raspberrypi/linux/archive/$KERNEL_SHA.tar.gz" \
            "$KTARB" 200000000
        gzip -t "$KTARB" || { echo "!! kernel tarball corrupt"; exit 1; }
    fi
    rm -rf "$KSRC" "$WORK/kext"; mkdir -p "$WORK/kext"
    tar -xzf "$KTARB" -C "$WORK/kext"
    mv "$WORK/kext/linux-$KERNEL_SHA" "$KSRC"
    rm -rf "$WORK/kext"
fi
# On a FRESH extraction wipe any stale override target so buildroot's
# rsync starts clean; on a resume keep out/build/linux-custom so the
# kernel's own make continues incrementally (a wipe costs a full rebuild).
if [ "$FRESH_KSRC" = 1 ]; then
    rm -rf "$WORK/out/build/linux-custom"
fi

# ---- 3d. fetch mongoose for the simple-server package ---------------------
# Local-site buildroot packages skip the download machinery, so the package
# recipe expects these two files in $(DL_DIR) ($WORK/dl), fetched here.
# PLAIN names (mongoose.c / mongoose.h): the amalgamated source includes
# "mongoose.h", and the recipe compiles $(DL_DIR)/mongoose.c in place —
# versioned filenames would break the #include resolution.
if [ ! -s "$WORK/dl/mongoose.c" ]; then
    echo "[os] fetching mongoose 7.14 for the simple-server package"
    mkdir -p "$WORK/dl"
    fetch "https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.c" \
        "$WORK/dl/mongoose.c" 500000
    fetch "https://raw.githubusercontent.com/cesanta/mongoose/7.14/mongoose.h" \
        "$WORK/dl/mongoose.h" 50000
fi

# ---- 3e. stage the wifi firmware into the rootfs overlay ------------------
# The Zero 2 W has no ethernet; without brcmfmac43436 blobs in /lib/firmware
# the appliance would have no network at all.
BRCM_DIR="$REPO/os/board/simplepi/rootfs-overlay/lib/firmware/brcm"
mkdir -p "$BRCM_DIR"
cp "$FW"/brcm/* "$BRCM_DIR/"

# ---- 4. buildroot build (kernel + musl rootfs + simple-server) -----------
# LINUX_OVERRIDE_SRCDIR: buildroot rsyncs the system-tar-extracted kernel
# tree instead of downloading/extracting (deterministic, no host-tar race).
echo "[os] buildroot defconfig + build (jobs=$JOBS)"
make -C "$BR" O="$WORK/out" BR2_EXTERNAL="$REPO/os" BR2_DL_DIR="$WORK/dl" \
    LINUX_OVERRIDE_SRCDIR="$KSRC" simplepi_defconfig
# The simple-server package rsyncs the repo (local site) but its extract
# stamp does NOT track source edits — dirclean it so every run rebuilds it
# from the CURRENT repo state (2 small C files, ~15 s).
make -C "$BR" O="$WORK/out" BR2_EXTERNAL="$REPO/os" BR2_DL_DIR="$WORK/dl" \
    LINUX_OVERRIDE_SRCDIR="$KSRC" simple-server-dirclean >/dev/null 2>&1 || true
make -C "$BR" O="$WORK/out" BR2_EXTERNAL="$REPO/os" BR2_DL_DIR="$WORK/dl" \
    LINUX_OVERRIDE_SRCDIR="$KSRC" -j"$JOBS"

IMAGES="$WORK/out/images"
[ -f "$IMAGES/Image" ]                 || { echo "!! kernel Image missing"; exit 1; }
[ -f "$IMAGES/rootfs.ext4" ]           || { echo "!! rootfs.ext4 missing"; exit 1; }
[ -f "$IMAGES/bcm2710-rpi-zero-2-w.dtb" ] || { echo "!! zero2w dtb missing"; exit 1; }

# sanity: boot-critical kernel options must be built-in
KCFG=$(ls "$WORK"/out/build/linux-*/.config)
grep -q '^CONFIG_MMC_BCM2835_SDHOST=y' "$KCFG" || { echo "!! SD host driver not built-in"; exit 1; }
grep -q '^CONFIG_BRCMFMAC=y'           "$KCFG" || { echo "!! wifi driver not built-in"; exit 1; }
grep -q '^CONFIG_EXT4_FS=y'           "$KCFG" || { echo "!! ext4 not built-in"; exit 1; }
grep -q '^# CONFIG_MODULES is not set' "$KCFG" || { echo "!! module tree present"; exit 1; }

# ---- 5. boot partition ---------------------------------------------------
BOOTFAT="$WORK/bootfat"; rm -rf "$BOOTFAT"; mkdir -p "$BOOTFAT"
gzip -9 -c "$IMAGES/Image" > "$BOOTFAT/kernel8.img"
cp "$IMAGES/bcm2710-rpi-zero-2-w.dtb" "$BOOTFAT/"
cp "$FW/bootcode.bin" "$FW/start.elf" "$FW/fixup.dat" "$BOOTFAT/"
cat > "$BOOTFAT/config.txt" <<'EOF'
# SimplePi OS — Raspberry Pi Zero 2 W (buildroot minimal)
arm_64bit=1
kernel=kernel8.img
gpu_mem=16
enable_uart=1
disable_splash=1
dtparam=audio=off
EOF
cat > "$BOOTFAT/cmdline.txt" <<'EOF'
console=tty1 console=serial0,115200 root=/dev/mmcblk0p2 rootfstype=ext4 fsck.repair=yes rootwait
EOF
cat > "$BOOTFAT/simplepi.conf" <<'EOF'
# SimplePi OS first-boot provisioning (DietPi-style).
# Fill in your wifi credentials, write the card, boot — that's it.
HOSTNAME=simplepi
WIFI_SSID=
WIFI_PSK=
EOF

truncate -s "${BOOT_MB}M" "$WORK/boot.img"
mkfs.vfat -F 32 -n BOOT "$WORK/boot.img" $((BOOT_MB * 1024)) >/dev/null
mcopy -o -s -i "$WORK/boot.img" "$BOOTFAT"/* ::/

# ---- 6. rootfs partition -------------------------------------------------
cp "$IMAGES/rootfs.ext4" "$WORK/rootfs.img"

# ---- 7. MBR + final image ------------------------------------------------
python3 - "$WORK" "$OUT" "$BOOT_MB" "$ROOT_MB" <<'PYEOF'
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

gzip -9 -c "$OUT" > "$OUT.gz"
sha256sum "$OUT" "$OUT.gz" > "$OUT.sha256"
echo "[os] BUILD OK"
ls -la "$OUT" "$OUT.gz" "$OUT.sha256"
echo "[os] flash: dd if=$OUT of=/dev/sdX bs=4M conv=fsync status=progress"
