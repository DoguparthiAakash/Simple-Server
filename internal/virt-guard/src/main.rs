use serde::{Deserialize, Serialize};
use std::io::{self, BufRead};

#[derive(Serialize, Deserialize, Debug)]
struct VMConfig {
    name: String,
    cpu: i32,
    memory: i32,
    disk_path: String,
}

/**
 * Virt-Guard (Rust)
 * 
 * Provides memory-safe validation for hypervisor configurations.
 * Prevents buffer overflows and ensures strict resource bounds
 * before anything is passed to the underlying KVM/QEMU layers.
 */

impl VMConfig {
    fn validate(&self) -> Result<(), String> {
        // Strict boundary checks
        if self.name.len() > 64 {
            return Err("VM name too long (max 64 chars)".to_string());
        }
        if self.cpu < 1 || self.cpu > 128 {
            return Err("CPU cores must be between 1 and 128".to_string());
        }
        if self.memory < 128 || self.memory > 1024 * 512 {
            return Err("Memory must be between 128MB and 512GB".to_string());
        }
        if self.disk_path.contains("..") || self.disk_path.contains(';') {
            return Err("Invalid characters in disk path (security risk)".to_string());
        }
        Ok(())
    }
}

fn main() {
    let stdin = io::stdin();
    for line in stdin.lock().lines() {
        let raw = match line {
            Ok(l) => l,
            Err(_) => break,
        };

        if raw.trim().is_empty() { continue; }

        let result = match serde_json::from_str::<VMConfig>(&raw) {
            Ok(config) => {
                match config.validate() {
                    Ok(_) => "{\"status\":\"ok\"}".to_string(),
                    Err(e) => format!("{{\"status\":\"error\", \"message\":\"{}\"}}", e),
                }
            },
            Err(_) => "{\"status\":\"error\", \"message\":\"Invalid JSON structure\"}".to_string(),
        };

        println!("{}", result);
    }
}
