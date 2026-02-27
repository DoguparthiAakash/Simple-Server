import pandas as pd
import json
import os
import sys

def analyze_metrics(metrics_file):
    """
    Analyzes historical VM/System metrics stored in JSON lines.
    Calculates average CPU usage, RAM utilization peaks, and trends.
    """
    if not os.path.exists(metrics_file):
        print(f"Error: {metrics_file} not found.")
        return

    # Load JSONL data
    with open(metrics_file, 'r') as f:
        data = [json.loads(line) for line in f]
    
    df = pd.DataFrame(data)
    
    if df.empty:
        print("No metrics data to analyze.")
        return

    # Basic Statistics
    print("\n--- Hardware Analytics Report ---")
    print(f"Total Samples Analyzed: {len(df)}")
    
    if 'cpu_usage' in df.columns:
        print(f"Avg CPU Usage: {df['cpu_usage'].mean():.2f}%")
        print(f"Max CPU Spike: {df['cpu_usage'].max():.2f}%")
        
    if 'mem_usage' in df.columns:
        print(f"Avg Memory Load: {df['mem_usage'].mean():.2f}%")
        
    # Moving Average (Smoothing jitter)
    if 'cpu_usage' in df.columns:
        df['cpu_smooth'] = df['cpu_usage'].rolling(window=5).mean()
        print("Trend analysis (MA5) completed.")

    print("---------------------------------\n")

if __name__ == "__main__":
    # Sample usage: python performance.py path/to/metrics.jsonl
    path = "metrics.jsonl" if len(sys.argv) < 2 else sys.argv[1]
    analyze_metrics(path)
