package network

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"pi-automation-starter/internal/store"
	"sync"

	"golang.org/x/crypto/acme/autocert"
)

/**
 * Ingress Controller
 *
 * A high-performance L7 reverse proxy that routes traffic
 * to backend VMs/LXC based on IngressRoute definitions.
 */

type IngressController struct {
	db *store.Store
	mu sync.RWMutex
}

func NewIngressController(db *store.Store) *IngressController {
	return &IngressController{
		db: db,
	}
}

func (ic *IngressController) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	host := r.Host
	path := r.URL.Path

	// 1. Resolve Route from DB
	routes, err := ic.db.ListIngressRoutes()
	if err != nil {
		http.Error(w, "Ingress resolve error", http.StatusInternalServerError)
		return
	}

	var target *store.IngressRoute
	for _, route := range routes {
		if route.Domain == host {
			// Basic path matching (could be improved with trie or regex)
			if route.Path == "/" || path == route.Path || (len(route.Path) > 1 && path[:len(route.Path)] == route.Path) {
				target = &route
				break
			}
		}
	}

	if target == nil {
		http.Error(w, fmt.Sprintf("No ingress route defined for %s", host), http.StatusNotFound)
		return
	}

	// 2. Resolve Service IP (Service Mesh / Discovery)
	// For now, we assume we can reach the target via a internal lookup
	// In a real SDN, we would resolve via internal DNS or ARP
	targetIP, err := ic.resolveTargetIP(target.TargetType, target.TargetID)
	if err != nil {
		http.Error(w, fmt.Sprintf("Service discovery failed: %v", err), http.StatusServiceUnavailable)
		return
	}

	// 3. Proxy Traffic
	proxyURL, _ := url.Parse(fmt.Sprintf("http://%s:%d", targetIP, target.TargetPort))
	proxy := httputil.NewSingleHostReverseProxy(proxyURL)

	// Update headers for transparent proxying
	r.Header.Set("X-Forwarded-Host", r.Header.Get("Host"))
	r.Host = proxyURL.Host

	proxy.ServeHTTP(w, r)
}

func (ic *IngressController) resolveTargetIP(targetType, id string) (string, error) {
	// Logic to find the internal IP of the VM/LXC
	// In our current implementation, we might need to store the last known private IP
	// or use a discovery mechanism. For the MVP, we assume VMs are reachable on bridge.

	if targetType == "vm" {
		vm, err := ic.db.GetVM(id)
		if err != nil {
			return "", err
		}
		// In production, we'd query the 'virt-daemon' for the current DHCP lease or static IP
		return "10.0.0.50", nil // Place holder: Replace with dynamic discovery
	} else if targetType == "lxc" {
		_, err := ic.db.GetLXC(id)
		if err != nil {
			return "", err
		}
		return "10.0.0.51", nil // Place holder
	}

	return "", fmt.Errorf("unknown target type")
}

func (ic *IngressController) Start(port int) error {
	// 1. Setup ACME Manager for Automated SSL
	m := &autocert.Manager{
		Prompt:     autocert.AcceptTOS,
		Cache:      autocert.DirCache("certs"),
		HostPolicy: ic.hostPolicy,
	}

	// 2. HTTP Server (Redirects to HTTPS and handles Ingress)
	httpServer := &http.Server{
		Addr:    fmt.Sprintf(":%d", port),
		Handler: m.HTTPHandler(ic),
	}

	// 3. HTTPS Server (Terminate SSL)
	httpsServer := &http.Server{
		Addr:      ":443",
		Handler:   ic,
		TLSConfig: m.TLSConfig(),
	}

	log.Printf("Ingress Controller listening on 80 and 443 with Auto-SSL...")

	go func() {
		if err := httpsServer.ListenAndServeTLS("", ""); err != nil {
			log.Printf("HTTPS Ingress Error: %v", err)
		}
	}()

	return httpServer.ListenAndServe()
}

func (ic *IngressController) hostPolicy(ctx context.Context, host string) error {
	routes, _ := ic.db.ListIngressRoutes()
	for _, r := range routes {
		if r.Domain == host && r.SSLEnabled {
			return nil
		}
	}
	return fmt.Errorf("acme: host %s not allowed", host)
}
