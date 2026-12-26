#!/usr/bin/env bash
# custom-os/build-pi-image.sh — build a bootable Raspberry Pi OS image with
# Simple-Server preinstalled (the "ISO for independent usage" for the Pi).
#
# The image is fully headless out of the box:
#   - SSH enabled (connect with PuTTY on port 22, host <pi-ip>)
#   - WiFi pairing configured from environment variables or a config file
#   - Simple-Server (orchestrator + web UI + sys-daemon) starts on first boot
#
# Headless pairing (PuTTY / WiFi), either export these or put them in a file:
#   SS_HOSTNAME=simpleserver      # hostname on the network
#   SS_WIFI_SSID="MyWiFi"         # WiFi network to pair with (optional; omit
#   SS_WIFI_PASS="secret"         #   to use Ethernet)
#   SS_USER=pi                    # SSH/PuTTY login user
#   SS_PASS=changeme              # SSH/PuTTY login password
#
# Usage:
#   sudo bash custom-os/build-pi-image.sh [armhf|arm64] [output.img]
#   sudo SS_WIFI_SSID=... SS_WIFI_PASS=... bash custom-os/build-pi-image.sh
set -euo pipefail

# The prototype hardware is the Pi Zero 2 W (quad A53, 512 MB). It boots both
# the 32-bit (armhf) and 64-bit (arm64) official images; armhf is the default
# here because 32-bit pointers use measurably less RAM on a 512 MB board and
# the armhf image also boots every older Pi. Use arm64 for a 64-bit userland.
ARCH="${1:-armhf}"
OUT="${2:-simple-server-pi-${ARCH}.img}"

# Pairing config: a file next to the script wins, then environment variables.
CFG="$(dirname "$0")/pairing.conf"
if [ -f "$CFG" ]; then
  echo "==> loading pairing config from $CFG"
  # shellcheck disable=SC1090
  source "$CFG"
fi
SS_HOSTNAME="${SS_HOSTNAME:-simpleserver}"
SS_USER="${SS_USER:-pi}"
SS_PASS="${SS_PASS:-changeme}"
SS_WIFI_SSID="${SS_WIFI_SSID:-}"
SS_WIFI_PASS="${SS_WIFI_PASS:-}"
SS_ORCH_PORT="${SS_ORCH_PORT:-9090}"   # full API/UI port
SS_WEBUI_PORT="${SS_WEBUI_PORT:-8080}" # light UI port

WORK="$(mktemp -d)"
trap 'sudo umount "$WORK/root/boot/firmware" "$WORK/root" 2>/dev/null || true; sudo losetup -d "$LOOP" 2>/dev/null || true; rm -rf "$WORK"' EXIT

mkdir -p "$WORK/root/boot/firmware"

echo "==> downloading Raspberry Pi OS Lite (${ARCH})"
case "$ARCH" in
  arm64) URL="https://downloads.raspberrypi.com/raspios_lite_arm64_latest" ;;
  armhf) URL="https://downloads.raspberrypi.com/raspios_lite_arm_latest" ;;
  *) echo "usage: build-pi-image.sh [arm64|armhf]"; exit 1 ;;
esac
curl -L "$URL" -o "$WORK/os.img.xz"
xzcat "$WORK/os.img.xz" > "$OUT"

echo "==> attaching loop device"
LOOP=$(sudo losetup --find --show -P "$OUT")
sudo partprobe "$LOOP"
sudo mount "${LOOP}p2" "$WORK/root"
sudo mount "${LOOP}p1" "$WORK/root/boot/firmware"

echo "==> installing Simple-Server"
sudo mkdir -p "$WORK/root/opt/simple-server" "$WORK/root/etc/simple-server" \
     "$WORK/root/var/lib/simple-server"
BIN_OK=1
for b in orchestrator/orchestrator ui-c/webui; do
  [ -f "$b" ] || { echo "!! $b not found — build first: cd orchestrator && make ; cd ui-c && make"; BIN_OK=0; }
done
[ -f sys-daemon ] || { echo "!! sys-daemon not found — cargo build --release (see docs/PI-ZERO2W.md)"; BIN_OK=0; }
[ "$BIN_OK" = 1 ] || exit 1
# Verify the binaries actually match the target: a Pi Zero 2 W runs armhf or
# aarch64 binaries — never x86_64 ones (the most common mistake when flashing
# from a PC build).
if command -v file >/dev/null 2>&1; then
  for b in orchestrator/orchestrator sys-daemon ui-c/webui; do
    if file "$b" | grep -q "x86-64\|x86_64"; then
      echo "!! $b is an x86_64 binary — cross-compile first (docs/PI-ZERO2W.md §2)"
      exit 1
    fi
  done
fi
sudo cp -a orchestrator/orchestrator "$WORK/root/opt/simple-server/orchestrator"
sudo cp -a sys-daemon "$WORK/root/opt/simple-server/"
sudo cp -a ui-c/webui "$WORK/root/opt/simple-server/"
sudo cp -a ui-c/www "$WORK/root/opt/simple-server/ui-c-www"
sudo cp -a modstore "$WORK/root/opt/simple-server/"
sudo cp deploy/simple-server-pi.service deploy/sys-daemon-pi.service \
        deploy/webui-pi.service "$WORK/root/etc/systemd/system/"
sudo chown -R root:root "$WORK/root/opt/simple-server"

echo "==> enabling services on boot"
for u in simple-server-pi sys-daemon-pi webui-pi; do
  sudo ln -sf "../$u.service" \
    "$WORK/root/etc/systemd/system/multi-user.target.wants/$u.service"
done

echo "==> Pi Zero 2 W tuning (prototype hardware)"
sudo sed -i 's/$/ cgroup_enable=cpuset cgroup_memory=1 cgroup_enable=memory quiet/' \
  "$WORK/root/boot/firmware/cmdline.txt"
sudo tee -a "$WORK/root/boot/firmware/config.txt" >/dev/null <<'EOF'
# --- Simple-Server Zero 2 W profile ---
gpu_mem=16          # smallest GPU split: the UI is headless
dtparam=audio=off   # no sound stack: frees RAM + CPU
enable_uart=0       # UART console off by default
EOF
echo "$SS_HOSTNAME" | sudo tee "$WORK/root/etc/hostname" >/dev/null
sudo sed -i "s/raspberrypi/$SS_HOSTNAME/g" "$WORK/root/etc/hosts" || true

echo "==> headless setup: SSH for PuTTY + user '$SS_USER'"
# Modern Raspberry Pi OS: create the user at first boot via userconf.txt
# (PuTTY connects with SS_USER / SS_PASS; change the password after login).
PASS_HASH=$(openssl passwd -6 "$SS_PASS")
echo "$SS_USER:$PASS_HASH" | sudo tee "$WORK/root/boot/firmware/userconf.txt" >/dev/null
# SSH enablement marker (classic + modern mechanism).
sudo touch "$WORK/root/boot/firmware/ssh"
# Use sshd on the standard port 22 so PuTTY works with its defaults.

echo "==> headless setup: WiFi pairing"
if [ -n "$SS_WIFI_SSID" ]; then
  sudo tee "$WORK/root/boot/firmware/wpa_supplicant.conf" >/dev/null <<EOF
country=US
update_config=1
ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=netdev

network={
  ssid="$(printf '%s' "$SS_WIFI_SSID" | sed 's/"/\\"/g')"
  psk="$(printf '%s' "$SS_WIFI_PASS" | sed 's/"/\\"/g')"
}
EOF
  sudo mkdir -p "$WORK/root/etc/wpa_supplicant"
  sudo cp "$WORK/root/boot/firmware/wpa_supplicant.conf" \
          "$WORK/root/etc/wpa_supplicant/wpa_supplicant.conf"
  echo "    WiFi: will pair with \"$SS_WIFI_SSID\" on first boot"
else
  echo "    SS_WIFI_SSID empty — Ethernet assumed (plug a cable into the Pi)"
fi

echo "==> first-boot oneshot: resize card, wake services, print addresses"
sudo tee "$WORK/root/etc/systemd/system/ss-firstboot.service" >/dev/null <<'EOF'
[Unit]
Description=Simple-Server first-boot housekeeping
After=network-online.target
Wants=network-online.target
ConditionPathExists=/boot/firmware/ssh

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/ss-firstboot.sh

[Install]
WantedBy=multi-user.target
EOF
sudo tee "$WORK/root/usr/local/sbin/ss-firstboot.sh" >/dev/null <<'EOF'
#!/usr/bin/env bash
# First-boot housekeeping: copy the WiFi config if it was only on the boot
# partition, expand the rootfs, and log the network addresses for PuTTY.
set -u
if [ -f /boot/firmware/wpa_supplicant.conf ]; then
  cp /boot/firmware/wpa_supplicant.conf /etc/wpa_supplicant/wpa_supplicant.conf
  systemctl restart wpa_supplicant 2>/dev/null || true
fi
if command -v raspi-config >/dev/null 2>&1; then
  raspi-config --expand-rootfs 2>/dev/null || true
fi
{
  echo "=== Simple-Server first boot $(date) ==="
  hostname -I
  echo "PuTTY: ssh ${SS_USER:-pi}@$(hostname -I | awk '{print $1}')"
  echo "UI:    http://$(hostname -I | awk '{print $1}'):${SS_WEBUI_PORT:-8080}"
  echo "API:   http://$(hostname -I | awk '{print $1}'):${SS_ORCH_PORT:-9090}"
} >> /var/log/ss-firstboot.log
EOF
sudo chmod +x "$WORK/root/usr/local/sbin/ss-firstboot.sh"
sudo ln -sf ../ss-firstboot.service \
  "$WORK/root/etc/systemd/system/multi-user.target.wants/ss-firstboot.service"

sudo umount "$WORK/root/boot/firmware" "$WORK/root"
sudo losetup -d "$LOOP"; LOOP=

echo "==> done: $OUT"
echo "    Flash:  dd if=$OUT of=/dev/sdX bs=4M conv=fsync status=progress"
echo "    PuTTY:  connect to <pi-ip>:22 as '$SS_USER' / '$SS_PASS' (change it!)"
echo "    UI:     http://<pi-ip>:$SS_WEBUI_PORT   API: http://<pi-ip>:$SS_ORCH_PORT"
