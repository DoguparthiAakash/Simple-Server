package api

import (
	crypto_rand "crypto/rand"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"pi-automation-starter/internal/hardware"
	"strings"

	jwt "github.com/golang-jwt/jwt/v5"

	"pi-automation-starter/internal/cluster"
	"pi-automation-starter/internal/container"
	"pi-automation-starter/internal/hypervisor"
	"pi-automation-starter/internal/metrics"
	"pi-automation-starter/internal/network"
	"pi-automation-starter/internal/storage"
	"pi-automation-starter/internal/store"
)

type API struct {
	db        *store.Store
	kvm       *hypervisor.KVMManager
	lxc       *container.LXCManager
	storeMgr  *storage.Manager
	monitor   *metrics.Monitor
	netMgr    *network.NetworkManager
	cluster   *cluster.ClusterManager
	scheduler *cluster.Scheduler
	vsan      *storage.VSANManager
	vpc       *network.VPCManager
}

func NewAPI(db *store.Store, clusterMgr *cluster.ClusterManager, vsanMgr *storage.VSANManager) *API {
	sm, _ := storage.NewManager("images")
	scheduler := cluster.NewScheduler(clusterMgr)
	return &API{
		db:        db,
		kvm:       hypervisor.NewKVMManager(db),
		lxc:       container.NewLXCManager(db),
		storeMgr:  sm,
		monitor:   metrics.NewMonitor(),
		netMgr:    network.NewManager(),
		cluster:   clusterMgr,
		scheduler: scheduler,
		vsan:      vsanMgr,
		vpc:       network.NewVPCManager(),
	}
}

func (api *API) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Extract token from Authorization header or query parameter (for WebSockets)
		authHeader := r.Header.Get("Authorization")
		var tokenStr string

		if authHeader != "" && strings.HasPrefix(authHeader, "Bearer ") {
			tokenStr = strings.TrimPrefix(authHeader, "Bearer ")
		} else if r.URL.Query().Get("token") != "" {
			tokenStr = r.URL.Query().Get("token")
		}

		if tokenStr == "" {
			writeError(w, http.StatusUnauthorized, "missing authentication token")
			return
		}

		// Verify Token
		token, err := jwt.Parse(tokenStr, func(t *jwt.Token) (interface{}, error) {
			if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
				return nil, fmt.Errorf("unexpected signing method")
			}
			return JWTSecretKey, nil
		})

		if err != nil || !token.Valid {
			writeError(w, http.StatusUnauthorized, "invalid or expired token")
			return
		}

		// Proceed to endpoint
		next(w, r)
	}
}

func (api *API) SetupRoutes(mux *http.ServeMux) http.Handler {
	// Public routes
	mux.HandleFunc("/api/v1/auth/login", api.handleLogin)

	// Protected routes
	mux.HandleFunc("/api/v1/vms", api.requireAuth(api.handleVMs))
	mux.HandleFunc("/api/v1/vms/", api.requireAuth(api.handleVMAction))

	mux.HandleFunc("/api/v1/lxc", api.requireAuth(api.handleLXC))
	mux.HandleFunc("/api/v1/lxc/", api.requireAuth(api.handleLXCAction))

	mux.HandleFunc("/api/v1/storage", api.requireAuth(api.handleStorage))
	mux.HandleFunc("/api/v1/storage/vsan/disks", api.requireAuth(api.handleVSANDisks))
	mux.HandleFunc("/api/v1/storage/", api.requireAuth(api.handleStorageAction))

	mux.HandleFunc("/api/v1/network", api.requireAuth(api.handleNetwork))
	mux.HandleFunc("/api/v1/network/sdn", api.requireAuth(api.handleSDN))
	mux.HandleFunc("/api/v1/network/ingress", api.requireAuth(api.handleIngress))
	mux.HandleFunc("/api/v1/network/", api.requireAuth(api.handleNetworkAction))

	mux.HandleFunc("/api/v1/hardware", api.requireAuth(api.handleHardware))
	mux.HandleFunc("/api/v1/cluster/nodes", api.requireAuth(api.handleClusterNodes))
	mux.HandleFunc("/api/v1/storage/vsan/rebalance", api.requireAuth(api.handleVSANRebalance))
	mux.HandleFunc("/api/v1/storage/dr/targets", api.requireAuth(api.handleDRTargets))
	mux.HandleFunc("/api/v1/storage/dr/policies", api.requireAuth(api.handleDRPolicies))
	mux.HandleFunc("/api/v1/namespaces", api.requireAuth(api.handleNamespaces))
	mux.HandleFunc("/api/v1/namespaces/", api.requireAuth(api.handleNamespaceUsage))
	mux.HandleFunc("/api/v1/network/vpcs", api.requireAuth(api.handleVPCs))
	mux.HandleFunc("/api/v1/metrics/stream", api.requireAuth(api.handleMetricsStream))

	// Wrap entire router with Observability
	return api.observabilityMiddleware(mux)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

// NewID generates a simple random ID for resources
func NewID() string {
	b := make([]byte, 8)
	_, _ = crypto_rand.Read(b)
	return fmt.Sprintf("%x", b)
}

// --- VMs ---

func (api *API) handleVMs(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		vms, err := api.db.ListVMs()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, vms)

	case http.MethodPost:
		var vm store.VM
		if err := json.NewDecoder(r.Body).Decode(&vm); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}

		// Phase 16: Quota Admission Control
		if err := api.enforceQuota(vm.NamespaceID, vm.CPU, int64(vm.Memory)); err != nil {
			writeError(w, http.StatusForbidden, "Admission Denied: "+err.Error())
			return
		}

		// Default replication factor if not provided
		if vm.ReplicationFactor == 0 {
			vm.ReplicationFactor = 1
		}
		if err := api.kvm.CreateVM(vm); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, vm)

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleVMAction(w http.ResponseWriter, r *http.Request) {
	// Path like /api/v1/vms/{id}/start , /api/v1/vms/{id}/stop, /api/v1/vms/{id}
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/vms/")
	parts := strings.Split(path, "/")
	id := parts[0]

	if id == "" {
		writeError(w, http.StatusBadRequest, "missing vm id")
		return
	}

	if len(parts) == 1 && r.Method == http.MethodDelete {
		if err := api.kvm.DeleteVM(id); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
		return
	}

	if len(parts) == 2 && parts[1] == "vnc" {
		api.handleVMVNC(w, r)
		return
	}

	if len(parts) >= 2 && r.Method == http.MethodPost {
		action := parts[1]
		var err error
		switch action {
		case "start":
			err = api.kvm.StartVM(id)
		case "stop":
			err = api.kvm.StopVM(id)
		case "snapshots":
			api.handleVMSnapshots(id, w, r)
			return
		case "migrate":
			var req struct {
				TargetIP   string `json:"target_ip"`
				TargetPort int    `json:"target_port"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				writeError(w, http.StatusBadRequest, "invalid request")
				return
			}
			err = api.kvm.MigrateVM(id, req.TargetIP, req.TargetPort)
		case "prepare-migration":
			var req struct {
				Port int `json:"port"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				writeError(w, http.StatusBadRequest, "invalid request")
				return
			}
			err = api.kvm.StartVMInternal(id, req.Port)
		default:
			writeError(w, http.StatusBadRequest, "invalid action")
			return
		}

		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "success"})
		return
	}

	if len(parts) >= 2 && parts[1] == "snapshots" && r.Method == http.MethodGet {
		api.handleVMSnapshots(id, w, r)
		return
	}

	writeError(w, http.StatusMethodNotAllowed, "method not allowed")
}

// --- LXC ---

func (api *API) handleLXC(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		containers, err := api.db.ListLXCs()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, containers)

	case http.MethodPost:
		var c store.LXC
		if err := json.NewDecoder(r.Body).Decode(&c); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}

		// Phase 16: Quota Admission Control
		if err := api.enforceQuota(c.NamespaceID, c.CPU, int64(c.Memory)); err != nil {
			writeError(w, http.StatusForbidden, "Admission Denied: "+err.Error())
			return
		}

		if err := api.lxc.CreateContainer(c); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, c)

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleLXCAction(w http.ResponseWriter, r *http.Request) {
	// Path like /api/v1/lxc/{id}/start
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/lxc/")
	parts := strings.Split(path, "/")
	id := parts[0]

	if id == "" {
		writeError(w, http.StatusBadRequest, "missing lxc id")
		return
	}

	if len(parts) == 1 && r.Method == http.MethodDelete {
		if err := api.lxc.DeleteContainer(id); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
		return
	}

	if len(parts) == 2 && parts[1] == "console" {
		api.handleLXCConsole(w, r)
		return
	}

	if len(parts) == 2 && r.Method == http.MethodPost {
		action := parts[1]
		var err error
		switch action {
		case "start":
			err = api.lxc.StartContainer(id)
		case "stop":
			err = api.lxc.StopContainer(id)
		case "clone":
			var req struct {
				Name string `json:"name"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				writeError(w, http.StatusBadRequest, "invalid request")
				return
			}
			err = api.lxc.CloneContainer(id, NewID(), req.Name)
		default:
			writeError(w, http.StatusBadRequest, "invalid action")
			return
		}

		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "success"})
		return
	}

	writeError(w, http.StatusMethodNotAllowed, "method not allowed")
}

// --- Storage ---

func (api *API) handleStorage(w http.ResponseWriter, r *http.Request) {
	if api.storeMgr == nil {
		writeError(w, http.StatusInternalServerError, "storage manager not initialized")
		return
	}

	switch r.Method {
	case http.MethodGet:
		files, err := api.storeMgr.ListFiles()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, files)

	case http.MethodPost:
		// Handle file upload
		err := r.ParseMultipartForm(10 << 20) // 10 MB limit for memory parsing
		if err != nil {
			writeError(w, http.StatusBadRequest, "failed to parse multipart form")
			return
		}

		file, handler, err := r.FormFile("file")
		if err != nil {
			writeError(w, http.StatusBadRequest, "missing 'file' in form")
			return
		}
		defer file.Close()

		if err := api.storeMgr.SaveUpload(file, handler); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, map[string]string{"status": "uploaded", "filename": handler.Filename})

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleStorageAction(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/storage/")
	parts := strings.Split(path, "/")
	filename := parts[0]

	if filename == "" {
		writeError(w, http.StatusBadRequest, "missing filename")
		return
	}

	if r.Method == http.MethodDelete {
		if err := api.storeMgr.DeleteFile(filename); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
		return
	}

	writeError(w, http.StatusMethodNotAllowed, "method not allowed")
}

// --- Metrics ---

func (api *API) handleMetricsStream(w http.ResponseWriter, r *http.Request) {
	// Support Server-Sent Events (SSE)
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	// Allow cross-origin for potential external UI, or just clear proxying
	w.Header().Set("Access-Control-Allow-Origin", "*")

	flusher, ok := w.(http.Flusher)
	if !ok {
		writeError(w, http.StatusInternalServerError, "streaming unsupported")
		return
	}

	ch := api.monitor.Subscribe()
	defer api.monitor.Unsubscribe(ch)

	// Send an initial ping so the client knows it connected
	fmt.Fprintf(w, "event: ping\ndata: connected\n\n")
	flusher.Flush()

	for {
		select {
		case <-r.Context().Done():
			return // client closed connection
		case stats, ok := <-ch:
			if !ok {
				return // Channel closed (e.g. server shutdown)
			}
			data, err := json.Marshal(stats)
			if err == nil {
				fmt.Fprintf(w, "data: %s\n\n", data)
				flusher.Flush()
			}
		}
	}
}
func (api *API) handleHardware(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	var req struct {
		Governor string `json:"governor"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request")
		return
	}

	if err := hardware.SetGovernor(req.Governor); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]string{"status": "applied", "governor": req.Governor})
}

func (api *API) handleClusterNodes(w http.ResponseWriter, r *http.Request) {
	nodes := api.cluster.GetNodes()
	recommendation, _ := api.scheduler.SelectNode()

	writeJSON(w, http.StatusOK, map[string]any{
		"nodes":       nodes,
		"recommended": recommendation,
	})
}
func (api *API) handleVSANRebalance(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}

	var req struct {
		SourceNode string `json:"source_node"`
		TargetNode string `json:"target_node"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}

	if err := api.vsan.Rebalance(req.SourceNode, req.TargetNode); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]string{"status": "rebalance_triggered"})
}

func (api *API) handleVSANDisks(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, api.vsan.ListAllDisks())
}

func (api *API) handleSDN(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		nets, err := api.db.ListNetworks()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, nets)

	case http.MethodPost:
		var n store.SDNNetwork
		if err := json.NewDecoder(r.Body).Decode(&n); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}

		// Logic:
		// 1. Create Bridge if it doesn't exist
		_ = api.netMgr.CreateBridge(n.Bridge)

		// 2. Create VXLAN interface (assuming eth0 as physical dev for now)
		vxName := fmt.Sprintf("vxlan%d", n.VNI)
		if err := api.netMgr.CreateVXLAN(vxName, n.VNI, "eth0"); err != nil {
			writeError(w, http.StatusInternalServerError, fmt.Sprintf("failed to create vxlan: %v", err))
			return
		}

		// 3. Link VXLAN to Bridge
		if err := api.netMgr.JoinVXLANToBridge(vxName, n.Bridge); err != nil {
			writeError(w, http.StatusInternalServerError, fmt.Sprintf("failed to link vxlan to bridge: %v", err))
			return
		}

		// 4. Link to VPC if specified
		if n.VPCID != "" {
			if err := api.vpc.RouteVNIToVPC(n.VNI, n.VPCID); err != nil {
				log.Printf("VPC routing failed: %v", err)
			}
		}

		// 5. Save to DB
		if err := api.db.AddNetwork(n); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, n)

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleIngress(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		routes, err := api.db.ListIngressRoutes()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, routes)

	case http.MethodPost:
		var ir store.IngressRoute
		if err := json.NewDecoder(r.Body).Decode(&ir); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		ir.ID = NewID()

		if err := api.db.AddIngressRoute(ir); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, ir)

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleNetwork(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		bridges, err := api.netMgr.ListBridges()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, bridges)
	case http.MethodPost:
		var req struct {
			Name string `json:"name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		if err := api.netMgr.CreateBridge(req.Name); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, req)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleNetworkAction(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/network/")
	name := strings.TrimSpace(path)
	if name == "" {
		writeError(w, http.StatusBadRequest, "missing bridge name")
		return
	}
	if r.Method == http.MethodDelete {
		if err := api.netMgr.DeleteBridge(name); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
		return
	}
	writeError(w, http.StatusMethodNotAllowed, "method not allowed")
}

func (api *API) handleDRTargets(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		targets, err := api.db.ListBackupTargets()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, targets)
	case http.MethodPost:
		var t store.BackupTarget
		if err := json.NewDecoder(r.Body).Decode(&t); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		t.ID = NewID()
		if err := api.db.AddBackupTarget(t); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, t)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleDRPolicies(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		policies, err := api.db.ListProtectionPolicies()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, policies)
	case http.MethodPost:
		var p store.ProtectionPolicy
		if err := json.NewDecoder(r.Body).Decode(&p); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		p.ID = NewID()
		if err := api.db.AddProtectionPolicy(p); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, p)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) enforceQuota(nsID string, reqCPU int, reqMem int64) error {
	if nsID == "" || nsID == "default" {
		return nil // No quota for default/root for now
	}
	ns, err := api.db.GetNamespace(nsID)
	if err != nil {
		return fmt.Errorf("failed to get namespace: %v", err)
	}
	usedCPU, usedMem, _, err := api.db.GetNamespaceUsage(nsID)
	if err != nil {
		return fmt.Errorf("failed to get usage: %v", err)
	}

	if usedCPU+reqCPU > ns.Quota.MaxCPU {
		return fmt.Errorf("CPU quota exceeded (%d/%d)", usedCPU+reqCPU, ns.Quota.MaxCPU)
	}
	if usedMem+reqMem > ns.Quota.MaxMemory {
		return fmt.Errorf("Memory quota exceeded (%d/%d MB)", usedMem+reqMem, ns.Quota.MaxMemory)
	}
	return nil
}

func (api *API) handleVPCs(w http.ResponseWriter, r *http.Request) {
	nsID := r.URL.Query().Get("namespace_id")
	switch r.Method {
	case http.MethodGet:
		vpcs, err := api.db.ListVPCs(nsID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, vpcs)
	case http.MethodPost:
		var v store.VPC
		if err := json.NewDecoder(r.Body).Decode(&v); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		v.ID = NewID()
		if err := api.db.AddVPC(v); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}

		// Logic: Setup L3 environment
		if err := api.vpc.SetupVPC(v.ID, v.Subnet, v.GatewayIP); err != nil {
			log.Printf("VPC setup error: %v", err)
		}

		writeJSON(w, http.StatusCreated, v)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleNamespaces(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		ns, err := api.db.ListNamespaces()
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, ns)
	case http.MethodPost:
		var n store.Namespace
		if err := json.NewDecoder(r.Body).Decode(&n); err != nil {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
		n.ID = NewID()
		if err := api.db.AddNamespace(n); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusCreated, n)
	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (api *API) handleNamespaceUsage(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/v1/namespaces/")
	parts := strings.Split(path, "/")
	if len(parts) == 0 || parts[0] == "" {
		writeError(w, http.StatusBadRequest, "missing namespace id")
		return
	}
	id := parts[0]

	ns, err := api.db.GetNamespace(id)
	if err != nil {
		writeError(w, http.StatusNotFound, "namespace not found")
		return
	}

	usedCPU, usedMem, usedStorage, err := api.db.GetNamespaceUsage(id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"namespace_id": id,
		"max_cpu":      ns.Quota.MaxCPU,
		"max_memory":   ns.Quota.MaxMemory,
		"max_storage":  ns.Quota.MaxStorage,
		"used_cpu":     usedCPU,
		"used_memory":  usedMem,
		"used_storage": usedStorage,
	})
}
