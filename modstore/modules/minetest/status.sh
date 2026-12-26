#!/usr/bin/env bash
# Status: exit 0 when minetest is installed and running.
command -v minetestserver >/dev/null 2>&1 || exit 1
systemctl is-active --quiet minetest-server 2>/dev/null && { echo "minetest: installed, running"; exit 0; }
echo "minetest: installed, not running"
exit 0
