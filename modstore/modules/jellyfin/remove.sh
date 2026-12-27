#!/usr/bin/env bash
# Remove the jellyfin module. Idempotent.
set -u
systemctl disable --now jellyfin 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq jellyfin 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y jellyfin 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm jellyfin 2>/dev/null || true
fi
echo "jellyfin removed"
exit 0
