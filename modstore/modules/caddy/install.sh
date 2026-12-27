#!/usr/bin/env bash
# Install the caddy module: modern web server / reverse proxy with automatic HTTPS.
# Idempotent; works on apt/dnf/pacman.
set -eu
if command -v caddy >/dev/null 2>&1; then
  echo "caddy already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq caddy
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q caddy || { echo "dnf: caddy not in repos" >&2; exit 1; }
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm caddy
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now caddy 2>/dev/null || service caddy start 2>/dev/null || true
echo "caddy installed (HTTP on :80, HTTPS on :443)"
