#!/usr/bin/env bash
# Status: exit 0 when transmission is installed and running.
command -v transmission-daemon >/dev/null 2>&1 || exit 1
systemctl is-active --quiet transmission-daemon 2>/dev/null && { echo "transmission: installed, running"; exit 0; }
echo "transmission: installed, not running"
exit 0
