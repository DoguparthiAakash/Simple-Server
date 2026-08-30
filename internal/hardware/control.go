package hardware

import (
	"fmt"
	"net"
	"runtime"
	"strings"
	"time"
)

/**
 * HardwareController
 *
 * Bridges the Go orchestrator to the Rust sys-daemon via Sockets.
 */

const SOCKET_PATH = "/tmp/ss-hw-control.sock"
const TCP_FALLBACK = "127.0.0.1:9091"

func connectDaemon() (net.Conn, error) {
	if runtime.GOOS == "windows" {
		return net.DialTimeout("tcp", TCP_FALLBACK, 2*time.Second)
	}
	return net.DialTimeout("unix", SOCKET_PATH, 2*time.Second)
}

func sendCommand(cmd string) (string, error) {
	conn, err := connectDaemon()
	if err != nil {
		return "", fmt.Errorf("failed to connect to sys-daemon: %w", err)
	}
	defer conn.Close()

	_, err = conn.Write([]byte(cmd))
	if err != nil {
		return "", fmt.Errorf("failed to send command: %w", err)
	}

	buf := make([]byte, 1024)
	conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err := conn.Read(buf)
	if err != nil {
		return "", fmt.Errorf("failed to read response: %w", err)
	}

	return strings.TrimSpace(string(buf[:n])), nil
}

func SetGovernor(governor string) error {
	resp, err := sendCommand(fmt.Sprintf("set_governor:%s", governor))
	if err != nil {
		return err
	}
	if resp != "OK" {
		return fmt.Errorf("sys-daemon returned error: %s", resp)
	}
	return nil
}

func GetTemperature() (string, error) {
	return sendCommand("GET_TEMP")
}

func GetCPUCycles() (string, error) {
	return sendCommand("GET_CYCLES")
}
