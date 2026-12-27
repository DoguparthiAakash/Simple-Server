#!/usr/bin/env bash
# Install the fail2ban SSH brute-force protection module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v fail2ban-client >/dev/null 2>&1; then
  echo "fail2ban already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fail2ban
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y fail2ban
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm fail2ban
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
# Small-memory jail config (Pi Zero 2 W friendly): only sshd, small loglevel.
conf=/etc/fail2ban/jail.d/simple-server.local
if [ ! -f "$conf" ] && [ -d /etc/fail2ban ]; then
  printf '[DEFAULT]\nbackend = systemd\nbantime = 1h\nfindtime = 10m\nmaxretry = 5\n\n[sshd]\nenabled = true\n' > "$conf"
fi
systemctl enable --now fail2ban 2>/dev/null || service fail2ban start 2>/dev/null || true
echo "fail2ban installed"
