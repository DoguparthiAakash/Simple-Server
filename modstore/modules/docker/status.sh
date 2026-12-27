#!/usr/bin/env bash
# Status: exit 0 when docker is installed.
command -v docker >/dev/null 2>&1 || exit 1
systemctl is-active --quiet docker 2>/dev/null && { echo "docker: installed, running ($(docker ps -q 2>/dev/null | wc -l) containers up)"; exit 0; }
echo "docker: installed, not running"
exit 0
