#!/bin/sh

# ==============================================================
#   Simple-Server - FreeBSD/OpenBSD/NetBSD Installer
#   Run as root from the project source directory.
#   Usage: sudo sh install-bsd.sh
# ==============================================================

set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()    { printf "${CYAN}[INFO]${NC}  %s\n" "$1"; }
success() { printf "${GREEN}[OK]${NC}    %s\n" "$1"; }
warn()    { printf "${YELLOW}[WARN]${NC}  %s\n" "$1"; }
die()     { printf "${RED}[ERROR]${NC} %s\n" "$1"; exit 1; }

INSTALL_DIR="/usr/local/simple-server"
PORT="${PORT:-9090}"
GRPC_PORT="${GRPC_PORT:-50051}"
SYS_DAEMON_PORT="${SYS_DAEMON_PORT:-9091}"

printf "\n"
printf "${GREEN}============================================================${NC}\n"
printf "${GREEN}   Simple-Server - BSD Installer${NC}\n"
printf "${GREEN}============================================================${NC}\n"
printf "\n"

[ ! -f go.mod ] && die "Run this script from the Simple-Server source directory."

# ── Detect BSD Flavour ─────────────────────────────────────────
detect_bsd() {
    BSD_TYPE=$(uname -s)
    ARCH=$(uname -m)

    case "$BSD_TYPE" in
        FreeBSD) PKG_MGR="pkg" ;;
        OpenBSD) PKG_MGR="pkg_add" ;;
        NetBSD)  PKG_MGR="pkgin" ;;
        *)       die "Unsupported BSD variant: $BSD_TYPE" ;;
    esac

    case "$ARCH" in
        amd64|x86_64) GOARCH="amd64" ;;
        arm64|aarch64) GOARCH="arm64" ;;
        *)             die "Unsupported architecture: $ARCH" ;;
    esac

    info "Detected: $BSD_TYPE $ARCH (GOARCH=$GOARCH)"
}

# ── Install System Dependencies ────────────────────────────────
install_deps() {
    info "Installing system dependencies..."

    case "$BSD_TYPE" in
        FreeBSD)
            pkg install -y qemu dnsmasq curl git bash
            ;;
        OpenBSD)
            pkg_add qemu curl git bash
            ;;
        NetBSD)
            pkgin -y install qemu dnsmasq curl git bash
            ;;
    esac
    success "Dependencies installed."
}

# ── Install Go ─────────────────────────────────────────────────
install_go() {
    if command -v go >/dev/null 2>&1; then
        success "Go already installed: $(go version)"
        return
    fi
    info "Installing Go..."
    case "$BSD_TYPE" in
        FreeBSD) pkg install -y go ;;
        OpenBSD) pkg_add go ;;
        NetBSD)  pkgin -y install go ;;
    esac
    success "Go installed: $(go version)"
}

# ── Install Rust ───────────────────────────────────────────────
install_rust() {
    if command -v cargo >/dev/null 2>&1; then
        success "Rust already installed: $(cargo --version)"
        return
    fi
    info "Installing Rust toolchain..."

    case "$BSD_TYPE" in
        FreeBSD) pkg install -y rust ;;
        OpenBSD) pkg_add rust ;;
        NetBSD)  pkgin -y install rust || {
            # Fallback to rustup for NetBSD
            info "Trying rustup as fallback..."
            curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
            export PATH="$HOME/.cargo/bin:$PATH"
        } ;;
    esac

    success "Rust installed: $(cargo --version)"
}

# ── Setup Directories ──────────────────────────────────────────
setup_dirs() {
    info "Setting up $INSTALL_DIR..."
    mkdir -p "$INSTALL_DIR/bin" "$INSTALL_DIR/web" \
             "$INSTALL_DIR/data" "$INSTALL_DIR/images" \
             "$INSTALL_DIR/logs"
    success "Directories created."
}

# ── Build Go Server ────────────────────────────────────────────
build_go() {
    info "Building Go orchestrator..."
    # Detect correct GOOS
    case "$BSD_TYPE" in
        FreeBSD) GOOS="freebsd" ;;
        OpenBSD) GOOS="openbsd" ;;
        NetBSD)  GOOS="netbsd" ;;
    esac

    CGO_ENABLED=0 GOOS="$GOOS" GOARCH="$GOARCH" \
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
    chmod +x "$INSTALL_DIR/bin/sys-daemon"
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
    ENV_FILE="$INSTALL_DIR/.env"
    if [ -f "$ENV_FILE" ]; then
        warn ".env already exists — skipping."
        return
    fi
    info "Writing config..."
    JWT_SECRET=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 48 2>/dev/null || \
                 dd if=/dev/urandom bs=1 count=36 2>/dev/null | base64 | tr -d '/+=')
    cat > "$ENV_FILE" <<EOF
PORT=$PORT
DB_PATH=$INSTALL_DIR/data/simple-server.db
JWT_SECRET=$JWT_SECRET
GRPC_PORT=$GRPC_PORT
SYS_DAEMON_TCP=127.0.0.1:$SYS_DAEMON_PORT
EOF
    chmod 600 "$ENV_FILE"
    success "Config written to $ENV_FILE"
}

# ── Install rc.d Services (FreeBSD) ───────────────────────────
install_freebsd_rc() {
    info "Installing FreeBSD rc.d services..."

    cat > /usr/local/etc/rc.d/sys_daemon <<RCSCRIPT
#!/bin/sh
# PROVIDE: sys_daemon
# REQUIRE: NETWORKING
# KEYWORD: shutdown
. /etc/rc.subr
name="sys_daemon"
rcvar="sys_daemon_enable"
command="$INSTALL_DIR/bin/sys-daemon"
pidfile="/var/run/\${name}.pid"
command_args=""
load_rc_config \$name
run_rc_command "\$1"
RCSCRIPT

    cat > /usr/local/etc/rc.d/simple_server <<RCSCRIPT
#!/bin/sh
# PROVIDE: simple_server
# REQUIRE: NETWORKING sys_daemon
# KEYWORD: shutdown
. /etc/rc.subr
name="simple_server"
rcvar="simple_server_enable"
command="$INSTALL_DIR/bin/server"
pidfile="/var/run/\${name}.pid"
load_rc_config \$name
# Source environment variables
if [ -f $INSTALL_DIR/.env ]; then
    . $INSTALL_DIR/.env
    export PORT DB_PATH JWT_SECRET GRPC_PORT SYS_DAEMON_TCP
fi
run_rc_command "\$1"
RCSCRIPT

    chmod +x /usr/local/etc/rc.d/sys_daemon /usr/local/etc/rc.d/simple_server

    # Enable in rc.conf
    sysrc sys_daemon_enable="YES"
    sysrc simple_server_enable="YES"

    service sys_daemon start
    sleep 1
    service simple_server start

    success "FreeBSD rc.d services installed and started."
}

# ── Install rc.d Services (OpenBSD) ───────────────────────────
install_openbsd_rc() {
    info "Installing OpenBSD rc.d services..."

    cat > /etc/rc.d/sysdaemon <<RCSCRIPT
#!/bin/ksh
daemon="$INSTALL_DIR/bin/sys-daemon"
daemon_logger=daemon.info
. /etc/rc.d/rc.subr
rc_cmd \$1
RCSCRIPT

    cat > /etc/rc.d/simpleserver <<RCSCRIPT
#!/bin/ksh
daemon="$INSTALL_DIR/bin/server"
daemon_logger=daemon.info
# Load env
. $INSTALL_DIR/.env 2>/dev/null || true
. /etc/rc.d/rc.subr
rc_cmd \$1
RCSCRIPT

    chmod +x /etc/rc.d/sysdaemon /etc/rc.d/simpleserver
    rcctl enable sysdaemon simpleserver
    rcctl start sysdaemon
    sleep 1
    rcctl start simpleserver

    success "OpenBSD rc.d services installed and started."
}

# ── Install rc.d Services (NetBSD) ────────────────────────────
install_netbsd_rc() {
    info "Installing NetBSD rc.d services..."

    cat > /etc/rc.d/sysdaemon <<RCSCRIPT
#!/bin/sh
# PROVIDE: sysdaemon
. /etc/rc.subr
name="sysdaemon"
command="$INSTALL_DIR/bin/sys-daemon"
load_rc_config \$name
run_rc_command "\$1"
RCSCRIPT

    cat > /etc/rc.d/simpleserver <<RCSCRIPT
#!/bin/sh
# PROVIDE: simpleserver
# REQUIRE: sysdaemon
. /etc/rc.subr
name="simpleserver"
command="$INSTALL_DIR/bin/server"
load_rc_config \$name
if [ -f $INSTALL_DIR/.env ]; then
    . $INSTALL_DIR/.env
    export PORT DB_PATH JWT_SECRET GRPC_PORT SYS_DAEMON_TCP
fi
run_rc_command "\$1"
RCSCRIPT

    chmod +x /etc/rc.d/sysdaemon /etc/rc.d/simpleserver
    echo 'sysdaemon=YES'    >> /etc/rc.conf.local
    echo 'simpleserver=YES' >> /etc/rc.conf.local
    service sysdaemon start
    sleep 1
    service simpleserver start

    success "NetBSD rc.d services installed and started."
}

# ── Main dispatcher ────────────────────────────────────────────
install_services() {
    case "$BSD_TYPE" in
        FreeBSD) install_freebsd_rc ;;
        OpenBSD) install_openbsd_rc ;;
        NetBSD)  install_netbsd_rc ;;
    esac
}

# ── Print Summary ──────────────────────────────────────────────
print_summary() {
    LOCAL_IP=$(ifconfig | grep 'inet ' | grep -v '127.0.0.1' | head -1 | awk '{print $2}')
    LOCAL_IP="${LOCAL_IP:-localhost}"
    printf "\n"
    printf "${GREEN}============================================================${NC}\n"
    printf "${GREEN}   Simple-Server Installation Complete!${NC}\n"
    printf "${GREEN}============================================================${NC}\n"
    printf "  Dashboard:   ${CYAN}http://%s:%s${NC}\n" "$LOCAL_IP" "$PORT"
    printf "  Credentials: ${YELLOW}admin / admin${NC}  (change on first login)\n"
    printf "  Logs:        ${CYAN}tail -f %s/logs/server.log${NC}\n" "$INSTALL_DIR"
    printf "\n"
    case "$BSD_TYPE" in
        FreeBSD)
            printf "  Manage:  service simple_server {start|stop|restart}\n"
            printf "  Sys:     service sys_daemon {start|stop}\n"
            ;;
        OpenBSD)
            printf "  Manage:  rcctl {start|stop|restart} simpleserver\n"
            printf "  Sys:     rcctl {start|stop} sysdaemon\n"
            ;;
        NetBSD)
            printf "  Manage:  service simpleserver {start|stop|restart}\n"
            ;;
    esac
    printf "${GREEN}============================================================${NC}\n"
    printf "\n"
    printf "${YELLOW}Note:${NC} BSD uses QEMU (not KVM). VM performance is lower than Linux.\n"
    printf "       LXC containers are Linux-only; container features are disabled.\n"
}

# ── Entry Point ────────────────────────────────────────────────
[ "$(id -u)" -ne 0 ] && die "Run as root: sudo sh install-bsd.sh"

detect_bsd
install_deps
install_go
install_rust
setup_dirs
build_go
build_rust
deploy_web
write_config
install_services
print_summary
