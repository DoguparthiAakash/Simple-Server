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
- A Linux-based host (for virtualization/container features)
- Go 1.20+ (if building from source)

### Build (Cross-compile on your dev machine)
```bash
make build
```
This produces the `./server` binary. Simply copy the `server` file (and the `scripts/` or `deploy/` folders if needed) to your target machine.

### Run
```bash
./server
# or run on a custom port
PORT=9090 ./server
```

Once running, simply navigate to `http://<your-server-ip>:9090` in your web browser to access the sleek management dashboard.

## 📦 Architecture

- **Backend**: Go (Golang) standard library HTTP server. Highly concurrent and memory-efficient.
- **Automation & Scripts**: Extendable task runner located in `internal/tasks/` and executed via `scripts/`.
- **Safety**: No dynamic shell execution from user input. All tasks and scripts must be explicitly registered and whitelisted.

## 🛠️ Customization & Extensibility

- **Add New Tasks**: Register new automation or management tasks in `internal/tasks/tasks.go`.
- **System Service**: Easily enable Simple-Server on boot using the included `deploy/` systemd templates.
  
```bash
sudo cp deploy/simple-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now simple-server
```

## 🤝 Contributing
Contributions to improve the UI, add new hypervisor integrations, or enhance simplicity are always welcome!