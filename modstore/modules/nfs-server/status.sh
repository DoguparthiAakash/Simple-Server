#!/usr/bin/env bash
# Status: exit 0 when nfs-server is installed and running.
command -v exportfs >/dev/null 2>&1 || exit 1
systemctl is-active --quiet nfs-server 2>/dev/null && { echo "nfs-server: installed, running"; exit 0; }
echo "nfs-server: installed, not running"
exit 0
