package hardware

import (
	"fmt"
	"net"
	"time"
)

/**
 * HardwareController
 *
 * Bridges the Go orchestrator to the C++ hw-daemon via Unix Sockets.
 */

const SOCKET_PATH = "/tmp/ss-hw-control.sock"

func SetGovernor(governor string) error {
	conn, err := net.DialTimeout("unix", SOCKET_PATH, 2*time.Second)
	if err != nil {
		return fmt.Errorf("failed to connect to hw-daemon: %w", err)
	}
	defer conn.Close()

	msg := fmt.Sprintf("set_governor:%s", governor)
	_, err = conn.Write([]byte(msg))
	if err != nil {
		return fmt.Errorf("failed to send command: %w", err)
	}

	buf := make([]byte, 2)
	conn.SetReadDeadline(time.Now().Add(1 * time.Second))
	_, err = conn.Read(buf)
	if err != nil {
		return fmt.Errorf("failed to read response: %w", err)
	}

	if string(buf) != "OK" {
		return fmt.Errorf("hw-daemon returned error: %s", string(buf))
	}

	return nil
}
