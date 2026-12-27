#!/usr/bin/env bash
# Remove the minidlna module. Idempotent.
set -u
systemctl disable --now minidlna 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq minidlna 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y minidlna 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm minidlna 2>/dev/null || true
fi
echo "minidlna removed"
exit 0
