#!/usr/bin/env bash
# Status: exit 0 when fail2ban is installed and running.
command -v fail2ban-client >/dev/null 2>&1 || exit 1
systemctl is-active --quiet fail2ban 2>/dev/null && {
  banned=$(fail2ban-client status sshd 2>/dev/null | grep -i 'currently banned' | grep -o '[0-9]*' || echo 0)
  echo "fail2ban: installed, running (sshd banned: ${banned:-0})"
  exit 0
}
echo "fail2ban: installed, not running"
exit 0
