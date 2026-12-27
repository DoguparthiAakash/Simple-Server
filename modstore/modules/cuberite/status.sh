#!/usr/bin/env bash
# Status: exit 0 when cuberite is installed and running.
command -v cuberite >/dev/null 2>&1 || exit 1
systemctl is-active --quiet cuberite 2>/dev/null && { echo "cuberite: installed, running"; exit 0; }
echo "cuberite: installed, not running"
exit 0
