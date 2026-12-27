#!/usr/bin/env bash
# Install the nginx front-end module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v nginx >/dev/null 2>&1; then
  echo "nginx already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y nginx
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm nginx
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now nginx 2>/dev/null || service nginx start 2>/dev/null || true
echo "nginx installed"
