package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"log"
	"math/big"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"simple-server/internal/api"
	"simple-server/internal/api/handler"
	"simple-server/internal/cluster"
	"simple-server/internal/config"
	"simple-server/internal/network"
	"simple-server/internal/storage"
	"simple-server/internal/store"
)

func main() {
	cfg := config.LoadConfig()

	// 1. Initialize Database
	dbStore, err := store.NewStore(cfg.DBPath)
	if err != nil {
		log.Fatalf("failed to initialize database: %v", err)
	}
	defer dbStore.Close()

	// 2. Setup Clustering & API
	netMgr := network.NewManager()
	clusterMgr := cluster.NewClusterManager(netMgr)
	go clusterMgr.StartDiscovery()

	// Broadcast self
	hostname, _ := os.Hostname()
	go clusterMgr.StartHeartbeat(cluster.NodeInfo{
		ID:       handler.NewID(),
		Hostname: hostname,
		IP:       "127.0.0.1", // In real deployment this should be local IP
	}, func() []cluster.SDNInfo {
		nets, _ := dbStore.ListNetworks()
		var sdnNets []cluster.SDNInfo
		for _, n := range nets {
			sdnNets = append(sdnNets, cluster.SDNInfo{Name: n.Name, VNI: n.VNI})
		}
		return sdnNets
	})

	vsanMgr := storage.NewVSANManager()

	mux := http.NewServeMux()
	
	// API Handlers
	apiHandler := handler.NewAPI(dbStore, clusterMgr, vsanMgr)
	apiRouter := api.NewRouter(cfg, apiHandler)
	finalHandler := apiRouter.SetupRoutes(mux)

	// Health check
	mux.HandleFunc("/api/health", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte(`{"status":"ok"}`))
	})

	// 3. Serve Frontend Web UI
	// We check if "web" directory exists, if so serve it
	if _, err := os.Stat("web"); err == nil {
		mux.Handle("/", http.FileServer(http.Dir("web")))
	} else {
		log.Println("Warning: 'web' directory not found. Static UI will not be served.")
	}

	port := cfg.Port

	// 4. Ensure TLS Certificates Exist & Enable HTTPS Support
	ensureTLSCerts("server.crt", "server.key")

	srv := &http.Server{
		Addr:         ":" + port,
		Handler:      finalHandler,
		ReadTimeout:  15 * time.Second,
		WriteTimeout: 15 * time.Second,
		IdleTimeout:  60 * time.Second,
		TLSConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
		},
	}

	go func() {
		log.Printf("Simple-Server securely listening natively on https://0.0.0.0:%s", port)
		if err := srv.ListenAndServeTLS("server.crt", "server.key"); err != nil && err != http.ErrServerClosed {
			log.Fatalf("listen: %v", err)
		}
	}()

	// 5. Start Ingress Controller (L7 Reverse Proxy)
	ingressPort := 80 // Standard HTTP for Ingress (ACME handles 443 later)
	ingressCtrl := network.NewIngressController(dbStore)
	go func() {
		if err := ingressCtrl.Start(ingressPort); err != nil {
			log.Printf("Ingress Controller Error: %v", err)
		}
	}()

	// 6. Start Disaster Recovery Engine
	drMgr := storage.NewDRManager(dbStore)
	drMgr.StartWorker()

	// 7. Start gRPC Control Plane
	handler.StartTracing()
	grpcSrv := cluster.NewGRPCServer(dbStore, cfg.GRPCPort)
	go func() {
		if err := grpcSrv.Start(); err != nil {
			log.Printf("gRPC Server Error: %v", err)
		}
	}()

	// Graceful shutdown
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	log.Println("Shutting down Simple-Server...")

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	
	if err := srv.Shutdown(ctx); err != nil {
		log.Printf("Server forced to shutdown: %v", err)
	}
	
	log.Println("Server stopped")
}

// ensureTLSCerts checks for existing SSL keys and automatically generates 
// self-signed, 10-year expiration certificates if they don't exist.
func ensureTLSCerts(certPath, keyPath string) {
	if _, err := os.Stat(certPath); err == nil {
		if _, err := os.Stat(keyPath); err == nil {
			return // Keys exist, skip generation
		}
	}

	log.Println("TLS Certificates not found. Auto-generating secure self-signed keys...")

	priv, err := rsa.GenerateKey(rand.Reader, 4096)
	if err != nil {
		log.Fatalf("failed to generate RSA private key: %v", err)
	}

	template := x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject: pkix.Name{
			Organization: []string{"Simple-Server Runtime"},
		},
		NotBefore:             time.Now(),
		NotAfter:              time.Now().Add(time.Hour * 24 * 365 * 10), // 10 years
		KeyUsage:              x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}

	derBytes, err := x509.CreateCertificate(rand.Reader, &template, &template, &priv.PublicKey, priv)
	if err != nil {
		log.Fatalf("failed to create certificate: %v", err)
	}

	certOut, err := os.Create(certPath)
	if err != nil {
		log.Fatalf("failed to open cert.pem for writing: %v", err)
	}
	pem.Encode(certOut, &pem.Block{Type: "CERTIFICATE", Bytes: derBytes})
	certOut.Close()

	keyOut, err := os.OpenFile(keyPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0600)
	if err != nil {
		log.Fatalf("failed to open key.pem for writing: %v", err)
	}
	privBytes, err := x509.MarshalPKCS8PrivateKey(priv)
	if err != nil {
		log.Fatalf("unable to marshal private key: %v", err)
	}
	pem.Encode(keyOut, &pem.Block{Type: "PRIVATE KEY", Bytes: privBytes})
	keyOut.Close()

	log.Println("Successfully generated server.crt and server.key")
}
