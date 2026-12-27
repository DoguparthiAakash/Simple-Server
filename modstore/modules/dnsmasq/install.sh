#!/usr/bin/env bash
# Install the dnsmasq module: lightweight DNS + DHCP server (Pi-perfect).
set -eu
if command -v dnsmasq >/dev/null 2>&1; then
  echo "dnsmasq already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q dnsmasq
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm dnsmasq
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now dnsmasq 2>/dev/null || service dnsmasq start 2>/dev/null || true
echo "dnsmasq installed (DNS :53, DHCP config in /etc/dnsmasq.conf)"
