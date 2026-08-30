#!/bin/bash

# ==============================================================
#   Simple-Server - macOS Uninstaller
#   Usage: sudo bash uninstall-mac.sh
# ==============================================================

set -e

INSTALL_DIR="/opt/simple-server"
LAUNCH_DIR="/Library/LaunchDaemons"

echo "Stopping services..."
launchctl unload "$LAUNCH_DIR/com.simpleserver.orchestrator.plist" 2>/dev/null || true
launchctl unload "$LAUNCH_DIR/com.simpleserver.sysdaemon.plist"   2>/dev/null || true

echo "Removing launchd plists..."
rm -f "$LAUNCH_DIR/com.simpleserver.orchestrator.plist"
rm -f "$LAUNCH_DIR/com.simpleserver.sysdaemon.plist"

echo "Removing installation directory..."
rm -rf "$INSTALL_DIR"

echo ""
echo "Simple-Server has been uninstalled."
