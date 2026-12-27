#!/usr/bin/env bash
# Remove the mosquitto module. Idempotent.
set -eu
if ! command -v mosquitto >/dev/null 2>&1; then
  echo "mosquitto not installed"; exit 0
fi
systemctl disable --now mosquitto 2>/dev/null || service mosquitto stop 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq mosquitto mosquitto-clients
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y mosquitto
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm mosquitto
fi
rm -f /etc/mosquitto/conf.d/simple-server.conf
echo "mosquitto removed"
