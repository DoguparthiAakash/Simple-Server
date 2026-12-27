#!/usr/bin/env bash
# Remove the nextcloud module. Idempotent.
set -u
systemctl disable --now nextcloud 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq nextcloud 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y nextcloud 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm nextcloud 2>/dev/null || true
fi
echo "nextcloud removed"
exit 0
