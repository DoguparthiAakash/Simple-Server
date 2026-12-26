#!/usr/bin/env bash
# Remove the minetest module. Idempotent.
set -u
systemctl disable --now minetest-server 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq minetest-server 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y minetest-server 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm minetest-server 2>/dev/null || true
fi
echo "minetest removed"
exit 0
