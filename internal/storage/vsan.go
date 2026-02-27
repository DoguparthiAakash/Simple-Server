package storage

import (
	"fmt"
	"sync"
	"time"
)

/**
 * vSAN Replica Manager
 * 
 * Manages the "Holy Trinity" of distributed storage:
 * 1. Placement (Where do replicas live?)
 * 2. Replication (Syncing the data)
 * 3. Health (Is the data available?)
 */

type ReplicaInfo struct {
	NodeID     string    `json:"node_id"`
	Path       string    `json:"path"`
	LastSynced time.Time `json:"last_synced"`
	IsPrimary  bool      `json:"is_primary"`
}

type VirtualDisk struct {
	ID        string        `json:"id"`
	Name      string        `json:"name"`
	Size      int64         `json:"size"`
	Replicas  []ReplicaInfo `json:"replicas"`
	Healthy   bool          `json:"healthy"`
}

type VSANManager struct {
	mu    sync.RWMutex
	disks map[string]*VirtualDisk
}

func NewVSANManager() *VSANManager {
	return &VSANManager{
		disks: make(map[string]*VirtualDisk),
	}
}

// RegisterDisk tracks a new virtual volume in the vSAN cluster
func (v *VSANManager) RegisterDisk(disk VirtualDisk) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.disks[disk.ID] = &disk
}

// GetDiskInfo returns the replication status of a specific disk
func (v *VSANManager) GetDiskInfo(id string) (*VirtualDisk, error) {
	v.mu.RLock()
	defer v.mu.RUnlock()
	disk, ok := v.disks[id]
	if !ok {
		return nil, fmt.Errorf("disk %s not found in vSAN", id)
	}
	return disk, nil
}

// ListAllDisks returns metadata for all cluster-wide storage
func (v *VSANManager) ListAllDisks() []VirtualDisk {
	v.mu.RLock()
	defer v.mu.RUnlock()
	var list []VirtualDisk
	for _, d := range v.disks {
		list = append(list, *d)
	}
	return list
}

// Replicate Trigger (Simulation of rsync/nbd mirroring)
func (v *VSANManager) TriggerReplication(id string, targetNode string) error {
	v.mu.Lock()
	defer v.mu.Unlock()
	disk, ok := v.disks[id]
	if !ok {
		return fmt.Errorf("disk not found")
	}

	disk.Replicas = append(disk.Replicas, ReplicaInfo{
		NodeID:     targetNode,
		Path:       fmt.Sprintf("/var/lib/simple-server/vsan/%s.qcow2", id),
		LastSynced: time.Now(),
		IsPrimary:  false,
	})
	
	fmt.Printf("[vSAN] Triggering replication of disk %s to Node %s\n", id, targetNode)
	return nil
}

func (v *VSANManager) Rebalance(sourceNode, targetNode string) error {
	v.mu.Lock()
	defer v.mu.Unlock()

	// Find a disk on source to move to target
	for _, disk := range v.disks {
		foundOnSource := false
		onTarget := false
		for _, r := range disk.Replicas {
			if r.NodeID == sourceNode {
				foundOnSource = true
			}
			if r.NodeID == targetNode {
				onTarget = true
			}
		}

		if foundOnSource && !onTarget {
			// Move logic: replicate to target, then remove from source (eventually)
			disk.Replicas = append(disk.Replicas, ReplicaInfo{
				NodeID:     targetNode,
				Path:       disk.Replicas[0].Path, // simulate same path
				LastSynced: time.Now(),
				IsPrimary:  false,
			})
			fmt.Printf("[vSAN] Rebalancing: Moving disk %s from %s to %s\n", disk.ID, sourceNode, targetNode)
			return nil
		}
	}

	return fmt.Errorf("no suitable disks found for rebalancing")
}

