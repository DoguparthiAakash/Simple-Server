#!/usr/bin/env bash
# Install the gitea module: lightweight self-hosted git service (single Go
# binary, arm64/amd64 autodetected, ~100 MB RSS — fine on a Pi Zero 2 W).
set -eu
if command -v gitea >/dev/null 2>&1; then
  echo "gitea already installed"
else
  GVER=1.22.1
  case "$(uname -m)" in
    aarch64|arm64) GOARCH=arm64 ;;
    armv6l|armv7l) GOARCH=arm-6 ;;
    x86_64)        GOARCH=amd64 ;;
    *) echo "unsupported arch $(uname -m)" >&2; exit 1 ;;
  esac
  URL="https://dl.gitea.com/gitea/${GVER}/gitea-${GVER}-linux-${GOARCH}"
  command -v curl >/dev/null 2>&1 || apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl >/dev/null 2>&1 || true
  curl -sfL "$URL" -o /usr/local/bin/gitea
  chmod +x /usr/local/bin/gitea
  getent passwd gitea >/dev/null || useradd -r -m -d /var/lib/gitea -s /usr/sbin/nologin gitea
  mkdir -p /var/lib/gitea/custom /var/lib/gitea/data /var/log/gitea
  chown -R gitea:gitea /var/lib/gitea /var/log/gitea
fi
cat > /etc/systemd/system/gitea.service <<'EOF'
[Unit]
Description=Gitea git service
After=network-online.target

[Service]
User=gitea
ExecStart=/usr/local/bin/gitea web --config /var/lib/gitea/app.ini --port 3000
Restart=always
RestartSec=5
MemoryMax=160M

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now gitea 2>/dev/null || true
echo "gitea installed (web UI on :3000)"
