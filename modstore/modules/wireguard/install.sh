#!/usr/bin/env bash
# Install the WireGuard VPN module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v wg >/dev/null 2>&1; then
  echo "wireguard already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq wireguard
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y wireguard-tools
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm wireguard-tools
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
echo "wireguard installed. Configure peers in /etc/wireguard/wg0.conf, then:"
echo "  systemctl enable --now wg-quick@wg0"
