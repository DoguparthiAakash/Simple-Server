// Package modstore implements the Simple-Server Module Store: a small,
// dependency-free catalog of optional system modules (services, daemons,
// utilities) that can be listed, installed, inspected and removed from the
// web interface or the REST API.
//
// Design goals (Raspberry Pi Zero 2 W, 512 MB RAM):
//   - no external Go dependencies, no database: the catalog is a JSON file,
//     module state is queried on demand with short shell scripts;
//   - every module ships three idempotent POSIX scripts:
//     install.sh, remove.sh, status.sh (exit 0 = installed, 1 = absent).
package modstore

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Module is one entry of the catalog.
type Module struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"`
}

// Status reports whether a module is currently installed.
type Status struct {
	Module    string `json:"module"`
	Installed bool   `json:"installed"`
	Output    string `json:"output,omitempty"`
}

// Store manages the catalog and the module scripts.
type Store struct {
	baseDir string
	mu      sync.Mutex // serialises install/remove: the Pi has one slow SD card
}

// New returns a Store rooted at $SIMPLE_SERVER_BASE_DIR (default
// /etc/simple-server). When that directory has no catalog.json, it falls
// back to the repository-local ./modstore directory so the server can run
// straight from a checkout during development.
func New() *Store {
	dir := os.Getenv("SIMPLE_SERVER_BASE_DIR")
	if dir == "" {
		dir = "/etc/simple-server"
	}
	if _, err := os.Stat(filepath.Join(dir, "catalog.json")); err == nil {
		return &Store{baseDir: dir}
	}
	if wd, err := os.Getwd(); err == nil {
		local := filepath.Join(wd, "modstore")
		if _, err := os.Stat(filepath.Join(local, "catalog.json")); err == nil {
			return &Store{baseDir: local}
		}
	}
	return &Store{baseDir: dir}
}

func (s *Store) catalogPath() string       { return filepath.Join(s.baseDir, "catalog.json") }
func (s *Store) moduleDir(n string) string { return filepath.Join(s.baseDir, "modules", n) }

// List returns every module in the catalog.
func (s *Store) List() ([]Module, error) {
	data, err := os.ReadFile(s.catalogPath())
	if err != nil {
		return nil, fmt.Errorf("read catalog: %w", err)
	}
	var cat struct {
		Modules []Module `json:"modules"`
	}
	if err := json.Unmarshal(data, &cat); err != nil {
		return nil, fmt.Errorf("parse catalog: %w", err)
	}
	return cat.Modules, nil
}

func (s *Store) validate(name string) (string, error) {
	if name == "" || strings.ContainsAny(name, "/\\ \x00") || strings.HasPrefix(name, ".") {
		return "", fmt.Errorf("invalid module name %q", name)
	}
	dir := s.moduleDir(name)
	if _, err := os.Stat(filepath.Join(dir, "install.sh")); err != nil {
		return "", fmt.Errorf("unknown module %q", name)
	}
	return dir, nil
}

// runScript executes one of the module scripts and returns combined output.
func (s *Store) runScript(name, script string) (string, bool, error) {
	dir, err := s.validate(name)
	if err != nil {
		return "", false, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", filepath.Join(dir, script))
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err == nil, nil
}

// Install runs install.sh for the module.
func (s *Store) Install(name string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out, ok, _ := s.runScript(name, "install.sh")
	if !ok {
		return out, fmt.Errorf("install of %q failed", name)
	}
	return out, nil
}

// Remove runs remove.sh for the module.
func (s *Store) Remove(name string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out, ok, _ := s.runScript(name, "remove.sh")
	if !ok {
		return out, fmt.Errorf("remove of %q failed", name)
	}
	return out, nil
}

// Status runs status.sh (exit 0 = installed) for one module, or for every
// module in the catalog when name is empty.
func (s *Store) Status(name string) ([]Status, error) {
	names := []string{name}
	if name == "" {
		mods, err := s.List()
		if err != nil {
			return nil, err
		}
		names = names[:0]
		for _, m := range mods {
			names = append(names, m.Name)
		}
	}
	res := make([]Status, 0, len(names))
	for _, n := range names {
		st := Status{Module: n}
		out, ok, _ := s.runScript(n, "status.sh")
		st.Installed = ok
		st.Output = out
		res = append(res, st)
	}
	return res, nil
}
