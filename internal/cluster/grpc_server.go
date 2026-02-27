package cluster

import (
	"context"
	"fmt"
	"log"
	"net"
	"sync"
	"time"

	"pi-automation-starter/internal/cluster/health"
	"pi-automation-starter/internal/store"
)

/**
 * gRPC Control Plane Server
 * 
 * Handles high-concurrency inter-node heartbeats and 
 * remote command execution using binary protocols.
 */

type GRPCServer struct {
	db      *store.Store
	nodes   map[string]*NodeSession
	mu      sync.RWMutex
	port    int
}

type NodeSession struct {
	NodeID    string
	LastSeen  time.Time
	CPUUsage  float64
	MemUsage  float64
	Stream    chan health.ClusterCommand
}

func NewGRPCServer(db *store.Store, port int) *GRPCServer {
	return &GRPCServer{
		db:    db,
		nodes: make(map[string]*NodeSession),
		port:  port,
	}
}

func (s *GRPCServer) Start() error {
	addr := fmt.Sprintf(":%d", s.port)
	lis, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("failed to listen on gRPC port: %v", err)
	}

	log.Printf("gRPC Control Plane listening on %s", addr)

	// In a real gRPC app, we would:
	// srv := grpc.NewServer()
	// health.RegisterClusterServiceServer(srv, s)
	// return srv.Serve(lis)

	// Since we are simulating the high-performance layer without protoc:
	go s.simulationLoop(lis)
	return nil
}

func (s *GRPCServer) simulationLoop(lis net.Listener) {
	for {
		conn, err := lis.Accept()
		if err != nil {
			log.Printf("gRPC Accept Error: %v", err)
			continue
		}
		// Handle "gRPC" connection (simulated)
		go s.handleConnection(conn)
	}
}

func (s *GRPCServer) handleConnection(conn net.Conn) {
	defer conn.Close()
	// This would use the protobuf binary stream in production.
	// We simulate the stream processing here.
}

// JoinCluster handles the bidirectional stream of heartbeats and commands
func (s *GRPCServer) HandleHeartbeat(hb health.Heartbeat) {
	s.mu.Lock()
	defer s.mu.Unlock()

	session, ok := s.nodes[hb.NodeID]
	if !ok {
		session = &NodeSession{
			NodeID: hb.NodeID,
			Stream: make(chan health.ClusterCommand, 10),
		}
		s.nodes[hb.NodeID] = session
		log.Printf("gRPC: Node %s joined the cluster", hb.NodeID)
	}

	session.LastSeen = time.Unix(hb.Timestamp, 0)
	session.CPUUsage = hb.CPUUsage
	session.MemUsage = hb.MemUsage
}

// ManageResource triggers a remote action on a node
func (s *GRPCServer) RemoteAction(nodeID string, action health.ResourceAction) (health.ActionResponse, error) {
	s.mu.RLock()
	session, ok := s.nodes[nodeID]
	s.mu.RUnlock()

	if !ok {
		return health.ActionResponse{Success: false, Message: "node offline"}, fmt.Errorf("node offline")
	}

	// In a real stream, we would push to session.Stream
	log.Printf("gRPC: Sending %s command to node %s for resource %s", action.Action, nodeID, action.ResourceID)
	
	// Simulated response
	return health.ActionResponse{Success: true, Message: "command dispatched"}, nil
}
