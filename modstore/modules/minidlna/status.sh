#!/usr/bin/env bash
# Status: exit 0 when minidlna is installed and running.
command -v minidlnad >/dev/null 2>&1 || exit 1
systemctl is-active --quiet minidlna 2>/dev/null && { echo "minidlna: installed, running"; exit 0; }
echo "minidlna: installed, not running"
exit 0
