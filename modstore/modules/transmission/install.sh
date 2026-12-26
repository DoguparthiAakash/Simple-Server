#!/usr/bin/env bash
# Install the transmission module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v transmission-daemon >/dev/null 2>&1; then
  echo "transmission already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq transmission-daemon
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y transmission-daemon
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm transmission-daemon
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now transmission-daemon 2>/dev/null || service transmission-daemon start 2>/dev/null || true
echo "transmission installed"
