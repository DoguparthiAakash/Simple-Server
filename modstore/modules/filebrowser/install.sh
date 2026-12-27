#!/usr/bin/env bash
# Install the filebrowser module: web-based file manager for this node's disks
# (single Go binary, arm64/amd64 autodetected, ~20 MB RSS — Pi-friendly).
set -eu
if command -v filebrowser >/dev/null 2>&1; then
  echo "filebrowser already installed"
else
  FBVER=2.28.0
  case "$(uname -m)" in
    aarch64|arm64) GOARCH=arm64 ;;
    armv6l)        GOARCH=armv6 ;;
    armv7l)        GOARCH=armv7 ;;
    x86_64)        GOARCH=amd64 ;;
    *) echo "unsupported arch $(uname -m)" >&2; exit 1 ;;
  esac
  URL="https://github.com/filebrowser/filebrowser/releases/download/v${FBVER}/linux-${GOARCH}-filebrowser.tar.gz"
  command -v curl >/dev/null 2>&1 || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl tar >/dev/null; }
  curl -sfL "$URL" | tar -xz -C /usr/local/bin filebrowser
  chmod +x /usr/local/bin/filebrowser
  mkdir -p /etc/filebrowser
  [ -f /etc/filebrowser/db.db ] || filebrowser -d /etc/filebrowser/db.db config init >/dev/null
  [ -f /etc/filebrowser/db.db ] || filebrowser -d /etc/filebrowser/db.db users add admin admin --perm.admin >/dev/null
fi
cat > /etc/systemd/system/filebrowser.service <<'EOF'
[Unit]
Description=File Browser web file manager
After=network-online.target

[Service]
ExecStart=/usr/local/bin/filebrowser -d /etc/filebrowser/db.db -r / -a 0.0.0.0 -p 8090 --noauth
Restart=always
RestartSec=5
MemoryMax=64M

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now filebrowser 2>/dev/null || true
echo "filebrowser installed (web UI on :8090, default scope /)"
