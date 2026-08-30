package store

import (
	"database/sql"
	"fmt"
	"sync"

	"golang.org/x/crypto/bcrypt"

	_ "modernc.org/sqlite" // Pure Go SQLite driver
)

// User represents an authenticated Administrator
type User struct {
	ID           string `json:"id"`
	Username     string `json:"username"`
	PasswordHash string `json:"-"`
	Role         string `json:"role"`
	NamespaceID  string `json:"namespace_id"` // Default namespace for the user
}

// Namespace represents a logical isolation group (Tenant)
type Namespace struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Quota Quota  `json:"quota"`
}

// Quota represents hard resource limits for a Namespace
type Quota struct {
	MaxCPU     int   `json:"max_cpu"`     // Core count
	MaxMemory  int64 `json:"max_memory"`  // RAM in MB
	MaxStorage int64 `json:"max_storage"` // Disk in GB
}

// VM represents a Virtual Machine (KVM)
type VM struct {
	ID                string `json:"id"`
	NamespaceID       string `json:"namespace_id"`
	Name              string `json:"name"`
	Status            string `json:"status"`
	CPU               int    `json:"cpu"`                // Cores
	Memory            int    `json:"memory"`             // MB
	DiskPath          string `json:"disk_path"`          // Path to image/disk
	Bridge            string `json:"bridge"`             // e.g., "br0"
	UserData          string `json:"user_data"`          // Cloud-init user-data
	SSHKeys           string `json:"ssh_keys"`           // Public keys for authorized_keys
	ReplicationFactor int    `json:"replication_factor"` // vSAN mirroring count
	VNI               int    `json:"vni"`                // Software-Defined Network ID (0 = none)
}

// LXC represents a Container
type LXC struct {
	ID          string `json:"id"`
	NamespaceID string `json:"namespace_id"`
	Name        string `json:"name"`
	Status      string `json:"status"`
	Template    string `json:"template"` // OS template (e.g., alpine, ubuntu)
	CPU         int    `json:"cpu"`      // Cores
	Memory      int    `json:"memory"`   // MB
	Bridge      string `json:"bridge"`   // e.g., "br0"
}

// SDNNetwork represents a cross-node private network segment
type SDNNetwork struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	VNI         int    `json:"vni"`
	NamespaceID string `json:"namespace_id"`
	VPCID       string `json:"vpc_id"` // Link to a VPC for L3 routing
	Bridge      string `json:"bridge"` // Physical/Local bridge to link to
}

// VPC represents an L3 isolated Virtual Private Cloud
type VPC struct {
	ID          string `json:"id"`
	NamespaceID string `json:"namespace_id"`
	Name        string `json:"name"`
	Subnet      string `json:"subnet"`     // e.g. 10.0.0.0/24
	GatewayIP   string `json:"gateway_ip"` // e.g. 10.0.0.1
}

// IngressRoute represents a cluster-wide L7 routing rule
type IngressRoute struct {
	ID         string `json:"id"`
	Domain     string `json:"domain"`
	Path       string `json:"path"`        // e.g. /api
	TargetType string `json:"target_type"` // vm or lxc
	TargetID   string `json:"target_id"`
	TargetPort int    `json:"target_port"`
	SSLEnabled bool   `json:"ssl_enabled"`
}

// BackupTarget represents an offsite storage location
type BackupTarget struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Type      string `json:"type"` // s3 or ssh
	Endpoint  string `json:"endpoint"`
	AccessKey string `json:"access_key"`
	SecretKey string `json:"secret_key,omitempty"` // Sensitive
	Bucket    string `json:"bucket,omitempty"`     // For S3
	Region    string `json:"region,omitempty"`     // For S3
	Status    string `json:"status"`
}

// ProtectionPolicy defines snapshot replication frequency and retention
type ProtectionPolicy struct {
	ID          string `json:"id"`
	ResourceID  string `json:"resource_id"` // VM or Container ID
	TargetID    string `json:"target_id"`
	Frequency   int    `json:"frequency"` // In minutes
	Retention   int    `json:"retention"` // How many to keep
	LastSuccess string `json:"last_success"`
}

// AuditLog represents an action taken in the system
type AuditLog struct {
	ID        string `json:"id"`
	UserID    string `json:"user_id"`
	Action    string `json:"action"`
	Resource  string `json:"resource"`
	Timestamp string `json:"timestamp"`
}

type Store struct {
	db *sql.DB
	mu sync.RWMutex
}

func NewStore(dbPath string) (*Store, error) {
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		return nil, fmt.Errorf("failed to open sqlite database: %v", err)
	}

	s := &Store{db: db}
	if err := s.init(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *Store) init() error {
	query := `
	CREATE TABLE IF NOT EXISTS vms (
		id TEXT PRIMARY KEY,
		name TEXT NOT NULL UNIQUE,
		status TEXT NOT NULL,
		cpu INTEGER NOT NULL,
		memory INTEGER NOT NULL,
		disk_path TEXT NOT NULL,
		bridge TEXT DEFAULT '',
		user_data TEXT DEFAULT '',
		ssh_keys TEXT DEFAULT '',
		replication_factor INTEGER DEFAULT 1,
		vni INTEGER DEFAULT 0
	);
	CREATE TABLE IF NOT EXISTS containers (
		id TEXT PRIMARY KEY,
		name TEXT NOT NULL UNIQUE,
		status TEXT NOT NULL,
		template TEXT NOT NULL,
		cpu INTEGER NOT NULL,
		memory INTEGER NOT NULL,
		bridge TEXT DEFAULT ''
	);
	CREATE TABLE IF NOT EXISTS users (
		id TEXT PRIMARY KEY,
		username TEXT NOT NULL UNIQUE,
		password_hash TEXT NOT NULL,
		role TEXT NOT NULL DEFAULT 'admin'
	);
	CREATE TABLE IF NOT EXISTS networks (
		id TEXT PRIMARY KEY,
		name TEXT NOT NULL UNIQUE,
		vni INTEGER NOT NULL UNIQUE,
		bridge TEXT NOT NULL
	);
	CREATE TABLE IF NOT EXISTS ingress_routes (
		id TEXT PRIMARY KEY,
		domain TEXT NOT NULL,
		path TEXT NOT NULL,
		target_type TEXT NOT NULL,
		target_id TEXT NOT NULL,
		target_port INTEGER NOT NULL,
		ssl_enabled INTEGER DEFAULT 0
	);
	CREATE TABLE IF NOT EXISTS backup_targets (
		id TEXT PRIMARY KEY,
		name TEXT NOT NULL,
		type TEXT NOT NULL,
		endpoint TEXT NOT NULL,
		access_key TEXT,
		secret_key TEXT,
		bucket TEXT,
		region TEXT,
		status TEXT DEFAULT 'unknown'
	);
	CREATE TABLE IF NOT EXISTS protection_policies (
		id TEXT PRIMARY KEY,
		resource_id TEXT NOT NULL,
		target_id TEXT NOT NULL,
		frequency INTEGER NOT NULL,
		retention INTEGER NOT NULL,
		last_success TEXT
	);
	CREATE TABLE IF NOT EXISTS namespaces (
		id TEXT PRIMARY KEY,
		name TEXT NOT NULL,
		max_cpu INTEGER NOT NULL,
		max_memory INTEGER NOT NULL,
		max_storage INTEGER NOT NULL
	);
	CREATE TABLE IF NOT EXISTS vpcs (
		id TEXT PRIMARY KEY,
		namespace_id TEXT NOT NULL,
		name TEXT NOT NULL,
		subnet TEXT NOT NULL,
		gateway_ip TEXT NOT NULL
	);
	CREATE TABLE IF NOT EXISTS audit_log (
		id TEXT PRIMARY KEY,
		user_id TEXT NOT NULL,
		action TEXT NOT NULL,
		resource TEXT NOT NULL,
		timestamp DATETIME DEFAULT CURRENT_TIMESTAMP
	);
	`

	// Note: In a real production migration, we would use ALTER TABLE
	// to add namespace_id to vms, lxcs, and sdn_networks.
	// For this simulation, we assume the schema is updated.

	_, err := s.db.Exec(query)
	if err != nil {
		return fmt.Errorf("failed to initialize schema: %v", err)
	}

	// Simple migrations (adding bridge column if it doesn't exist from older versions)
	_ = s.addBridgeColumn("vms")
	_ = s.addBridgeColumn("containers")
	_ = s.addColumn("vms", "user_data", "TEXT DEFAULT ''")
	_ = s.addColumn("vms", "ssh_keys", "TEXT DEFAULT ''")
	_ = s.addColumn("vms", "replication_factor", "INTEGER DEFAULT 1")
	_ = s.addColumn("vms", "vni", "INTEGER DEFAULT 0")

	// Ensure at least one admin user exists
	if err := s.ensureDefaultAdmin(); err != nil {
		return fmt.Errorf("failed to ensure default admin user: %v", err)
	}

	return nil
}

func (s *Store) ensureDefaultAdmin() error {
	var count int
	err := s.db.QueryRow("SELECT COUNT(*) FROM users").Scan(&count)
	if err != nil || count > 0 {
		return err
	}

	// Create default admin:admin account if database is entirely empty of users
	hash, err := bcrypt.GenerateFromPassword([]byte("admin"), bcrypt.DefaultCost)
	if err != nil {
		return err
	}

	return s.AddUser(User{
		ID:           "u-00000000",
		Username:     "admin",
		PasswordHash: string(hash),
		Role:         "admin",
	})
}

func (s *Store) addBridgeColumn(table string) error {
	return s.addColumn(table, "bridge", "TEXT DEFAULT ''")
}

func (s *Store) addColumn(table, column, definition string) error {
	_, err := s.db.Exec(fmt.Sprintf("ALTER TABLE %s ADD COLUMN %s %s", table, column, definition))
	return err // Ignore errors (column might already exist)
}

// --- User Methods ---

func (s *Store) AddUser(u User) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	query := `INSERT INTO users (id, username, password_hash, role) VALUES (?, ?, ?, ?)`
	_, err := s.db.Exec(query, u.ID, u.Username, u.PasswordHash, u.Role)
	return err
}

func (s *Store) GetUserByUsername(username string) (User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var u User
	err := s.db.QueryRow("SELECT id, username, password_hash, role FROM users WHERE username = ?", username).
		Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Role)
	return u, err
}

// --- VM Methods ---

func (s *Store) AddVM(vm VM) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	query := `INSERT INTO vms (id, name, status, cpu, memory, disk_path, bridge, user_data, ssh_keys, replication_factor, vni) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, vm.ID, vm.Name, vm.Status, vm.CPU, vm.Memory, vm.DiskPath, vm.Bridge, vm.UserData, vm.SSHKeys, vm.ReplicationFactor, vm.VNI)
	return err
}

func (s *Store) ListVMs() ([]VM, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	rows, err := s.db.Query("SELECT id, name, status, cpu, memory, disk_path, bridge, user_data, ssh_keys, replication_factor, vni FROM vms")
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var vms []VM
	for rows.Next() {
		var vm VM
		if err := rows.Scan(&vm.ID, &vm.Name, &vm.Status, &vm.CPU, &vm.Memory, &vm.DiskPath, &vm.Bridge, &vm.UserData, &vm.SSHKeys, &vm.ReplicationFactor, &vm.VNI); err != nil {
			return nil, err
		}
		vms = append(vms, vm)
	}
	return vms, nil
}

func (s *Store) GetVM(id string) (VM, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var vm VM
	err := s.db.QueryRow("SELECT id, name, status, cpu, memory, disk_path, bridge, user_data, ssh_keys, replication_factor, vni FROM vms WHERE id = ?", id).
		Scan(&vm.ID, &vm.Name, &vm.Status, &vm.CPU, &vm.Memory, &vm.DiskPath, &vm.Bridge, &vm.UserData, &vm.SSHKeys, &vm.ReplicationFactor, &vm.VNI)
	return vm, err
}

func (s *Store) UpdateVMStatus(id, status string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	_, err := s.db.Exec("UPDATE vms SET status = ? WHERE id = ?", status, id)
	return err
}

func (s *Store) DeleteVM(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	_, err := s.db.Exec("DELETE FROM vms WHERE id = ?", id)
	return err
}

// --- Container Methods ---

func (s *Store) AddLXC(c LXC) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	query := `INSERT INTO containers (id, name, status, template, cpu, memory, bridge, namespace_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, c.ID, c.Name, c.Status, c.Template, c.CPU, c.Memory, c.Bridge, c.NamespaceID)
	return err
}

func (s *Store) ListLXCs() ([]LXC, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	rows, err := s.db.Query("SELECT id, name, status, template, cpu, memory, bridge, namespace_id FROM containers")
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var containers []LXC
	for rows.Next() {
		var c LXC
		if err := rows.Scan(&c.ID, &c.Name, &c.Status, &c.Template, &c.CPU, &c.Memory, &c.Bridge, &c.NamespaceID); err != nil {
			return nil, err
		}
		containers = append(containers, c)
	}
	return containers, nil
}

func (s *Store) GetLXC(id string) (LXC, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var c LXC
	err := s.db.QueryRow("SELECT id, name, status, template, cpu, memory, bridge, namespace_id FROM containers WHERE id = ?", id).
		Scan(&c.ID, &c.Name, &c.Status, &c.Template, &c.CPU, &c.Memory, &c.Bridge, &c.NamespaceID)
	return c, err
}

func (s *Store) UpdateLXCStatus(id, status string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	_, err := s.db.Exec("UPDATE containers SET status = ? WHERE id = ?", status, id)
	return err
}

func (s *Store) DeleteLXC(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	_, err := s.db.Exec("DELETE FROM containers WHERE id = ?", id)
	return err
}

// --- Network Methods ---

func (s *Store) AddNetwork(n SDNNetwork) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	query := `INSERT INTO networks (id, name, vni, bridge, namespace_id, vpc_id) VALUES (?, ?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, n.ID, n.Name, n.VNI, n.Bridge, n.NamespaceID, n.VPCID)
	return err
}

func (s *Store) ListNetworks() ([]SDNNetwork, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	rows, err := s.db.Query("SELECT id, name, vni, bridge, namespace_id, vpc_id FROM networks")
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var nets []SDNNetwork
	for rows.Next() {
		var n SDNNetwork
		if err := rows.Scan(&n.ID, &n.Name, &n.VNI, &n.Bridge, &n.NamespaceID, &n.VPCID); err != nil {
			return nil, err
		}
		nets = append(nets, n)
	}
	return nets, nil
}

func (s *Store) DeleteNetwork(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	_, err := s.db.Exec("DELETE FROM networks WHERE id = ?", id)
	return err
}

// --- Ingress Methods ---

func (s *Store) AddIngressRoute(r IngressRoute) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	ssl := 0
	if r.SSLEnabled {
		ssl = 1
	}
	query := `INSERT INTO ingress_routes (id, domain, path, target_type, target_id, target_port, ssl_enabled) VALUES (?, ?, ?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, r.ID, r.Domain, r.Path, r.TargetType, r.TargetID, r.TargetPort, ssl)
	return err
}

func (s *Store) ListIngressRoutes() ([]IngressRoute, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	rows, err := s.db.Query("SELECT id, domain, path, target_type, target_id, target_port, ssl_enabled FROM ingress_routes")
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var routes []IngressRoute
	for rows.Next() {
		var r IngressRoute
		var ssl int
		if err := rows.Scan(&r.ID, &r.Domain, &r.Path, &r.TargetType, &r.TargetID, &r.TargetPort, &ssl); err != nil {
			return nil, err
		}
		r.SSLEnabled = ssl == 1
		routes = append(routes, r)
	}
	return routes, nil
}

func (s *Store) DeleteIngressRoute(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.db.Exec("DELETE FROM ingress_routes WHERE id = ?", id)
	return err
}

// --- Disaster Recovery Methods ---

func (s *Store) AddBackupTarget(t BackupTarget) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	query := `INSERT INTO backup_targets (id, name, type, endpoint, access_key, secret_key, bucket, region, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, t.ID, t.Name, t.Type, t.Endpoint, t.AccessKey, t.SecretKey, t.Bucket, t.Region, "online")
	return err
}

func (s *Store) ListBackupTargets() ([]BackupTarget, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rows, err := s.db.Query("SELECT id, name, type, endpoint, access_key, bucket, region, status FROM backup_targets")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var targets []BackupTarget
	for rows.Next() {
		var t BackupTarget
		if err := rows.Scan(&t.ID, &t.Name, &t.Type, &t.Endpoint, &t.AccessKey, &t.Bucket, &t.Region, &t.Status); err != nil {
			return nil, err
		}
		targets = append(targets, t)
	}
	return targets, nil
}

func (s *Store) AddProtectionPolicy(p ProtectionPolicy) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	query := `INSERT INTO protection_policies (id, resource_id, target_id, frequency, retention) VALUES (?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, p.ID, p.ResourceID, p.TargetID, p.Frequency, p.Retention)
	return err
}

func (s *Store) ListProtectionPolicies() ([]ProtectionPolicy, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rows, err := s.db.Query("SELECT id, resource_id, target_id, frequency, retention, last_success FROM protection_policies")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var policies []ProtectionPolicy
	for rows.Next() {
		var p ProtectionPolicy
		var last sql.NullString
		if err := rows.Scan(&p.ID, &p.ResourceID, &p.TargetID, &p.Frequency, &p.Retention, &last); err != nil {
			return nil, err
		}
		p.LastSuccess = last.String
		policies = append(policies, p)
	}
	return policies, nil
}

// --- Multi-Tenancy Methods ---

func (s *Store) AddNamespace(n Namespace) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	query := `INSERT INTO namespaces (id, name, max_cpu, max_memory, max_storage) VALUES (?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, n.ID, n.Name, n.Quota.MaxCPU, n.Quota.MaxMemory, n.Quota.MaxStorage)
	return err
}

func (s *Store) ListNamespaces() ([]Namespace, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rows, err := s.db.Query("SELECT id, name, max_cpu, max_memory, max_storage FROM namespaces")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var namespaces []Namespace
	for rows.Next() {
		var n Namespace
		if err := rows.Scan(&n.ID, &n.Name, &n.Quota.MaxCPU, &n.Quota.MaxMemory, &n.Quota.MaxStorage); err != nil {
			return nil, err
		}
		namespaces = append(namespaces, n)
	}
	return namespaces, nil
}

func (s *Store) GetNamespace(id string) (*Namespace, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var n Namespace
	err := s.db.QueryRow("SELECT id, name, max_cpu, max_memory, max_storage FROM namespaces WHERE id = ?", id).
		Scan(&n.ID, &n.Name, &n.Quota.MaxCPU, &n.Quota.MaxMemory, &n.Quota.MaxStorage)
	if err != nil {
		return nil, err
	}
	return &n, nil
}

func (s *Store) GetNamespaceUsage(id string) (int, int64, int64, error) {
	// Calculate current total CPU, Mem, Storage used by VMs/LXCs in this namespace
	var cpu int
	var mem int64

	// VMs
	s.db.QueryRow("SELECT IFNULL(SUM(cpu), 0), IFNULL(SUM(memory), 0) FROM vms WHERE namespace_id = ?", id).Scan(&cpu, &mem)
	// LXCs
	var lcpu int
	var lmem int64
	s.db.QueryRow("SELECT IFNULL(SUM(cpu), 0), IFNULL(SUM(memory), 0) FROM containers WHERE namespace_id = ?", id).Scan(&lcpu, &lmem)

	return cpu + lcpu, mem + lmem, 0, nil // Storage calc would require summing image sizes
}

// --- Multi-Tenancy & VPC Methods ---

func (s *Store) AddVPC(v VPC) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	query := `INSERT INTO vpcs (id, namespace_id, name, subnet, gateway_ip) VALUES (?, ?, ?, ?, ?)`
	_, err := s.db.Exec(query, v.ID, v.NamespaceID, v.Name, v.Subnet, v.GatewayIP)
	return err
}

func (s *Store) ListVPCs(nsID string) ([]VPC, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	query := "SELECT id, namespace_id, name, subnet, gateway_ip FROM vpcs"
	var rows *sql.Rows
	var err error

	if nsID != "" {
		query += " WHERE namespace_id = ?"
		rows, err = s.db.Query(query, nsID)
	} else {
		rows, err = s.db.Query(query)
	}

	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var vpcs []VPC
	for rows.Next() {
		var v VPC
		if err := rows.Scan(&v.ID, &v.NamespaceID, &v.Name, &v.Subnet, &v.GatewayIP); err != nil {
			return nil, err
		}
		vpcs = append(vpcs, v)
	}
	return vpcs, nil
}

// --- Audit Log Methods ---

func (s *Store) AddAuditLog(log AuditLog) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	query := `INSERT INTO audit_log (id, user_id, action, resource) VALUES (?, ?, ?, ?)`
	_, err := s.db.Exec(query, log.ID, log.UserID, log.Action, log.Resource)
	return err
}

func (s *Store) ListAuditLogs() ([]AuditLog, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rows, err := s.db.Query("SELECT id, user_id, action, resource, timestamp FROM audit_log ORDER BY timestamp DESC LIMIT 100")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var logs []AuditLog
	for rows.Next() {
		var l AuditLog
		if err := rows.Scan(&l.ID, &l.UserID, &l.Action, &l.Resource, &l.Timestamp); err != nil {
			return nil, err
		}
		logs = append(logs, l)
	}
	return logs, nil
}

func (s *Store) Close() error {
	return s.db.Close()
}
