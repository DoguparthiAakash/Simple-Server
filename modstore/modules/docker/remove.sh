#!/usr/bin/env bash
# Remove the docker module. Keeps images/volumes (/var/lib/docker) unless purged.
set -u
systemctl disable --now docker 2>/dev/null || true
if command -v apt-get >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq docker.io 2>/dev/null || true
elif command -v dnf >/dev/null 2>&1; then
  dnf remove -y docker moby-engine 2>/dev/null || true
elif command -v pacman >/dev/null 2>&1; then
  pacman -R --noconfirm docker 2>/dev/null || true
fi
echo "docker removed (images kept in /var/lib/docker if present)"
exit 0
