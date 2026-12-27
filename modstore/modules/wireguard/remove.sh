#!/usr/bin/env bash
# Remove the WireGuard VPN module. Idempotent.
set -u
systemctl disable --now wg-quick@wg0 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq wireguard 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y wireguard-tools 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm wireguard-tools 2>/dev/null || true
fi
echo "wireguard removed (configs under /etc/wireguard kept)"
exit 0
