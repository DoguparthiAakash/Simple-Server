package handler

import (
	crypto_rand "crypto/rand"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"simple-server/internal/hardware"
	"strings"

	"simple-server/internal/cluster"
	"simple-server/internal/container"
	"simple-server/internal/hypervisor"
	"simple-server/internal/metrics"
	"simple-server/internal/network"
	"simple-server/internal/storage"
	"simple-server/internal/store"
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

func (api *API) DB() *store.Store {
	return api.db
}



// NewID generates a simple random ID for resources
func NewID() string {
	b := make([]byte, 8)
	_, _ = crypto_rand.Read(b)
	return fmt.Sprintf("%x", b)
}

// --- VMs ---

func (api *API) HandleVMs(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleVMAction(w http.ResponseWriter, r *http.Request) {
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
		api.HandleVMVNC(w, r)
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
			api.HandleVMSnapshots(id, w, r)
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
		api.HandleVMSnapshots(id, w, r)
		return
	}

	writeError(w, http.StatusMethodNotAllowed, "method not allowed")
}

// --- LXC ---

func (api *API) HandleLXC(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleLXCAction(w http.ResponseWriter, r *http.Request) {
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
		api.HandleLXCConsole(w, r)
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

func (api *API) HandleStorage(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleStorageAction(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleMetricsStream(w http.ResponseWriter, r *http.Request) {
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
func (api *API) HandleHardware(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleClusterNodes(w http.ResponseWriter, r *http.Request) {
	nodes := api.cluster.GetNodes()
	recommendation, _ := api.scheduler.SelectNode()

	writeJSON(w, http.StatusOK, map[string]any{
		"nodes":       nodes,
		"recommended": recommendation,
	})
}
func (api *API) HandleVSANRebalance(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleVSANDisks(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	writeJSON(w, http.StatusOK, api.vsan.ListAllDisks())
}

func (api *API) HandleSDN(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleIngress(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleNetwork(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleNetworkAction(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleDRTargets(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleDRPolicies(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleVPCs(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleNamespaces(w http.ResponseWriter, r *http.Request) {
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

func (api *API) HandleNamespaceUsage(w http.ResponseWriter, r *http.Request) {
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
