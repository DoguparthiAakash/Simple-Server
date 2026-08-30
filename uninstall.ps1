# ==============================================================
#   Simple-Server - Windows Uninstaller
#   Run as Administrator.
#   Usage: powershell -ExecutionPolicy Bypass -File uninstall.ps1
# ==============================================================

#Requires -RunAsAdministrator

param(
    [string]$InstallDir = "C:\simple-server"
)

function Info { param($m) Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Done { param($m) Write-Host "[OK]   $m" -ForegroundColor Green }

$nssm = "$InstallDir\bin\nssm.exe"

Info "Stopping and removing Windows services..."
if (Test-Path $nssm) {
    & $nssm stop "SimpleServer"       | Out-Null
    & $nssm stop "SimpleServer-SysDaemon" | Out-Null
    & $nssm remove "SimpleServer"         confirm | Out-Null
    & $nssm remove "SimpleServer-SysDaemon" confirm | Out-Null
    Done "Services removed."
}

Info "Removing firewall rules..."
netsh advfirewall firewall delete rule name="Simple-Server Dashboard" | Out-Null
netsh advfirewall firewall delete rule name="Simple-Server gRPC"      | Out-Null
Done "Firewall rules removed."

Info "Removing installation directory $InstallDir..."
if (Test-Path $InstallDir) {
    Remove-Item -Recurse -Force $InstallDir
    Done "$InstallDir removed."
}

Write-Host ""
Write-Host "Simple-Server has been uninstalled." -ForegroundColor Green
