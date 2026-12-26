#!/usr/bin/env bash
# Remove the postgresql module. Idempotent.
set -u
systemctl disable --now postgresql 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq postgresql 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y postgresql 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm postgresql 2>/dev/null || true
fi
echo "postgresql removed"
exit 0
