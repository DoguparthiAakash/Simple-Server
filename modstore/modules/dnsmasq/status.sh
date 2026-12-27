#!/usr/bin/env bash
# Status: exit 0 when dnsmasq is installed.
command -v dnsmasq >/dev/null 2>&1 || exit 1
systemctl is-active --quiet dnsmasq 2>/dev/null && { echo "dnsmasq: installed, running (:53)"; exit 0; }
echo "dnsmasq: installed, not running"
exit 0
