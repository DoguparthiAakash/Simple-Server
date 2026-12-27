#!/usr/bin/env bash
# Install the kiwix module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v kiwix-serve >/dev/null 2>&1; then
  echo "kiwix already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq kiwix
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y kiwix
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm kiwix
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now kiwix-serve 2>/dev/null || service kiwix-serve start 2>/dev/null || true
echo "kiwix installed"
