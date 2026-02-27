package virt

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"pi-automation-starter/internal/store"
)

/**
 * CloudInitGenerator
 *
 * Generates "NoCloud" datasource ISOs for automated VM provisioning.
 * Requirement: genisoimage or mkisofs installed on host.
 */

func GenerateCloudInitISO(vm store.VM, tempDir string) (string, error) {
	configDir := filepath.Join(tempDir, "cloud-init-"+vm.ID)
	if err := os.MkdirAll(configDir, 0755); err != nil {
		return "", err
	}
	defer os.RemoveAll(configDir)

	// 1. meta-data
	metaData := fmt.Sprintf("instance-id: %s\nlocal-hostname: %s\n", vm.ID, vm.Name)
	if err := os.WriteFile(filepath.Join(configDir, "meta-data"), []byte(metaData), 0644); err != nil {
		return "", err
	}

	// 2. user-data
	userData := "#cloud-config\n"
	if vm.SSHKeys != "" {
		userData += "ssh_authorized_keys:\n"
		userData += fmt.Sprintf("  - %s\n", vm.SSHKeys)
	}
	if vm.UserData != "" {
		userData += vm.UserData + "\n"
	} else {
		userData += "package_update: true\n"
	}

	if err := os.WriteFile(filepath.Join(configDir, "user-data"), []byte(userData), 0644); err != nil {
		return "", err
	}

	// 3. Generate ISO
	isoPath := filepath.Join(filepath.Dir(vm.DiskPath), vm.ID+"-cinit.iso")
	
	// Use genisoimage (common on Debian) or mkisofs
	cmd := exec.Command("genisoimage", "-output", isoPath, "-volid", "cidata", "-joliet", "-rock", configDir)
	if out, err := cmd.CombinedOutput(); err != nil {
		// Try mkisofs as fallback
		cmdFallback := exec.Command("mkisofs", "-output", isoPath, "-volid", "cidata", "-joliet", "-rock", configDir)
		if outFallback, errFallback := cmdFallback.CombinedOutput(); errFallback != nil {
			return "", fmt.Errorf("failed to generate cloud-init iso (genisoimage/mkisofs missing?): %s", string(outFallback))
		}
	}

	return isoPath, nil
}
