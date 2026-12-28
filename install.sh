#!/bin/bash

# ============================================================
#   Simple-Server - Unified Installer
#   Supports: Debian/Ubuntu/Raspbian and RHEL/Fedora/Arch
#   Run as root from the project source directory.
#   Usage: sudo bash install.sh
# ============================================================

set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()    { echo -e "${CYAN}[INFO]${NC}  $1"; }
success() { echo -e "${GREEN}[OK]${NC}    $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $1"; }
die()     { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# ---- Detect OS Family ----
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_FAMILY="${ID_LIKE:-$ID}"
    else
        die "Cannot detect OS. Only Linux is supported."
    fi
    info "Detected OS: $PRETTY_NAME (family: $OS_FAMILY)"
}

# ---- Detect Architecture ----
detect_arch() {
    ARCH=$(uname -m)
    case "$ARCH" in
        x86_64)  GOARCH="amd64" ;;
        aarch64) GOARCH="arm64" ;;
        riscv64) GOARCH="riscv64" ;;
        armv7l)  GOARCH="arm" ;;
        *)        die "Unsupported architecture: $ARCH" ;;
    esac
    info "Architecture: $ARCH (GOARCH=$GOARCH)"
}

# ---- Detect previous install (upgrade path) ----
SS_VERSION="1.1.0"
PREV_VERSION=""
detect_previous() {
    if [ -f /opt/simple-server/VERSION ]; then
        PREV_VERSION=$(cat /opt/simple-server/VERSION)
        info "Existing install found: v$PREV_VERSION"
    fi
    if [ -n "$PREV_VERSION" ] && [ "$PREV_VERSION" = "$SS_VERSION" ]; then
        warn "Simple-Server v$SS_VERSION is already installed."
        read -r -p "Reinstall/repair anyway? [y/N] " ans
        [ "$ans" = "y" ] || die "Upgrade aborted (nothing changed)."
    else
        info "Will install Simple-Server v$SS_VERSION (was: ${PREV_VERSION:-none})"
    fi
    # Preserve user data across upgrades; only binaries and web assets are replaced.
    mkdir -p /opt/simple-server
    [ -f /opt/simple-server/.env ] && cp /opt/simple-server/.env /opt/simple-server/.env.bak && \
        info "Backed up existing .env to .env.bak"
}

# ---- Install System Packages ----
install_deps() {
    info "Installing system dependencies..."

    if echo "$OS_FAMILY" | grep -qiE "debian|ubuntu|raspbian"; then
        apt-get update -qq
        apt-get install -y \
            qemu-kvm libvirt-clients libvirt-daemon-system \
            bridge-utils lxc dnsmasq \
            build-essential curl git
    elif echo "$OS_FAMILY" | grep -qiE "rhel|fedora|centos"; then
        dnf install -y \
            qemu-kvm libvirt libvirt-daemon-config-network bridge-utils lxc \
            dnsmasq gcc curl git
    elif echo "$OS_FAMILY" | grep -qi "arch"; then
        pacman -Sy --noconfirm \
            qemu libvirt bridge-utils lxc dnsmasq gcc curl git
    else
        warn "Unknown OS family. Make sure you have: qemu-kvm, libvirt, lxc, bridge-utils, dnsmasq, curl, git"
    fi
    success "System dependencies installed."
}

# ---- Install Go ----
install_go() {
    if command -v go &>/dev/null; then
        GO_VER=$(go version | awk '{print $3}')
        success "Go already installed: $GO_VER"
        return
    fi
    info "Installing Go 1.24..."
    GO_URL="https://go.dev/dl/go1.24.0.linux-${GOARCH}.tar.gz"
    curl -fsSL "$GO_URL" -o /tmp/go.tar.gz
    rm -rf /usr/local/go
    tar -C /usr/local -xzf /tmp/go.tar.gz
    rm /tmp/go.tar.gz
    export PATH=$PATH:/usr/local/go/bin
    echo 'export PATH=$PATH:/usr/local/go/bin' >> /etc/profile.d/golang.sh
    success "Go installed: $(go version)"
}

# ---- Install Rust ----
install_rust() {
    if command -v cargo &>/dev/null; then
        success "Rust already installed: $(cargo --version)"
        return
    fi
    info "Installing Rust toolchain..."
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
    export PATH="$HOME/.cargo/bin:$PATH"
    echo 'export PATH="$HOME/.cargo/bin:$PATH"' >> /etc/profile.d/rust.sh
    success "Rust installed: $(cargo --version)"
}

# ---- Build Go Server ----
build_go() {
    info "Building Go orchestrator (simple-server)..."
    CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" \
        /usr/local/go/bin/go build -trimpath -ldflags="-s -w" \
        -o /opt/simple-server/bin/server ./cmd/server
    success "Go server binary built."
}

# ---- Build Rust Daemon ----
build_rust() {
    info "Building Rust sys-daemon..."
    cd cmd/sys-daemon
    cargo build --release 2>&1 | tail -3
    cp target/release/sys-daemon /opt/simple-server/bin/sys-daemon
    cd ../..
    success "Rust sys-daemon binary built."
}

# ---- Setup Directories ----
setup_dirs() {
    info "Setting up /opt/simple-server..."
    mkdir -p /opt/simple-server/{bin,images,web,data}
    success "Directories created."
}

# ---- Deploy Web Assets ----
deploy_web() {
    info "Deploying web UI assets..."
    cp -r web/. /opt/simple-server/web/
    success "Web assets deployed."
}

# ---- Write Environment Config ----
write_config() {
    info "Writing default environment config..."
    if [ ! -f /opt/simple-server/.env ]; then
        cat > /opt/simple-server/.env <<EOF
PORT=9090
DB_PATH=/opt/simple-server/data/simple-server.db
JWT_SECRET=$(LC_ALL=C tr -dc 'A-Za-z0-9!@#$%^&*' </dev/urandom | head -c 48)
GRPC_PORT=50051
EOF
        success "Config written to /opt/simple-server/.env (JWT_SECRET auto-generated)."
    else
        warn "/opt/simple-server/.env already exists — skipping to preserve existing secrets."
    fi
}

# ---- Install Systemd Services ----
install_services() {
    info "Installing systemd services..."

    # Inject EnvironmentFile into service before copying
    sed "s|ExecStart=|EnvironmentFile=/opt/simple-server/.env\nExecStart=|" \
        deploy/simple-server.service > /etc/systemd/system/simple-server.service

    cp deploy/sys-daemon.service /etc/systemd/system/sys-daemon.service

    systemctl daemon-reload
    systemctl enable simple-server sys-daemon
    echo "$SS_VERSION" > /opt/simple-server/VERSION
    success "Systemd services installed and enabled (Simple-Server v$SS_VERSION)."
}

# ---- Start Services ----
start_services() {
    info "Starting services..."
    systemctl restart sys-daemon
    sleep 1
    systemctl restart simple-server
    success "Services started."
}

# ---- Print Summary ----
print_summary() {
    LOCAL_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "localhost")
    echo ""
    echo -e "${GREEN}============================================================${NC}"
    echo -e "${GREEN}   Simple-Server Installation Complete!${NC}"
    echo -e "${GREEN}============================================================${NC}"
    echo -e "  Dashboard:   ${CYAN}http://${LOCAL_IP}:9090${NC}"
    echo -e "  Version:     ${CYAN}v$SS_VERSION${NC}"
    echo -e "  Credentials: ${YELLOW}admin / admin${NC}  (change on first login)"
    echo -e "  Logs:        ${CYAN}journalctl -fu simple-server${NC}"
    echo -e "  Sys-Daemon:  ${CYAN}journalctl -fu sys-daemon${NC}"
    echo -e "${GREEN}============================================================${NC}"
}

# ---- Main ----
[ "$(id -u)" -ne 0 ] && die "This script must be run as root (sudo)."
[ ! -f go.mod ] && die "Run this script from the Simple-Server source directory."

detect_os
detect_arch
detect_previous
install_deps
install_go
install_rust
setup_dirs
build_go
build_rust
deploy_web
write_config
install_services
start_services
print_summary
