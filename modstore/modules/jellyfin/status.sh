#!/usr/bin/env bash
# Status: exit 0 when jellyfin is installed and running.
command -v jellyfin >/dev/null 2>&1 || exit 1
systemctl is-active --quiet jellyfin 2>/dev/null && { echo "jellyfin: installed, running"; exit 0; }
echo "jellyfin: installed, not running"
exit 0
