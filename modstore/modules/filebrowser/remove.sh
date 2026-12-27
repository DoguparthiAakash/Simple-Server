#!/usr/bin/env bash
# Remove the filebrowser module. Keeps the user database until purged.
set -u
systemctl disable --now filebrowser 2>/dev/null || true
rm -f /etc/systemd/system/filebrowser.service /usr/local/bin/filebrowser
systemctl daemon-reload 2>/dev/null || true
echo "filebrowser removed (db kept at /etc/filebrowser/db.db)"
exit 0
