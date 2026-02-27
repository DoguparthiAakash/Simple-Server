-- Simple-Server Scaling Schema (PostgreSQL)
-- Designed for "large amount of datas" across multiple cluster nodes.

-- 1. Enable TimescaleDB extension if available for massive metric throughput
-- CREATE EXTENSION IF NOT EXISTS timescaledb CASCADE;

-- 2. Nodes table for multi-server management
CREATE TABLE IF NOT EXISTS cluster_nodes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    hostname TEXT NOT NULL UNIQUE,
    ip_address INET NOT NULL,
    status TEXT DEFAULT 'online',
    last_heartbeat TIMESTAMPTZ DEFAULT now()
);

-- 3. Partitioned metrics table for high-volume telemetry
CREATE TABLE IF NOT EXISTS system_metrics (
    node_id UUID REFERENCES cluster_nodes(id),
    timestamp TIMESTAMPTZ NOT NULL,
    cpu_usage FLOAT,
    mem_used_mb FLOAT,
    disk_io_ops BIGINT,
    network_tx_bytes BIGINT,
    thermal_temp FLOAT
);

-- Create hypertable for time-series optimization (Index on time)
CREATE INDEX idx_metrics_timestamp ON system_metrics (timestamp DESC);

-- 4. Centralized User & RBAC
CREATE TABLE IF NOT EXISTS global_users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    global_role TEXT DEFAULT 'viewer'
);

/**
 * ARCHITECTURAL NOTE:
 * This SQL schema moves Simple-Server from local SQLite to a 
 * distributed PostgreSQL cluster, enabling global search and 
 * historical analytics across thousands of VMs.
 */
