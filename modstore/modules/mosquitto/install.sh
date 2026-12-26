#!/usr/bin/env bash
# Install the mosquitto MQTT broker module. Idempotent; works on apt/dnf/pacman.
set -eu
if command -v mosquitto >/dev/null 2>&1; then
  echo "mosquitto already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq mosquitto mosquitto-clients
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y mosquitto
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm mosquitto
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
# Pi-friendly config: listen on LAN, allow local pub/sub, keep memory tiny.
conf=/etc/mosquitto/conf.d/simple-server.conf
if [ -d /etc/mosquitto/conf.d ] && [ ! -f "$conf" ]; then
  printf 'listener 1883\nallow_anonymous false\npersistence false\nlog_dest syslog\n' > "$conf"
fi
systemctl enable --now mosquitto 2>/dev/null || service mosquitto start 2>/dev/null || true
echo "mosquitto installed (note: anonymous access disabled; create users with 'mosquitto_passwd')"
