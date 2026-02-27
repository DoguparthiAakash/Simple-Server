import time
import random

# Simple-Server Storage Rebalancer (Python)
# 
# Analyzes cluster-wide disk utilization and IOPS to suggest
# data movement for optimal performance.

def analyze_storage_health():
    # Simulate fetching cluster-wide disk usage
    nodes = ["node-01", "node-02", "node-03"]
    storage_loads = {node: random.uniform(10, 95) for node in nodes}
    
    print(f"[REBALANCER] Current Storage Loads: {storage_loads}")
    
    # Identify hotspots
    hotspots = [node for node, load in storage_loads.items() if load > 85]
    available = [node for node, load in storage_loads.items() if load < 50]
    
    if hotspots and available:
        source = hotspots[0]
        destination = available[0]
        trigger_migration(source, destination)

def trigger_migration(source, dest):
    print(f"[REBALANCER] Critical imbalance detected! Moving blocks from {source} to {dest}")
    # In a real environment:
    # Trigger vSAN delta migration via Go API

def main():
    print("Simple-Server Storage Optimizer Starting...")
    while True:
        analyze_storage_health()
        time.sleep(30)

if __name__ == "__main__":
    main()
