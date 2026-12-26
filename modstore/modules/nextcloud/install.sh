#!/usr/bin/env bash
# Install the nextcloud module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v nextcloud >/dev/null 2>&1; then
  echo "nextcloud already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nextcloud
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y nextcloud
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm nextcloud
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now nextcloud 2>/dev/null || service nextcloud start 2>/dev/null || true
echo "nextcloud installed"
