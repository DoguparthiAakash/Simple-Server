package config

import (
	"os"
	"strconv"
)

type Config struct {
	Port         string
	DBPath       string
	JWTSecret    []byte
	TLSCertPath  string
	TLSKeyPath   string
	GRPCPort     int
	ClusterMode  bool
	SysDaemonURL string
}

func LoadConfig() *Config {
	port := getEnv("PORT", "9090")
	dbPath := getEnv("DB_PATH", "simple-server.db")
	jwtSecret := []byte(getEnv("JWT_SECRET", "super-secret-default-key-change-in-prod"))
	tlsCertPath := getEnv("TLS_CERT_PATH", "server.crt")
	tlsKeyPath := getEnv("TLS_KEY_PATH", "server.key")
	grpcPort, _ := strconv.Atoi(getEnv("GRPC_PORT", "50051"))
	clusterMode := getEnv("CLUSTER_MODE", "false") == "true"
	sysDaemonURL := getEnv("SYS_DAEMON_URL", "http://127.0.0.1:9091") // Default internal port for rust sys-daemon

	return &Config{
		Port:         port,
		DBPath:       dbPath,
		JWTSecret:    jwtSecret,
		TLSCertPath:  tlsCertPath,
		TLSKeyPath:   tlsKeyPath,
		GRPCPort:     grpcPort,
		ClusterMode:  clusterMode,
		SysDaemonURL: sysDaemonURL,
	}
}

func getEnv(key, fallback string) string {
	if value, exists := os.LookupEnv(key); exists {
		return value
	}
	return fallback
}
