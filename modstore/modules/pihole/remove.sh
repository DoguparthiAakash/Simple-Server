#!/usr/bin/env bash
# Remove the pihole module. Idempotent.
set -u
systemctl disable --now pihole-FTL 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq pihole 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y pihole 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm pihole 2>/dev/null || true
fi
echo "pihole removed"
exit 0
