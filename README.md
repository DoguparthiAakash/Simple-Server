# Simple-Server

**Simple-Server** is a modern, ultra-lightweight server management platform. It combines the powerful virtualization and container management capabilities of a system like Proxmox with the streamlined, user-friendly experience of modern cloud computing platforms.

Whether you're managing a home lab, a small business infrastructure, or deploying cloud resources, Simple-Server is designed with **simplicity** and an **excellent user interface** as its primary goals.

![Logo](Logo.png)

## 🌟 Key Features

- **Proxmox Meets the Cloud**: Combines robust hypervisor/container management with intuitive cloud-like elasticity and ease of use.
- **Beautiful, Intuitive UI**: No more clunky, outdated interfaces. Managing your infrastructure is visually clean, responsive, and straightforward.
- **Ultra-Lightweight**: Built as a single-binary **Go** backend with minimal overhead. It won't consume all your server resources just to run the management layer.
- **Effortless Deployment**: Just drop the binary on your server and run it. No complex database setups or dependency nightmares.
- **API First**: Everything you can do in the UI can be done via our clean,RESTful HTTP API.

## 🚀 Getting Started

### Prerequisites
- A 64-bit OS (Linux, macOS, Windows, or BSD)
- `git` to clone the repo

### Quick Install

| Platform | Command |
|---|---|
| **Linux** (Debian/Ubuntu/Fedora/Arch) | `sudo bash install.sh` |
| **macOS** (Monterey 12+) | `sudo bash install-mac.sh` |
| **Windows** (Win10/11, PowerShell) | `powershell -ExecutionPolicy Bypass -File install.ps1` |
| **FreeBSD** | `sudo sh install-bsd.sh` |
| **OpenBSD** | `sudo sh install-bsd.sh` |
| **NetBSD** | `sudo sh install-bsd.sh` |

> **Run from the source directory.** The installer auto-detects your OS, installs Go + Rust, builds both binaries, and registers them as a background service.

### Build

```bash
# Build the Go orchestrator
make build

# Build the Rust sys-daemon
make build-daemon
```

### Run (Manual)
```bash
./server
# or run on a custom port
PORT=9090 ./server
```

Once running, navigate to `http://<your-server-ip>:9090` in your web browser.

## 📦 Architecture

- **Go (Golang) Orchestrator**: The central brain. Highly concurrent, handles the REST API, Authentication, and Cluster Management.
- **Rust `sys-daemon`**: High-performance, low-level hardware daemon utilizing Assembly for deep hardware telemetry (RDTSC) and control.
- **Web UI**: Modern, responsive dark glassmorphism design optimized for all devices (Desktop, Tablet, Mobile/IoT).

## 🛠️ Customization & Extensibility

- **System Service**: Easily enable Simple-Server on boot using the included `deploy/` systemd templates.
  
```bash
sudo make install
sudo systemctl enable --now simple-server
sudo systemctl enable --now sys-daemon
```

## 🤝 Contributing
Contributions to improve the UI, add new hypervisor integrations, or enhance simplicity are always welcome!