#!/usr/bin/env bash
# Install the jellyfin module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v jellyfin >/dev/null 2>&1; then
  echo "jellyfin already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq jellyfin
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y jellyfin
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm jellyfin
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now jellyfin 2>/dev/null || service jellyfin start 2>/dev/null || true
echo "jellyfin installed"
