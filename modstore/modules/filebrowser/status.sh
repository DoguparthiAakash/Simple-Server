#!/usr/bin/env bash
# Status: exit 0 when filebrowser is installed.
command -v filebrowser >/dev/null 2>&1 || exit 1
systemctl is-active --quiet filebrowser 2>/dev/null && { echo "filebrowser: installed, running (:8090)"; exit 0; }
echo "filebrowser: installed, not running"
exit 0
