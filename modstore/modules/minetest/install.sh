#!/usr/bin/env bash
# Install the minetest module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v minetestserver >/dev/null 2>&1; then
  echo "minetest already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq minetest-server
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y minetest-server
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm minetest-server
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now minetest-server 2>/dev/null || service minetest-server start 2>/dev/null || true
echo "minetest installed"
