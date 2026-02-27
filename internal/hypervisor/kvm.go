package hypervisor

import (
	"bytes"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"pi-automation-starter/internal/store"
	"pi-automation-starter/internal/virt"
	"strings"
	"sync"
)

type VMProcess struct {
	Cmd     *exec.Cmd
	VncPort int
}

type KVMManager struct {
	db      *store.Store
	mu      sync.Mutex
	running map[string]*VMProcess
	nextVnc int
}

func NewKVMManager(db *store.Store) *KVMManager {
	return &KVMManager{
		db:      db,
		running: make(map[string]*VMProcess),
		nextVnc: 0,
	}
}

func (m *KVMManager) StartVM(id string) error {
	return m.StartVMInternal(id, 0)
}

func (m *KVMManager) StartVMInternal(id string, incomingPort int) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	if _, ok := m.running[id]; ok {
		return fmt.Errorf("VM %s is already running", id)
	}

	vm, err := m.db.GetVM(id)
	if err != nil {
		return fmt.Errorf("could not find VM: %w", err)
	}

	vncDisplay := m.nextVnc
	m.nextVnc = (m.nextVnc + 1) % 100
	vncPort := 5900 + vncDisplay

	// Basic QEMU start command
	args := []string{
		"-enable-kvm",
		"-m", fmt.Sprintf("%d", vm.Memory),
		"-smp", fmt.Sprintf("%d", vm.CPU),
		"-drive", fmt.Sprintf("file=%s,format=qcow2,if=virtio", vm.DiskPath),
		"-vnc", fmt.Sprintf("127.0.0.1:%d", vncDisplay),
		"-qmp", fmt.Sprintf("unix:/tmp/vm-%s.qmp,server,nowait", id),
		"-daemonize",
	}

	if incomingPort > 0 {
		args = append(args, "-incoming", fmt.Sprintf("tcp:0.0.0.0:%d", incomingPort))
	}

	// Cloud-init integration
	if vm.UserData != "" || vm.SSHKeys != "" {
		isoPath, err := virt.GenerateCloudInitISO(vm, os.TempDir())
		if err == nil {
			args = append(args, "-drive", fmt.Sprintf("file=%s,format=raw,if=virtio,readonly=on", isoPath))
		}
	}

	tapName := ""
	bridgeToUse := vm.Bridge
	if vm.VNI > 0 {
		// Logic: SDN VNI takes precedence. Find the bridge associated with this VNI.
		nets, _ := m.db.ListNetworks()
		for _, n := range nets {
			if n.VNI == vm.VNI {
				bridgeToUse = n.Bridge
				break
			}
		}
	}

	if bridgeToUse != "" {
		// Create a dynamic TAP interface and attach it to the virtual switch
		tapName = fmt.Sprintf("vmtap-%s", vm.ID[:6]) // Simple unique name
		exec.Command("ip", "tuntap", "add", "dev", tapName, "mode", "tap").Run()
		exec.Command("ip", "link", "set", "dev", tapName, "up").Run()
		exec.Command("ip", "link", "set", "dev", tapName, "master", bridgeToUse).Run()

		args = append(args, "-netdev", fmt.Sprintf("tap,id=net0,ifname=%s,script=no,downscript=no", tapName))
		args = append(args, "-device", "virtio-net-pci,netdev=net0")
	} else {
		// Fallback to basic user networking NAT
		args = append(args, "-net", "nic,model=virtio")
		args = append(args, "-net", "user")
	}

	cmd := exec.Command("qemu-system-x86_64", args...)
	if err := cmd.Start(); err != nil {
		if tapName != "" {
			exec.Command("ip", "link", "delete", tapName).Run()
		}
		return fmt.Errorf("failed to start qemu: %w", err)
	}

	m.running[id] = &VMProcess{
		Cmd:     cmd,
		VncPort: vncPort,
	}
	_ = m.db.UpdateVMStatus(id, "running")
	return nil
}

func (m *KVMManager) GetVNCPort(id string) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if proc, ok := m.running[id]; ok {
		return proc.VncPort, nil
	}
	return 0, fmt.Errorf("VM not running")
}

func (m *KVMManager) StopVM(id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	proc, ok := m.running[id]
	if !ok {
		return fmt.Errorf("VM %s is not running managed by us", id)
	}

	// This is a brutal kill for simplicity. A robust system uses QMP or sends ACPI shutdown.
	if proc.Cmd != nil && proc.Cmd.Process != nil {
		_ = proc.Cmd.Process.Kill()
	}

	delete(m.running, id)
	_ = m.db.UpdateVMStatus(id, "stopped")
	return nil
}

func (m *KVMManager) CreateVM(vm store.VM) error {
	// For MVP, we assume the disk image (qcow2/iso) exists or is provided externally.
	vm.Status = "stopped"
	return m.db.AddVM(vm)
}

func (m *KVMManager) DeleteVM(id string) error {
	_ = m.StopVM(id) // stop if running
	return m.db.DeleteVM(id)
}

// Snapshot Management

func (m *KVMManager) ListSnapshots(id string) ([]string, error) {
	vm, err := m.db.GetVM(id)
	if err != nil {
		return nil, err
	}

	// qemu-img info output has a 'Snapshot list:' section
	cmd := exec.Command("qemu-img", "snapshot", "-l", vm.DiskPath)
	output, err := cmd.CombinedOutput()
	if err != nil {
		return nil, fmt.Errorf("failed to list snapshots: %w", err)
	}

	lines := strings.Split(string(output), "\n")
	var snapshots []string
	foundList := false
	for _, line := range lines {
		if strings.Contains(line, "ID") && strings.Contains(line, "TAG") {
			foundList = true
			continue
		}
		if foundList && strings.TrimSpace(line) != "" {
			parts := strings.Fields(line)
			if len(parts) >= 2 {
				// TAG is typically the second or third field depending on if VM state is saved
				// In our offline mode, it's roughly the second field.
				// Format: ID TAG VM-SIZE DATE VM-CLOCK
				snapshots = append(snapshots, parts[1]) 
			}
		}
	}
	return snapshots, nil
}

func (m *KVMManager) CreateSnapshot(id, name string) error {
	m.mu.Lock()
	if _, running := m.running[id]; running {
		m.mu.Unlock()
		return fmt.Errorf("cannot snapshot a running VM (offline mode only)")
	}
	m.mu.Unlock()

	vm, err := m.db.GetVM(id)
	if err != nil {
		return err
	}

	cmd := exec.Command("qemu-img", "snapshot", "-c", name, vm.DiskPath)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("snapshot failed: %s", string(out))
	}
	return nil
}

func (m *KVMManager) RevertSnapshot(id, name string) error {
	m.mu.Lock()
	if _, running := m.running[id]; running {
		m.mu.Unlock()
		return fmt.Errorf("cannot revert snapshot on a running VM")
	}
	m.mu.Unlock()

	vm, err := m.db.GetVM(id)
	if err != nil {
		return err
	}

	cmd := exec.Command("qemu-img", "snapshot", "-a", name, vm.DiskPath)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("revert failed: %s", string(out))
	}
	return nil
}

func (m *KVMManager) DeleteSnapshot(id, name string) error {
	vm, err := m.db.GetVM(id)
	if err != nil {
		return err
	}

	cmd := exec.Command("qemu-img", "snapshot", "-d", name, vm.DiskPath)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("delete snapshot failed: %s", string(out))
	}
	return nil
}

func (m *KVMManager) CloneVM(sourceID, newID, newName string) error {
	sourceVM, err := m.db.GetVM(sourceID)
	if err != nil {
		return err
	}

	// For linked clones, the new disk is shallow and references the source as a backing file
	ext := filepath.Ext(sourceVM.DiskPath)
	newDiskPath := filepath.Join(filepath.Dir(sourceVM.DiskPath), newID+ext)

	cmd := exec.Command("qemu-img", "create", "-f", "qcow2", "-b", sourceVM.DiskPath, "-F", "qcow2", newDiskPath)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("failed to create linked clone disk: %s", string(out))
	}

	newVM := sourceVM
	newVM.ID = newID
	newVM.Name = newName
	newVM.DiskPath = newDiskPath
	newVM.Status = "stopped"

	return m.db.AddVM(newVM)
}

func (m *KVMManager) MigrateVM(id string, targetIP string, targetPort int) error {
	// 1. Connect to QMP
	socketPath := fmt.Sprintf("/tmp/vm-%s.qmp", id)
	conn, err := net.Dial("unix", socketPath)
	if err != nil {
		return fmt.Errorf("failed to connect to QMP: %w", err)
	}
	defer conn.Close()

	// 2. QEMU requires initial handshake
	buf := make([]byte, 1024)
	conn.Read(buf)
	conn.Write([]byte(`{"execute":"qmp_capabilities"}`))
	conn.Read(buf)

	// 3. Issue migrate command
	cmd := fmt.Sprintf(`{"execute":"migrate", "arguments":{"uri":"tcp:%s:%d"}}`, targetIP, targetPort)
	conn.Write([]byte(cmd))
	conn.Read(buf) // Migration started

	// Note: In a production system we should poll 'query-migrate' until status is completed
	return nil
}

