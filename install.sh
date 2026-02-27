#!/bin/bash

# Simple-Server Headless Installer for Debian/Ubuntu
# Run as root: curl -sSL https://... | sudo bash

set -e

echo "Starting Simple-Server Installation..."

# 1. Update and install dependencies
echo "Installing system dependencies..."
apt-get update
apt-get install -y qemu-kvm libvirt-clients libvirt-daemon-system bridge-utils lxc dnsmasq build-essential golang-go

# 2. Setup directory structure
echo "Setting up /opt/simple-server..."
mkdir -p /opt/simple-server/images
cp -r web /opt/simple-server/

# 3. Compiling the binary
echo "Compiling Simple-Server..."
go build -o /opt/simple-server/server cmd/server/main.go

# 4. Install systemd service
echo "Installing systemd service..."
cp deploy/simple-server.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable simple-server
systemctl restart simple-server

echo "-------------------------------------------------------"
echo "Installation Complete!"
echo "Simple-Server is now running as a background service."
echo "Access the dashboard at: https://$(hostname -I | awk '{print $1}'):9090"
echo "Default Credentials: admin / admin"
echo "-------------------------------------------------------"
