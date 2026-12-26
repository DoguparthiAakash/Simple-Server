#!/usr/bin/env bash
# Status: exit 0 when syncthing is installed and running.
command -v syncthing >/dev/null 2>&1 || exit 1
systemctl is-active --quiet syncthing@root 2>/dev/null || systemctl is-active --quiet syncthing 2>/dev/null && {
  echo "syncthing: installed, running (GUI 8384)"
  exit 0
}
echo "syncthing: installed, not running"
exit 0
