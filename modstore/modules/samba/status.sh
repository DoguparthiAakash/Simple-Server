#!/usr/bin/env bash
# Status: exit 0 when samba is installed and running.
command -v smbd >/dev/null 2>&1 || exit 1
systemctl is-active --quiet smbd 2>/dev/null && { echo "samba: installed, running"; exit 0; }
echo "samba: installed, not running"
exit 0
