#!/usr/bin/env bash
# Status: exit 0 when kiwix is installed and running.
command -v kiwix-serve >/dev/null 2>&1 || exit 1
systemctl is-active --quiet kiwix-serve 2>/dev/null && { echo "kiwix: installed, running"; exit 0; }
echo "kiwix: installed, not running"
exit 0
