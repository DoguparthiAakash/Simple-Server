#!/usr/bin/env bash
# Status: exit 0 when gitea is installed.
command -v gitea >/dev/null 2>&1 || exit 1
systemctl is-active --quiet gitea 2>/dev/null && { echo "gitea: installed, running (:3000)"; exit 0; }
echo "gitea: installed, not running"
exit 0
