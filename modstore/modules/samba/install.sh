#!/usr/bin/env bash
# Install the samba module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v smbd >/dev/null 2>&1; then
  echo "samba already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq samba
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y samba
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm samba
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now smbd 2>/dev/null || service smbd start 2>/dev/null || true
echo "samba installed"
