#!/bin/bash

# ==============================================================
#   Simple-Server - macOS Installer
#   Supports: macOS 12 Monterey+ (Intel & Apple Silicon)
#   Usage: sudo bash install-mac.sh
# ==============================================================

set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()    { echo -e "${CYAN}[INFO]${NC}  $1"; }
success() { echo -e "${GREEN}[OK]${NC}    $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $1"; }
die()     { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

INSTALL_DIR="/opt/simple-server"
PORT="${PORT:-9090}"
GRPC_PORT="${GRPC_PORT:-50051}"
SYS_DAEMON_PORT="${SYS_DAEMON_PORT:-9091}"
LAUNCH_AGENTS_DIR="/Library/LaunchDaemons"

echo ""
echo -e "${GREEN}============================================================${NC}"
echo -e "${GREEN}   Simple-Server - macOS Installer${NC}"
echo -e "${GREEN}============================================================${NC}"
echo ""

[ ! -f go.mod ] && die "Run this script from the Simple-Server source directory."

# ── Detect Architecture ────────────────────────────────────────
detect_arch() {
    ARCH=$(uname -m)
    case "$ARCH" in
        x86_64)  GOARCH="amd64"; BREW_ARCH="" ;;
        arm64)   GOARCH="arm64"; BREW_ARCH="" ;;
        *)        die "Unsupported architecture: $ARCH" ;;
    esac
    info "Architecture: $ARCH (GOARCH=$GOARCH)"
    # Check macOS version
    MACOS_VER=$(sw_vers -productVersion)
    info "macOS Version: $MACOS_VER"
}

# ── Install Homebrew ───────────────────────────────────────────
install_homebrew() {
    if command -v brew &>/dev/null; then
        success "Homebrew already installed: $(brew --version | head -1)"
        return
    fi
    info "Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    # Add to PATH for Apple Silicon
    if [ "$ARCH" = "arm64" ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
        echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> /etc/zshenv
    fi
    success "Homebrew installed."
}

# ── Install System Dependencies ────────────────────────────────
install_deps() {
    info "Installing dependencies via Homebrew..."
    brew update --quiet
    # QEMU for macOS virtualisation (no KVM, but still functional)
    brew install --quiet qemu
    # dnsmasq for network management
    brew install --quiet dnsmasq
    success "Dependencies installed."
}

# ── Install Go ─────────────────────────────────────────────────
install_go() {
    if command -v go &>/dev/null; then
        success "Go already installed: $(go version)"
        return
    fi
    info "Installing Go via Homebrew..."
    brew install --quiet go
    success "Go installed: $(go version)"
}

# ── Install Rust ───────────────────────────────────────────────
install_rust() {
    if command -v cargo &>/dev/null; then
        success "Rust already installed: $(cargo --version)"
        return
    fi
    info "Installing Rust toolchain..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
    export PATH="$HOME/.cargo/bin:$PATH"
    # shellcheck disable=SC2016
    echo 'export PATH="$HOME/.cargo/bin:$PATH"' >> /etc/zshenv
    source "$HOME/.cargo/env"
    success "Rust installed: $(cargo --version)"
}

# ── Setup Directories ──────────────────────────────────────────
setup_dirs() {
    info "Setting up $INSTALL_DIR..."
    mkdir -p "$INSTALL_DIR"/{bin,web,data,images,logs}
    success "Directories created."
}

# ── Build Go Server ────────────────────────────────────────────
build_go() {
    info "Building Go orchestrator..."
    CGO_ENABLED=0 GOOS=darwin GOARCH="$GOARCH" \
        go build -trimpath -ldflags="-s -w" \
        -o "$INSTALL_DIR/bin/server" ./cmd/server
    success "Go server built."
}

# ── Build Rust Daemon ──────────────────────────────────────────
build_rust() {
    info "Building Rust sys-daemon..."
    cd cmd/sys-daemon
    cargo build --release 2>&1 | tail -3
    cp target/release/sys-daemon "$INSTALL_DIR/bin/sys-daemon"
    cd ../..
    success "Rust sys-daemon built."
}

# ── Deploy Web Assets ──────────────────────────────────────────
deploy_web() {
    info "Deploying web UI..."
    cp -r web/. "$INSTALL_DIR/web/"
    success "Web assets deployed."
}

# ── Write Config ───────────────────────────────────────────────
write_config() {
    local env_file="$INSTALL_DIR/.env"
    if [ -f "$env_file" ]; then
        warn ".env already exists — skipping."
        return
    fi
    info "Writing config..."
    JWT_SECRET=$(LC_ALL=C tr -dc 'A-Za-z0-9!@#$%^&*' </dev/urandom | head -c 48)
    cat > "$env_file" <<EOF
PORT=$PORT
DB_PATH=$INSTALL_DIR/data/simple-server.db
JWT_SECRET=$JWT_SECRET
GRPC_PORT=$GRPC_PORT
SYS_DAEMON_TCP=127.0.0.1:$SYS_DAEMON_PORT
EOF
    success "Config written to $env_file"
}

# ── Install launchd Plists ─────────────────────────────────────
install_launchd() {
    info "Installing launchd daemons..."

    # Load env vars
    source "$INSTALL_DIR/.env" 2>/dev/null || true

    # --- sys-daemon plist ---
    cat > "$LAUNCH_AGENTS_DIR/com.simpleserver.sysdaemon.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.simpleserver.sysdaemon</string>
    <key>ProgramArguments</key>
    <array>
        <string>$INSTALL_DIR/bin/sys-daemon</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>WorkingDirectory</key>
    <string>$INSTALL_DIR</string>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/logs/sys-daemon.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/logs/sys-daemon-err.log</string>
</dict>
</plist>
PLIST

    # --- orchestrator plist ---
    cat > "$LAUNCH_AGENTS_DIR/com.simpleserver.orchestrator.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.simpleserver.orchestrator</string>
    <key>ProgramArguments</key>
    <array>
        <string>$INSTALL_DIR/bin/server</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PORT</key>
        <string>$PORT</string>
        <key>DB_PATH</key>
        <string>$INSTALL_DIR/data/simple-server.db</string>
        <key>JWT_SECRET</key>
        <string>$JWT_SECRET</string>
        <key>GRPC_PORT</key>
        <string>$GRPC_PORT</string>
        <key>SYS_DAEMON_TCP</key>
        <string>127.0.0.1:$SYS_DAEMON_PORT</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>WorkingDirectory</key>
    <string>$INSTALL_DIR</string>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/logs/server.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/logs/server-err.log</string>
</dict>
</plist>
PLIST

    # Load daemons
    launchctl load "$LAUNCH_AGENTS_DIR/com.simpleserver.sysdaemon.plist" 2>/dev/null || true
    sleep 1
    launchctl load "$LAUNCH_AGENTS_DIR/com.simpleserver.orchestrator.plist" 2>/dev/null || true

    success "launchd daemons installed and started."
}

# ── Print Summary ──────────────────────────────────────────────
print_summary() {
    LOCAL_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "localhost")
    echo ""
    echo -e "${GREEN}============================================================${NC}"
    echo -e "${GREEN}   Simple-Server Installation Complete!${NC}"
    echo -e "${GREEN}============================================================${NC}"
    echo -e "  Dashboard:   ${CYAN}http://${LOCAL_IP}:${PORT}${NC}"
    echo -e "  Credentials: ${YELLOW}admin / admin${NC}  (change on first login)"
    echo -e "  Logs:        ${CYAN}tail -f $INSTALL_DIR/logs/server.log${NC}"
    echo ""
    echo -e "  Manage with:"
    echo -e "    Stop:    ${CYAN}sudo launchctl unload $LAUNCH_AGENTS_DIR/com.simpleserver.orchestrator.plist${NC}"
    echo -e "    Start:   ${CYAN}sudo launchctl load $LAUNCH_AGENTS_DIR/com.simpleserver.orchestrator.plist${NC}"
    echo -e "    Uninstall: ${CYAN}sudo bash uninstall-mac.sh${NC}"
    echo -e "${GREEN}============================================================${NC}"
    echo ""
    echo -e "${YELLOW}Note:${NC} macOS uses QEMU (not KVM). VM performance is lower than Linux."
    echo -e "       LXC containers are Linux-only. Container features are disabled."
}

# ── Main ───────────────────────────────────────────────────────
[ "$(id -u)" -ne 0 ] && die "Run as root: sudo bash install-mac.sh"

detect_arch
install_homebrew
install_deps
install_go
install_rust
setup_dirs
build_go
build_rust
deploy_web
write_config
install_launchd
print_summary
