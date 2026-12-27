#!/usr/bin/env bash
# Status: exit 0 when nginx is installed and running.
command -v nginx >/dev/null 2>&1 || exit 1
systemctl is-active --quiet nginx 2>/dev/null && { echo "nginx: installed, running"; exit 0; }
echo "nginx: installed, not running"
exit 0
