package cluster

import (
	"sort"
)

/**
 * Resource Scheduler
 * 
 * Implements scheduling algorithms to determine the optimal node
 * for resource placement (VMs/LXC) across the cluster.
 */

type Scheduler struct {
	manager *ClusterManager
}

func NewScheduler(manager *ClusterManager) *Scheduler {
	return &Scheduler{manager: manager}
}

// SelectNode picks the best node based on a "Least Loaded" priority:
// 1. Minimum CPU Usage
// 2. Maximum Free Memory
// 3. Lowest Resource Count
func (s *Scheduler) SelectNode() (*NodeInfo, error) {
	nodes := s.manager.GetNodes()
	if len(nodes) == 0 {
		return nil, nil // No remote nodes discovered
	}

	// Sort nodes by score (lower is better/more available)
	sort.Slice(nodes, func(i, j int) bool {
		scoreI := (nodes[i].CPUUsage * 2) + (nodes[i].MemUsage) + float64(nodes[i].VMCount+nodes[i].LXCCount)
		scoreJ := (nodes[j].CPUUsage * 2) + (nodes[j].MemUsage) + float64(nodes[j].VMCount+nodes[j].LXCCount)
		return scoreI < scoreJ
	})

	return &nodes[0], nil
}

func (s *Scheduler) RankNodes() []NodeInfo {
	nodes := s.manager.GetNodes()
	sort.Slice(nodes, func(i, j int) bool {
		scoreI := (nodes[i].CPUUsage * 2) + (nodes[i].MemUsage)
		scoreJ := (nodes[j].CPUUsage * 2) + (nodes[j].MemUsage)
		return scoreI < scoreJ
	})
	return nodes
}
