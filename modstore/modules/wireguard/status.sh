#!/usr/bin/env bash
# Status: exit 0 when the wireguard tools are installed.
command -v wg >/dev/null 2>&1 || exit 1
echo "wireguard: installed"
exit 0
