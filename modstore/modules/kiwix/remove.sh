#!/usr/bin/env bash
# Remove the kiwix module. Idempotent.
set -u
systemctl disable --now kiwix-serve 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq kiwix 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y kiwix 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm kiwix 2>/dev/null || true
fi
echo "kiwix removed"
exit 0
