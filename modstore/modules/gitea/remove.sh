#!/usr/bin/env bash
# Remove the gitea module. Keeps repositories in /var/lib/gitea.
set -u
systemctl disable --now gitea 2>/dev/null || true
rm -f /etc/systemd/system/gitea.service /usr/local/bin/gitea
systemctl daemon-reload 2>/dev/null || true
echo "gitea removed (repos kept in /var/lib/gitea)"
exit 0
