package network

import (
	"fmt"
	"os/exec"
	"strings"
)

type NetworkManager struct {}

func NewManager() *NetworkManager {
	return &NetworkManager{}
}

type Bridge struct {
	Name string `json:"name"`
	Up   bool   `json:"up"`
}

func (m *NetworkManager) ListBridges() ([]Bridge, error) {
	// Using `ip link show type bridge` to parse local bridge networks
	cmd := exec.Command("ip", "link", "show", "type", "bridge")
	out, err := cmd.Output()
	if err != nil {
		// If command fails, perhaps no bridges exist or not supported
		return nil, nil 
	}

	var bridges []Bridge
	lines := strings.Split(string(out), "\n")
	for _, line := range lines {
		if strings.Contains(line, "mtu") {
			parts := strings.Fields(line)
			if len(parts) >= 2 {
				name := strings.TrimSuffix(parts[1], ":")
				up := strings.Contains(line, "state UP") || strings.Contains(line, "state UNKNOWN")
				bridges = append(bridges, Bridge{Name: name, Up: up})
			}
		}
	}
	return bridges, nil
}

func (m *NetworkManager) CreateBridge(name string) error {
	// ip link add name br0 type bridge
	cmd := exec.Command("ip", "link", "add", "name", name, "type", "bridge")
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed creating bridge %s: %w", name, err)
	}

	// ip link set dev br0 up
	upCmd := exec.Command("ip", "link", "set", "dev", name, "up")
	return upCmd.Run()
}

func (m *NetworkManager) DeleteBridge(name string) error {
	cmd := exec.Command("ip", "link", "delete", name, "type", "bridge")
	return cmd.Run()
}
