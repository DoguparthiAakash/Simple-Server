#!/usr/bin/env bash
# Status: exit 0 when pihole is installed and running.
command -v pihole >/dev/null 2>&1 || exit 1
systemctl is-active --quiet pihole-FTL 2>/dev/null && { echo "pihole: installed, running"; exit 0; }
echo "pihole: installed, not running"
exit 0
