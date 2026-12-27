#!/usr/bin/env bash
# Remove the caddy module. Idempotent.
set -u
systemctl disable --now caddy 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq caddy 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y caddy 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm caddy 2>/dev/null || true
fi
echo "caddy removed"
exit 0
