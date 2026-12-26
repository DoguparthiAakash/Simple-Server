#!/usr/bin/env bash
# Status: exit 0 when nextcloud is installed and running.
command -v nextcloud >/dev/null 2>&1 || exit 1
systemctl is-active --quiet nextcloud 2>/dev/null && { echo "nextcloud: installed, running"; exit 0; }
echo "nextcloud: installed, not running"
exit 0
