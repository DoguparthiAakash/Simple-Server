package cluster

import (
	"encoding/json"
	"fmt"
	"net"
	"sync"
	"time"
)

/**
 * Cluster Discovery
 * 
 * Implements autonomous node discovery using UDP Multicast.
 * Nodes broadcast their health and resource stats to form 
 * a federated "Datacenter" view.
 */

const (
	MulticastAddr = "239.0.0.1:9999"
)

type NodeInfo struct {
	ID        string `json:"id"`
	IP        string `json:"ip"`
	Hostname  string `json:"hostname"`
	VMCount   int    `json:"vm_count"`
	LXCCount  int    `json:"lxc_count"`
	CPUUsage  float64 `json:"cpu_usage"`
	MemUsage  float64 `json:"mem_usage"`
	SDNNetworks []SDNInfo `json:"sdn_networks"` // New: SDN propagation
	LastSeen  time.Time `json:"-"`
}

type SDNInfo struct {
	Name string `json:"name"`
	VNI  int    `json:"vni"`
}


type ClusterManager struct {
	mu    sync.RWMutex
	nodes map[string]NodeInfo
	sdn   SDNOrchestrator // New: SDN interaction
}

type SDNOrchestrator interface {
	CreateVXLAN(name string, vni int, physicalDev string) error
	JoinVXLANToBridge(vxName, bridgeName string) error
	AddVXLANPeer(vxName, remoteIP string) error
}

func NewClusterManager(orchestrator SDNOrchestrator) *ClusterManager {
	return &ClusterManager{
		nodes: make(map[string]NodeInfo),
		sdn:   orchestrator,
	}
}

func (cm *ClusterManager) StartDiscovery() {
	addr, err := net.ResolveUDPAddr("udp", MulticastAddr)
	if err != nil {
		fmt.Printf("Discovery Error: %v\n", err)
		return
	}

	conn, err := net.ListenMulticastUDP("udp", nil, addr)
	if err != nil {
		fmt.Printf("Multicast Listen Error: %v\n", err)
		return
	}
	defer conn.Close()

	buf := make([]byte, 1024)
	for {
		n, _, err := conn.ReadFromUDP(buf)
		if err != nil {
			continue
		}

		var info NodeInfo
		if err := json.Unmarshal(buf[:n], &info); err == nil {
			info.LastSeen = time.Now()
			cm.mu.Lock()
			cm.nodes[info.ID] = info
			cm.mu.Unlock()

			// SDN Auto-Discovery logic
			if cm.sdn != nil {
				for _, net := range info.SDNNetworks {
					vxName := fmt.Sprintf("vxlan%d", net.VNI)
					// Ensure local VXLAN exists (link to default bridge for now)
					// In a real scenario, this would be more granular
					_ = cm.sdn.CreateVXLAN(vxName, net.VNI, "eth0")
					_ = cm.sdn.JoinVXLANToBridge(vxName, "br0")
					
					// Add federated peer
					_ = cm.sdn.AddVXLANPeer(vxName, info.IP)
				}
			}
		}
	}
}

func (cm *ClusterManager) StartHeartbeat(node NodeInfo, sdnProvider func() []SDNInfo) {
	addr, _ := net.ResolveUDPAddr("udp", MulticastAddr)
	conn, _ := net.DialUDP("udp", nil, addr)
	defer conn.Close()

	ticker := time.NewTicker(5 * time.Second)
	for range ticker.C {
		// Update node stats if needed, and inject current SDN networks
		if sdnProvider != nil {
			node.SDNNetworks = sdnProvider()
		}
		data, _ := json.Marshal(node)
		conn.Write(data)
	}
}


func (cm *ClusterManager) GetNodes() []NodeInfo {
	cm.mu.RLock()
	defer cm.mu.RUnlock()
	
	var list []NodeInfo
	now := time.Now()
	for _, node := range cm.nodes {
		// Only show nodes seen in the last 15 seconds
		if now.Sub(node.LastSeen) < 15*time.Second {
			list = append(list, node)
		}
	}
	return list
}
