package container

import (
	"fmt"
	"os"
	"os/exec"
	"pi-automation-starter/internal/store"
)

type LXCManager struct {
	db *store.Store
}

func NewLXCManager(db *store.Store) *LXCManager {
	return &LXCManager{db: db}
}

func (m *LXCManager) CreateContainer(c store.LXC) error {
	// lxc-create -n {name} -t {template}
	cmd := exec.Command("lxc-create", "-n", c.Name, "-t", c.Template)
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed to create lxc container: %w", err)
	}

	if c.Bridge != "" {
		cfgPath := fmt.Sprintf("/var/lib/lxc/%s/config", c.Name)
		f, err := os.OpenFile(cfgPath, os.O_APPEND|os.O_WRONLY, 0644)
		if err == nil {
			defer f.Close()
			cfg := fmt.Sprintf("\nlxc.net.0.type = veth\nlxc.net.0.link = %s\nlxc.net.0.flags = up\n", c.Bridge)
			f.WriteString(cfg)
		}
	}

	c.Status = "stopped"
	return m.db.AddLXC(c)
}

func (m *LXCManager) StartContainer(id string) error {
	c, err := m.db.GetLXC(id)
	if err != nil {
		return err
	}

	cmd := exec.Command("lxc-start", "-n", c.Name, "-d") // daemonize
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed to start lxc container: %w", err)
	}

	return m.db.UpdateLXCStatus(id, "running")
}

func (m *LXCManager) StopContainer(id string) error {
	c, err := m.db.GetLXC(id)
	if err != nil {
		return err
	}

	cmd := exec.Command("lxc-stop", "-n", c.Name)
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed to stop lxc container: %w", err)
	}

	return m.db.UpdateLXCStatus(id, "stopped")
}

func (m *LXCManager) DeleteContainer(id string) error {
	c, err := m.db.GetLXC(id)
	if err != nil {
		return err
	}

	_ = m.StopContainer(id) // stop it first safely

	cmd := exec.Command("lxc-destroy", "-n", c.Name)
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("failed to destroy lxc container: %w", err)
	}

	return m.db.DeleteLXC(id)
}

func (m *LXCManager) CloneContainer(sourceID, newID, newName string) error {
	sourceC, err := m.db.GetLXC(sourceID)
	if err != nil {
		return err
	}

	// lxc-copy -n {source} -N {new}
	cmd := exec.Command("lxc-copy", "-n", sourceC.Name, "-N", newName)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("failed to clone lxc container: %s", string(out))
	}

	newC := sourceC
	newC.ID = newID
	newC.Name = newName
	newC.Status = "stopped"

	return m.db.AddLXC(newC)
}
