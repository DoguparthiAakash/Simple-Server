#!/usr/bin/env bash
# Remove the fail2ban module. Idempotent.
set -eu
if ! command -v fail2ban-client >/dev/null 2>&1; then
  echo "fail2ban not installed"; exit 0
fi
systemctl disable --now fail2ban 2>/dev/null || service fail2ban stop 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq fail2ban
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y fail2ban
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm fail2ban
fi
rm -f /etc/fail2ban/jail.d/simple-server.local
echo "fail2ban removed"
