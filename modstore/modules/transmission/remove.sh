#!/usr/bin/env bash
# Remove the transmission module. Idempotent.
set -u
systemctl disable --now transmission-daemon 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq transmission-daemon 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y transmission-daemon 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm transmission-daemon 2>/dev/null || true
fi
echo "transmission removed"
exit 0
