use std::fs;
use std::io::{Read, Write};
use std::thread;
use std::time::Duration;

#[cfg(unix)]
use std::os::unix::net::{UnixListener, UnixStream};

#[cfg(not(unix))]
use std::net::{TcpListener, TcpStream};

const UNIX_SOCKET_PATH: &str = "/tmp/ss-hw-control.sock";
const TCP_FALLBACK_PORT: u16 = 9091;

/// Deep hardware access using inline assembly
fn read_cpu_cycles() -> u64 {
    let mut cycles: u64 = 0;
    
    // RDTSC reads the Time Stamp Counter (TSC) on x86/x86_64
    #[cfg(any(target_arch = "x86", target_arch = "x86_64"))]
    unsafe {
        std::arch::asm!(
            "rdtsc",
            "shl rdx, 32",
            "or rax, rdx",
            out("rax") cycles,
            out("rdx") _,
        );
    }
    cycles
}

fn get_cpu_temperature() -> f32 {
    #[cfg(unix)]
    {
        if let Ok(temp_str) = fs::read_to_string("/sys/class/thermal/thermal_zone0/temp") {
            if let Ok(temp) = temp_str.trim().parse::<f32>() {
                return temp / 1000.0;
            }
        }
    }
    // Mock value for non-Linux or if file doesn't exist
    45.5
}

fn handle_client(mut stream: impl Read + Write) {
    let mut buffer = [0; 1024];
    if let Ok(bytes_read) = stream.read(&mut buffer) {
        if bytes_read == 0 {
            return;
        }
        let command = String::from_utf8_lossy(&buffer[..bytes_read]);
        let cmd = command.trim();
        println!("Received command: {}", cmd);
        
        let mut response = String::new();
        
        if cmd == "GET_TEMP" {
            response = format!("{}\n", get_cpu_temperature());
        } else if cmd == "GET_CYCLES" {
            response = format!("{}\n", read_cpu_cycles());
        } else {
            response = "UNKNOWN_CMD\n".to_string();
        }
        
        let _ = stream.write_all(response.as_bytes());
    }
}

#[cfg(unix)]
fn start_server() {
    let _ = fs::remove_file(UNIX_SOCKET_PATH);
    let listener = UnixListener::bind(UNIX_SOCKET_PATH).expect("Failed to bind to Unix socket");
    println!("sys-daemon listening on {}", UNIX_SOCKET_PATH);
    
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                thread::spawn(|| handle_client(stream));
            }
            Err(e) => eprintln!("Connection failed: {}", e),
        }
    }
}

#[cfg(not(unix))]
fn start_server() {
    let addr = format!("127.0.0.1:{}", TCP_FALLBACK_PORT);
    let listener = TcpListener::bind(&addr).expect("Failed to bind TCP fallback server");
    println!("sys-daemon listening on {} (TCP Fallback)", addr);
    
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                thread::spawn(|| handle_client(stream));
            }
            Err(e) => eprintln!("Connection failed: {}", e),
        }
    }
}

fn main() {
    println!("Starting sys-daemon (Rust) with Deep Hardware Control...");
    
    thread::spawn(|| {
        loop {
            // Background telemetry gathering could happen here
            thread::sleep(Duration::from_secs(10));
        }
    });

    start_server();
}
