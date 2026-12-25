package api

import (
	"net/http"
	"simple-server/internal/api/handler"
	"simple-server/internal/auth"
	"simple-server/internal/config"
	"simple-server/internal/modstore"
)

type Router struct {
	cfg *config.Config
	api *handler.API
}

func NewRouter(cfg *config.Config, api *handler.API) *Router {
	return &Router{
		cfg: cfg,
		api: api,
	}
}

func (rt *Router) SetupRoutes(mux *http.ServeMux) http.Handler {
	// Public routes
	mux.HandleFunc("/api/v1/auth/login", handler.HandleLogin(rt.cfg, rt.api.DB()))

	// Protected routes
	mux.HandleFunc("/api/v1/vms", auth.RequireAuth(rt.cfg, rt.api.HandleVMs))
	mux.HandleFunc("/api/v1/vms/", auth.RequireAuth(rt.cfg, rt.api.HandleVMAction))

	mux.HandleFunc("/api/v1/lxc", auth.RequireAuth(rt.cfg, rt.api.HandleLXC))
	mux.HandleFunc("/api/v1/lxc/", auth.RequireAuth(rt.cfg, rt.api.HandleLXCAction))

	mux.HandleFunc("/api/v1/storage", auth.RequireAuth(rt.cfg, rt.api.HandleStorage))
	mux.HandleFunc("/api/v1/storage/vsan/disks", auth.RequireAuth(rt.cfg, rt.api.HandleVSANDisks))
	mux.HandleFunc("/api/v1/storage/", auth.RequireAuth(rt.cfg, rt.api.HandleStorageAction))

	mux.HandleFunc("/api/v1/network", auth.RequireAuth(rt.cfg, rt.api.HandleNetwork))
	mux.HandleFunc("/api/v1/network/sdn", auth.RequireAuth(rt.cfg, rt.api.HandleSDN))
	mux.HandleFunc("/api/v1/network/ingress", auth.RequireAuth(rt.cfg, rt.api.HandleIngress))
	mux.HandleFunc("/api/v1/network/", auth.RequireAuth(rt.cfg, rt.api.HandleNetworkAction))

	mux.HandleFunc("/api/v1/hardware", auth.RequireAuth(rt.cfg, rt.api.HandleHardware))
	mux.HandleFunc("/api/v1/cluster/nodes", auth.RequireAuth(rt.cfg, rt.api.HandleClusterNodes))
	mux.HandleFunc("/api/v1/storage/vsan/rebalance", auth.RequireAuth(rt.cfg, rt.api.HandleVSANRebalance))
	mux.HandleFunc("/api/v1/storage/dr/targets", auth.RequireAuth(rt.cfg, rt.api.HandleDRTargets))
	mux.HandleFunc("/api/v1/storage/dr/policies", auth.RequireAuth(rt.cfg, rt.api.HandleDRPolicies))
	mux.HandleFunc("/api/v1/namespaces", auth.RequireAuth(rt.cfg, rt.api.HandleNamespaces))
	mux.HandleFunc("/api/v1/namespaces/", auth.RequireAuth(rt.cfg, rt.api.HandleNamespaceUsage))
	mux.HandleFunc("/api/v1/network/vpcs", auth.RequireAuth(rt.cfg, rt.api.HandleVPCs))
	mux.HandleFunc("/api/v1/metrics/stream", auth.RequireAuth(rt.cfg, rt.api.HandleMetricsStream))

	// Module Store: list, install, remove, status. Backed by modstore/ in the
	// repo (or /etc/simple-server after `make install`).
	store := modstore.New()
	mux.HandleFunc("/api/v1/store", auth.RequireAuth(rt.cfg, modstore.HandleList(store)))
	mux.HandleFunc("/api/v1/store/", auth.RequireAuth(rt.cfg, modstore.HandleAction(store)))

	// Wrap entire router with Observability
	return rt.api.ObservabilityMiddleware(mux)
}
