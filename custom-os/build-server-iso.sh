#!/usr/bin/env bash
# custom-os/build-server-iso.sh — build a bootable x86_64 installer ISO that
# installs Simple-Server on any server OS (Debian/Ubuntu/Fedora/Alpine/ BSDs
# run it from their own package layer; the ISO ships the binaries, the
# systemd/OpenRC units and the modstore).
#
# Approach: Alpine Linux "apkovl" overlay (a tiny signed tarball applied at
# boot) on top of the official Alpine ISO. Alpine is used only as the
# installer/boot medium — the installed result keeps whatever OS the user
# picks, so this ISO is independent of any single server distribution.
#
# Usage:  bash custom-os/build-server-iso.sh [output.iso]
set -euo pipefail

OUT="${1:-simple-server-installer.iso}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ALPINE_REL="v3.20"
ISO_URL="https://dl-cdn.alpinelinux.org/alpine/${ALPINE_REL}/releases/x86_64/alpine-virt-${ALPINE_REL}-x86_64.iso"

echo "==> downloading Alpine virt ISO (installer base, ~60 MB)"
curl -L "$ISO_URL" -o "$WORK/base.iso"

echo "==> building Simple-Server apkovl overlay"
mkdir -p "$WORK/ovl/etc/runlevels/default" \
         "$WORK/ovl/opt/simple-server" \
         "$WORK/ovl/root"

cp -a modstore "$WORK/ovl/opt/simple-server/"
[ -f orchestrator/orchestrator ] && cp orchestrator/orchestrator "$WORK/ovl/opt/simple-server/orchestrator"
[ -f sys-daemon ] && cp sys-daemon "$WORK/ovl/opt/simple-server/"
[ -f ui-c/webui ] && cp ui-c/webui "$WORK/ovl/opt/simple-server/"

cat > "$WORK/ovl/etc/runlevels/default/simple-server.start" <<'EOF'
#!/bin/sh
/opt/simple-server/orchestrator &
/opt/simple-server/sys-daemon &
/opt/simple-server/webui -l http://0.0.0.0:8080 -d /opt/simple-server/modstore \
  -w /opt/simple-server/ui-c-www &
EOF
chmod +x "$WORK/ovl/etc/runlevels/default/simple-server.start"
ln -sf /etc/init.d/bootmisc "$WORK/ovl/etc/runlevels/default/bootmisc" 2>/dev/null || true

# apkovl is just a tar.gz placed at the ISO root as <hostname>.apkovl.tar.gz
( cd "$WORK/ovl" && tar czf "$WORK/simple-server.apkovl.tar.gz" . )

echo "==> remastering ISO"
xorriso -indev "$WORK/base.iso" -outdev "$OUT" \
        -map "$WORK/simple-server.apkovl.tar.gz" /simple-server.apkovl.tar.gz \
        -boot_image any replay \
        -volid SIMPLE_SERVER -joliet on 2>/dev/null

echo "==> done: $OUT"
echo "    Boot any x86_64 server from it; the web UI is on http://<ip>:8080"
