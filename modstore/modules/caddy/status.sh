#!/usr/bin/env bash
# Status: exit 0 when caddy is installed.
command -v caddy >/dev/null 2>&1 || exit 1
systemctl is-active --quiet caddy 2>/dev/null && { echo "caddy: installed, running (80/443)"; exit 0; }
echo "caddy: installed, not running"
exit 0
