# ==============================================================
#   Simple-Server - Windows Installer
#   PowerShell 5.1+ required. Run as Administrator.
#   Usage: powershell -ExecutionPolicy Bypass -File install.ps1
# ==============================================================

#Requires -RunAsAdministrator

param(
    [string]$InstallDir = "C:\simple-server",
    [int]$Port = 9090,
    [int]$GRPCPort = 50051,
    [int]$SysDaemonPort = 9091
)

$ErrorActionPreference = "Stop"

# ── Colours ──────────────────────────────────────────────────
function Info    { param($m) Write-Host "[INFO]  $m" -ForegroundColor Cyan }
function Success { param($m) Write-Host "[OK]    $m" -ForegroundColor Green }
function Warn    { param($m) Write-Host "[WARN]  $m" -ForegroundColor Yellow }
function Die     { param($m) Write-Host "[ERROR] $m" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "   Simple-Server - Windows Installer" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# ── Prerequisite check ───────────────────────────────────────
if (-not (Test-Path "go.mod")) {
    Die "Run this script from the Simple-Server source directory."
}

# ── Detect Architecture ───────────────────────────────────────
$arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
switch ($arch) {
    "X64"   { $GOARCH = "amd64";  $GOFILE = "go1.24.0.windows-amd64.msi" }
    "Arm64" { $GOARCH = "arm64";  $GOFILE = "go1.24.0.windows-arm64.msi" }
    default { Die "Unsupported architecture: $arch" }
}
Info "Architecture: $arch (GOARCH=$GOARCH)"

# ── Install winget packages ───────────────────────────────────
function Install-Winget-Pkg {
    param($id, $name)
    Info "Checking $name..."
    $installed = winget list --id $id 2>$null | Select-String $id
    if (-not $installed) {
        Info "Installing $name via winget..."
        winget install --id $id --silent --accept-source-agreements --accept-package-agreements
        Success "$name installed."
    } else {
        Success "$name already installed."
    }
}

# ── Install Go ────────────────────────────────────────────────
function Install-Go {
    if (Get-Command go -ErrorAction SilentlyContinue) {
        $v = go version
        Success "Go already installed: $v"
        return
    }
    Info "Downloading Go $GOFILE..."
    $goUrl = "https://go.dev/dl/$GOFILE"
    $tmpMsi = "$env:TEMP\$GOFILE"
    Invoke-WebRequest -Uri $goUrl -OutFile $tmpMsi -UseBasicParsing
    Info "Installing Go..."
    Start-Process msiexec.exe -ArgumentList "/i `"$tmpMsi`" /quiet /norestart" -Wait
    Remove-Item $tmpMsi -Force
    # Refresh PATH
    $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" +
                [System.Environment]::GetEnvironmentVariable("Path","User")
    Success "Go installed: $(go version)"
}

# ── Install Rust ──────────────────────────────────────────────
function Install-Rust {
    if (Get-Command cargo -ErrorAction SilentlyContinue) {
        $v = cargo --version
        Success "Rust already installed: $v"
        return
    }
    Info "Downloading rustup-init.exe..."
    $rustupUrl = "https://win.rustup.rs/x86_64"
    $rustupExe = "$env:TEMP\rustup-init.exe"
    Invoke-WebRequest -Uri $rustupUrl -OutFile $rustupExe -UseBasicParsing
    Info "Installing Rust (this may take a few minutes)..."
    Start-Process $rustupExe -ArgumentList "-y --no-modify-path" -Wait
    Remove-Item $rustupExe -Force
    $env:Path += ";$env:USERPROFILE\.cargo\bin"
    [System.Environment]::SetEnvironmentVariable(
        "Path",
        [System.Environment]::GetEnvironmentVariable("Path","User") + ";$env:USERPROFILE\.cargo\bin",
        "User"
    )
    Success "Rust installed: $(cargo --version)"
}

# ── Create Directory Structure ────────────────────────────────
function Setup-Dirs {
    Info "Setting up $InstallDir..."
    @("$InstallDir\bin", "$InstallDir\web", "$InstallDir\data", "$InstallDir\images",
      "$InstallDir\logs") | ForEach-Object {
        New-Item -ItemType Directory -Force -Path $_ | Out-Null
    }
    Success "Directories created."
}

# ── Build Go Server ───────────────────────────────────────────
function Build-Go {
    Info "Building Go orchestrator..."
    $env:CGO_ENABLED = "0"
    $env:GOOS        = "windows"
    $env:GOARCH      = $GOARCH
    go build -trimpath -ldflags="-s -w" -o "$InstallDir\bin\server.exe" .\cmd\server
    if ($LASTEXITCODE -ne 0) { Die "Go build failed." }
    Success "Go server built: $InstallDir\bin\server.exe"
}

# ── Build Rust Daemon ─────────────────────────────────────────
function Build-Rust {
    Info "Building Rust sys-daemon..."
    Push-Location cmd\sys-daemon
    cargo build --release 2>&1 | Select-Object -Last 5
    if ($LASTEXITCODE -ne 0) { Pop-Location; Die "Rust build failed." }
    Copy-Item "target\release\sys-daemon.exe" "$InstallDir\bin\sys-daemon.exe" -Force
    Pop-Location
    Success "Rust sys-daemon built: $InstallDir\bin\sys-daemon.exe"
}

# ── Deploy Web Assets ─────────────────────────────────────────
function Deploy-Web {
    Info "Deploying web UI..."
    Copy-Item "web\*" "$InstallDir\web\" -Recurse -Force
    Success "Web assets deployed."
}

# ── Write Config ──────────────────────────────────────────────
function Write-Config {
    $envFile = "$InstallDir\.env"
    if (Test-Path $envFile) {
        Warn ".env already exists — skipping to preserve existing secrets."
        return
    }
    Info "Writing environment config..."
    $secret = -join ((65..90) + (97..122) + (48..57) | Get-Random -Count 48 | ForEach-Object { [char]$_ })
    @"
PORT=$Port
DB_PATH=$InstallDir\data\simple-server.db
JWT_SECRET=$secret
GRPC_PORT=$GRPCPort
SYS_DAEMON_TCP=127.0.0.1:$SysDaemonPort
"@ | Set-Content -Encoding UTF8 $envFile
    Success "Config written to $envFile"
}

# ── Install Windows Services ──────────────────────────────────
function Install-Services {
    Info "Registering Windows Services..."

    # Check for NSSM; download if missing
    $nssm = "$InstallDir\bin\nssm.exe"
    if (-not (Test-Path $nssm)) {
        Info "Downloading NSSM (Non-Sucking Service Manager)..."
        $nssmZip = "$env:TEMP\nssm.zip"
        Invoke-WebRequest -Uri "https://nssm.cc/release/nssm-2.24.zip" -OutFile $nssmZip -UseBasicParsing
        Expand-Archive $nssmZip "$env:TEMP\nssm_extract" -Force
        $nssmBin = if ($GOARCH -eq "arm64") { "win32" } else { "win64" }
        Copy-Item "$env:TEMP\nssm_extract\nssm-2.24\$nssmBin\nssm.exe" $nssm -Force
        Remove-Item $nssmZip, "$env:TEMP\nssm_extract" -Recurse -Force
    }

    # Register sys-daemon
    & $nssm install "SimpleServer-SysDaemon" "$InstallDir\bin\sys-daemon.exe"
    & $nssm set "SimpleServer-SysDaemon" AppDirectory "$InstallDir"
    & $nssm set "SimpleServer-SysDaemon" AppStdout "$InstallDir\logs\sys-daemon.log"
    & $nssm set "SimpleServer-SysDaemon" AppStderr "$InstallDir\logs\sys-daemon-err.log"
    & $nssm set "SimpleServer-SysDaemon" Start SERVICE_AUTO_START

    # Register orchestrator
    & $nssm install "SimpleServer" "$InstallDir\bin\server.exe"
    & $nssm set "SimpleServer" AppDirectory "$InstallDir"
    & $nssm set "SimpleServer" AppEnvironmentExtra `
        "PORT=$Port" `
        "DB_PATH=$InstallDir\data\simple-server.db" `
        "SYS_DAEMON_TCP=127.0.0.1:$SysDaemonPort"
    & $nssm set "SimpleServer" AppStdout "$InstallDir\logs\server.log"
    & $nssm set "SimpleServer" AppStderr "$InstallDir\logs\server-err.log"
    & $nssm set "SimpleServer" Start SERVICE_AUTO_START
    & $nssm set "SimpleServer" AppExit Default Restart

    # Load JWT_SECRET from .env
    $envContent = Get-Content "$InstallDir\.env" | Where-Object { $_ -match "JWT_SECRET" }
    $jwtSecret  = $envContent -replace "JWT_SECRET=", ""
    & $nssm set "SimpleServer" AppEnvironmentExtra `
        "PORT=$Port" `
        "DB_PATH=$InstallDir\data\simple-server.db" `
        "JWT_SECRET=$jwtSecret" `
        "GRPC_PORT=$GRPCPort" `
        "SYS_DAEMON_TCP=127.0.0.1:$SysDaemonPort"

    Success "Windows services registered."
}

# ── Configure Windows Firewall ────────────────────────────────
function Configure-Firewall {
    Info "Adding Windows Firewall rules..."
    netsh advfirewall firewall add rule `
        name="Simple-Server Dashboard" protocol=TCP dir=in `
        localport=$Port action=allow | Out-Null
    netsh advfirewall firewall add rule `
        name="Simple-Server gRPC" protocol=TCP dir=in `
        localport=$GRPCPort action=allow | Out-Null
    Success "Firewall rules added (port $Port, $GRPCPort)."
}

# ── Start Services ────────────────────────────────────────────
function Start-SimpleServer {
    Info "Starting services..."
    $nssm = "$InstallDir\bin\nssm.exe"
    & $nssm start "SimpleServer-SysDaemon" | Out-Null
    Start-Sleep 1
    & $nssm start "SimpleServer" | Out-Null
    Success "Services started."
}

# ── Print Summary ─────────────────────────────────────────────
function Print-Summary {
    $localIP = (Get-NetIPAddress -AddressFamily IPv4 |
                Where-Object { $_.InterfaceAlias -notmatch "Loopback" } |
                Select-Object -First 1).IPAddress

    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "   Simple-Server Installation Complete!" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Dashboard:    http://${localIP}:$Port" -ForegroundColor Cyan
    Write-Host "  Credentials:  admin / admin  (change on first login)" -ForegroundColor Yellow
    Write-Host "  Install Dir:  $InstallDir" -ForegroundColor White
    Write-Host "  Logs:         $InstallDir\logs\" -ForegroundColor White
    Write-Host "  Services:     services.msc -> SimpleServer, SimpleServer-SysDaemon" -ForegroundColor White
    Write-Host ""
    Write-Host "  Manage with:" -ForegroundColor White
    Write-Host "    Start:  Start-Service SimpleServer" -ForegroundColor Cyan
    Write-Host "    Stop:   Stop-Service SimpleServer" -ForegroundColor Cyan
    Write-Host "    Logs:   Get-Content $InstallDir\logs\server.log -Wait" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Green
}

# ── Main ──────────────────────────────────────────────────────
Install-Go
Install-Rust
Setup-Dirs
Build-Go
Build-Rust
Deploy-Web
Write-Config
Install-Services
Configure-Firewall
Start-SimpleServer
Print-Summary
