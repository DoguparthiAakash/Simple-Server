import time
import json
import random

# Simple-Server Cluster Watchdog (Python)
# 
# Performs proactive health monitoring and anomaly detection.
# Communicates with the Go orchestrator via gRPC.


def analyze_telemetry():
    # Simulate reading local hardware telemetry
    cpu_load = random.uniform(20, 95)
    mem_pressure = random.uniform(10, 80)
    
    # Anomaly Detection Logic
    if cpu_load > 90:
        report_alert("CRITICAL", f"CPU Load Anomaly Detected: {cpu_load}%", "CPU")
    elif mem_pressure > 85:
        report_alert("WARNING", f"Predicting Memory Exhaustion: {mem_pressure}%", "MEMORY")

def report_alert(level, message, component):
    print(f"[WATCHDOG] Alerting Orchestrator: {level} - {message} ({component})")
    # In a real environment:
    # client = health_pb2_grpc.WatchdogStub(channel)
    # client.ReportAlert(health_pb2.AlertRequest(node_id="node-01", level=level, ...))

def main():
    print("Simple-Server Watchdog (Python) Starting...")
    while True:
        analyze_telemetry()
        time.sleep(10)

if __name__ == "__main__":
    main()
