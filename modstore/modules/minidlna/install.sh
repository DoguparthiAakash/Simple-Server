#!/usr/bin/env bash
# Install the minidlna module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v minidlnad >/dev/null 2>&1; then
  echo "minidlna already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq minidlna
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y minidlna
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm minidlna
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now minidlna 2>/dev/null || service minidlna start 2>/dev/null || true
echo "minidlna installed"
