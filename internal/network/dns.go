package network

import (
	"fmt"
	"log"
	"net"
	"pi-automation-starter/internal/store"
	"strings"
	"sync"
)

/**
 * Service Mesh: Internal DNS Resolver
 *
 * Provides zero-config service discovery for the SDN overlay.
 * Resolves [name].internal or [name].[env].ss addresses
 * to cluster private IPs.
 */

type DNSResolver struct {
	db      *store.Store
	mu      sync.RWMutex
	records map[string]string // hostname -> IP cache
}

func NewDNSResolver(db *store.Store) *DNSResolver {
	return &DNSResolver{
		db:      db,
		records: make(map[string]string),
	}
}

func (d *DNSResolver) Start(port int) error {
	addr, err := net.ResolveUDPAddr("udp", fmt.Sprintf(":%d", port))
	if err != nil {
		return err
	}

	conn, err := net.ListenUDP("udp", addr)
	if err != nil {
		return err
	}
	defer conn.Close()

	log.Printf("Internal DNS Resolver listening on UDP %d...", port)

	buf := make([]byte, 512)
	for {
		n, remoteAddr, err := conn.ReadFromUDP(buf)
		if err != nil {
			continue
		}

		// This is a minimal skeleton. A production implementation would
		// use a library like 'miekg/dns' to parse and respond to queries.
		// For the Phase 13 prototype, we log the resolution request.
		query := string(buf[:n])
		log.Printf("DNS Query from %v: %s", remoteAddr, query)

		// Response logic would go here
	}
}

func (d *DNSResolver) Resolve(hostname string) (string, error) {
	d.mu.RLock()
	if ip, ok := d.records[hostname]; ok {
		d.mu.RUnlock()
		return ip, nil
	}
	d.mu.RUnlock()

	// 1. Check VMs
	vms, _ := d.db.ListVMs()
	for _, vm := range vms {
		if strings.ToLower(vm.Name+".internal") == strings.ToLower(hostname) {
			// In a real SDN, we'd retrieve the assigned IP from the SDN segment manager
			return "10.0.0.50", nil
		}
	}

	// 2. Check Containers
	lxc, _ := d.db.ListLXCs()
	for _, c := range lxc {
		if strings.ToLower(c.Name+".internal") == strings.ToLower(hostname) {
			return "10.0.0.51", nil
		}
	}

	return "", fmt.Errorf("hostname %s not found in service mesh", hostname)
}
