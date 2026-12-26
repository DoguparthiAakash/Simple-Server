#!/usr/bin/env bash
# Install the postgresql module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v psql >/dev/null 2>&1; then
  echo "postgresql already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y postgresql
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm postgresql
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now postgresql 2>/dev/null || service postgresql start 2>/dev/null || true
echo "postgresql installed"
