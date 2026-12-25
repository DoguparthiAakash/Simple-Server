#!/usr/bin/env bash
# Remove the nginx front-end module. Idempotent.
set -u
systemctl disable --now nginx 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq nginx 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y nginx 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm nginx 2>/dev/null || true
fi
echo "nginx removed"
exit 0
