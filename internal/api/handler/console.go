package handler

import (
	"bufio"
	"fmt"
	"log"
	"net"
	"net/http"
	"os/exec"
	"strings"

	"github.com/gorilla/websocket"
)

var upgrader = websocket.Upgrader{
	CheckOrigin: func(r *http.Request) bool {
		return true // Allow all origins for the UI dashboard
	},
}

func (api *API) HandleLXCConsole(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/lxc/")
	parts := strings.Split(path, "/")
	if len(parts) < 2 || parts[1] != "console" {
		writeError(w, http.StatusBadRequest, "invalid path")
		return
	}
	id := parts[0]

	// Look up the container name from the database
	container, err := api.db.GetLXC(id)
	if err != nil {
		writeError(w, http.StatusNotFound, "container not found")
		return
	}

	if container.Status != "running" {
		writeError(w, http.StatusConflict, "container must be running to open console")
		return
	}

	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("Failed to upgrade websocket: %v", err)
		return
	}
	defer ws.Close()

	// Launch lxc-attach to get a bash shell inside the container
	cmd := exec.Command("lxc-attach", "-n", container.Name)

	// Create pipes for stdin/stdout
	stdin, err := cmd.StdinPipe()
	if err != nil {
		ws.WriteMessage(websocket.TextMessage, []byte("Error attaching to container stdin\n"))
		return
	}
	defer stdin.Close()

	stdout, err := cmd.StdoutPipe()
	if err != nil {
		ws.WriteMessage(websocket.TextMessage, []byte("Error attaching to container stdout\n"))
		return
	}

	cmd.Stderr = cmd.Stdout // Merge stderr and stdout

	if err := cmd.Start(); err != nil {
		ws.WriteMessage(websocket.TextMessage, []byte("Error starting lxc-attach: "+err.Error()+"\n"))
		return
	}

	// Read from WebSocket and write to lxc-attach Stdin
	go func() {
		for {
			_, message, err := ws.ReadMessage()
			if err != nil {
				break
			}
			if _, err := stdin.Write(message); err != nil {
				break
			}
		}
		// Close stdin to send EOF to lxc-attach
		stdin.Close()
	}()

	// Read from lxc-attach Stdout and write to WebSocket
	scanner := bufio.NewReader(stdout)
	buf := make([]byte, 1024)
	for {
		n, err := scanner.Read(buf)
		if n > 0 {
			if err := ws.WriteMessage(websocket.BinaryMessage, buf[:n]); err != nil {
				break
			}
		}
		if err != nil {
			break
		}
	}

	cmd.Wait()
	ws.WriteMessage(websocket.TextMessage, []byte("\r\n[Console session ended]\r\n"))
}

func (api *API) HandleVMVNC(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/vms/")
	parts := strings.Split(path, "/")
	if len(parts) < 2 || parts[1] != "vnc" {
		writeError(w, http.StatusBadRequest, "invalid path")
		return
	}
	id := parts[0]

	vncPort, err := api.kvm.GetVNCPort(id)
	if err != nil {
		writeError(w, http.StatusNotFound, "VM not running or VNC disabled")
		return
	}

	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("Failed to upgrade VNC websocket: %v", err)
		return
	}
	defer ws.Close()

	vncConn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", vncPort))
	if err != nil {
		log.Printf("Failed to connect to local QEMU VNC: %v", err)
		return
	}
	defer vncConn.Close()

	errc := make(chan error, 2)

	// WebSocket -> TCP
	go func() {
		for {
			_, msg, err := ws.ReadMessage()
			if err != nil {
				errc <- err
				return
			}
			if _, err := vncConn.Write(msg); err != nil {
				errc <- err
				return
			}
		}
	}()

	// TCP -> WebSocket
	go func() {
		buf := make([]byte, 32*1024)
		for {
			n, err := vncConn.Read(buf)
			if n > 0 {
				if err := ws.WriteMessage(websocket.BinaryMessage, buf[:n]); err != nil {
					errc <- err
					return
				}
			}
			if err != nil {
				errc <- err
				return
			}
		}
	}()

	<-errc
}
