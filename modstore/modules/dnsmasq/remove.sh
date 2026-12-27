#!/usr/bin/env bash
# Remove the dnsmasq module. Idempotent.
set -u
systemctl disable --now dnsmasq 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq dnsmasq 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y dnsmasq 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm dnsmasq 2>/dev/null || true
fi
echo "dnsmasq removed"
exit 0
