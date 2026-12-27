#!/usr/bin/env bash
# Remove the cuberite module. Idempotent.
set -u
systemctl disable --now cuberite 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq cuberite 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y cuberite 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm cuberite 2>/dev/null || true
fi
echo "cuberite removed"
exit 0
