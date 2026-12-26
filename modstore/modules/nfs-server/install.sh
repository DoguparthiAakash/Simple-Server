#!/usr/bin/env bash
# Install the nfs-server module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v exportfs >/dev/null 2>&1; then
  echo "nfs-server already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nfs-kernel-server
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y nfs-kernel-server
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm nfs-kernel-server
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now nfs-server 2>/dev/null || service nfs-server start 2>/dev/null || true
echo "nfs-server installed"
