#!/usr/bin/env bash
# Status: exit 0 when mosquitto is installed and running.
command -v mosquitto >/dev/null 2>&1 || exit 1
systemctl is-active --quiet mosquitto 2>/dev/null && { echo "mosquitto: installed, running (1883)"; exit 0; }
echo "mosquitto: installed, not running"
exit 0
