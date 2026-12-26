#!/usr/bin/env bash
# Remove the nfs-server module. Idempotent.
set -u
systemctl disable --now nfs-server 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq nfs-kernel-server 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y nfs-kernel-server 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm nfs-kernel-server 2>/dev/null || true
fi
echo "nfs-server removed"
exit 0
