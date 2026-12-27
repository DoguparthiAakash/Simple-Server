#!/usr/bin/env bash
# Install the syncthing continuous file-sync module. Idempotent; apt/dnf/pacman.
set -eu
if command -v syncthing >/dev/null 2>&1; then
  echo "syncthing already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq syncthing
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y syncthing
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm syncthing
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
# Cap memory for the Pi: GOMEMLIMIT is respected by syncthing's Go runtime.
svc=/etc/systemd/system/syncthing.service.d/simple-server.conf
if [ -d /etc/systemd/system ] && [ ! -f "$svc" ]; then
  mkdir -p /etc/systemd/system/syncthing.service.d
  printf '[Service]\nEnvironment=GOMEMLIMIT=64MiB\nCPUWeight=50\n' > "$svc"
  systemctl daemon-reload 2>/dev/null || true
fi
systemctl enable --now syncthing@root 2>/dev/null || systemctl enable --now syncthing 2>/dev/null || service syncthing start 2>/dev/null || true
echo "syncthing installed (web UI on 8384, first start generates keys)"
