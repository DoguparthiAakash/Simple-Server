package metrics

import (
	"bufio"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

type HostStats struct {
	CPUUsage float64 `json:"cpu_usage"`
	MemTotal uint64  `json:"mem_total"`
	MemUsed  uint64  `json:"mem_used"`
	MemUsage float64 `json:"mem_usage"`
	Timestamp int64  `json:"timestamp"`
}

type Monitor struct {
	mu         sync.RWMutex
	lastStats  HostStats
	prevIdle   uint64
	prevTotal  uint64
	Subscribers map[chan HostStats]struct{}
}

func NewMonitor() *Monitor {
	m := &Monitor{
		Subscribers: make(map[chan HostStats]struct{}),
	}
	go m.pollLoop()
	return m
}

func (m *Monitor) Subscribe() chan HostStats {
	ch := make(chan HostStats, 10)
	m.mu.Lock()
	m.Subscribers[ch] = struct{}{}
	m.mu.Unlock()
	return ch
}

func (m *Monitor) Unsubscribe(ch chan HostStats) {
	m.mu.Lock()
	if _, ok := m.Subscribers[ch]; ok {
		delete(m.Subscribers, ch)
		close(ch)
	}
	m.mu.Unlock()
}

func (m *Monitor) broadcast(stats HostStats) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	for ch := range m.Subscribers {
		select {
		case ch <- stats:
		default:
			// slow consumer, drop
		}
	}
}

func (m *Monitor) pollLoop() {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()

	for range ticker.C {
		stats := m.gatherStats()
		stats.Timestamp = time.Now().UnixMilli()
		m.broadcast(stats)
	}
}

func (m *Monitor) gatherStats() HostStats {
	if runtime.GOOS != "linux" {
		// Mock data for windows/mac dev
		v := float64(time.Now().Unix()%100)
		return HostStats{CPUUsage: v, MemTotal: 16000, MemUsed: uint64(v * 160), MemUsage: v}
	}

	stats := HostStats{}
	
	// CPU usage
	if idle, total, err := parseProcStat(); err == nil {
		diffIdle := idle - m.prevIdle
		diffTotal := total - m.prevTotal
		if diffTotal > 0 {
			stats.CPUUsage = 100 * (float64(diffTotal-diffIdle) / float64(diffTotal))
		}
		m.prevIdle = idle
		m.prevTotal = total
	}

	// Memory usage
	if total, available, err := parseProcMeminfo(); err == nil {
		stats.MemTotal = total / 1024 // MB
		used := total - available
		stats.MemUsed = used / 1024 // MB
		if total > 0 {
			stats.MemUsage = (float64(used) / float64(total)) * 100
		}
	}

	return stats
}

func parseProcStat() (idle, total uint64, err error) {
	file, err := os.Open("/proc/stat")
	if err != nil {
		return 0, 0, err
	}
	defer file.Close()

	scanner := bufio.NewScanner(file)
	if scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if fields[0] == "cpu" {
			for i := 1; i < len(fields); i++ {
				val, _ := strconv.ParseUint(fields[i], 10, 64)
				total += val
				if i == 4 { // idle is the 4th field after 'cpu'
					idle = val
				}
			}
			return idle, total, nil
		}
	}
	return 0, 0, fmt.Errorf("failed to parse /proc/stat")
}

func parseProcMeminfo() (total, available uint64, err error) {
	file, err := os.Open("/proc/meminfo")
	if err != nil {
		return 0, 0, err
	}
	defer file.Close()

	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, "MemTotal:") {
			fields := strings.Fields(line)
			total, _ = strconv.ParseUint(fields[1], 10, 64)
		} else if strings.HasPrefix(line, "MemAvailable:") {
			fields := strings.Fields(line)
			available, _ = strconv.ParseUint(fields[1], 10, 64)
		}
		if total > 0 && available > 0 {
			break
		}
	}
	return total, available, nil
}
