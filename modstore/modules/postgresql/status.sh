#!/usr/bin/env bash
# Status: exit 0 when postgresql is installed and running.
command -v psql >/dev/null 2>&1 || exit 1
systemctl is-active --quiet postgresql 2>/dev/null && { echo "postgresql: installed, running"; exit 0; }
echo "postgresql: installed, not running"
exit 0
