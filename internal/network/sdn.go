package network

import (
	"fmt"
	"os/exec"
)

/**
 * SDN Manager (Software-Defined Networking)
 * 
 * Orchestrates VXLAN overlay networks to provide cross-node
 * Layer 2 connectivity for Virtual Machines.
 */

type VXLANInterface struct {
	Name string `json:"name"`
	VNI  int    `json:"vni"` // Virtual Network ID
	Port int    `json:"port"` // Default 4789
}

func (m *NetworkManager) CreateVXLAN(name string, vni int, physicalDev string) error {
	// 1. Create VXLAN interface
	// ip link add vx_100 type vxlan id 100 dev eth0 dstport 4789
	cmd := exec.Command("ip", "link", "add", name, "type", "vxlan", "id", fmt.Sprintf("%d", vni), "dev", physicalDev, "dstport", "4789")
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed creating vxlan interface %s: %w", name, err)
	}

	// 2. Set interface UP
	upCmd := exec.Command("ip", "link", "set", "dev", name, "up")
	return upCmd.Run()
}

func (m *NetworkManager) JoinVXLANToBridge(vxName, bridgeName string) error {
	// brctl addif br0 vx_100 or ip link set vx_100 master br0
	cmd := exec.Command("ip", "link", "set", vxName, "master", bridgeName)
	return cmd.Run()
}

func (m *NetworkManager) AddVXLANPeer(vxName, remoteIP string) error {
	// bridge fdb append to 00:00:00:00:00:00 dev vx_100 dst <remote-ip>
	// This enables flood/multicast simulation over unicast for the overlay
	cmd := exec.Command("bridge", "fdb", "append", "to", "00:00:00:00:00:00", "dev", vxName, "dst", remoteIP)
	return cmd.Run()
}
