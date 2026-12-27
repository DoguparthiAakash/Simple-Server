#!/usr/bin/env bash
# Remove the syncthing module. Idempotent.
set -eu
if ! command -v syncthing >/dev/null 2>&1; then
  echo "syncthing not installed"; exit 0
fi
systemctl disable --now syncthing@root 2>/dev/null || true
systemctl disable --now syncthing 2>/dev/null || service syncthing stop 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq syncthing
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y syncthing
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm syncthing
fi
rm -rf /etc/systemd/system/syncthing.service.d
echo "syncthing removed (shared folders under ~/Syncthing were kept)"
