# VMware Workstation Network Setup Script
# Verifies VMnet8 (NAT) for SQL FCI Lab with Internet Access
# Equivalent to Hyper-V Nat.ps1
# Based on: NETWORK-DESIGN-DECISION.md (Production LAB configuration)

$ErrorActionPreference = "Stop"

# Configuration - Using VMnet8 (Built-in NAT)
$VMnetName = "VMnet8"  # VMnet8 = Default NAT network (internet access for VMs)
$VMnetType = "nat"

# VMware Installation Paths
$VMwareInstallPath = "C:\Program Files (x86)\VMware\VMware Workstation"
if (-not (Test-Path $VMwareInstallPath)) {
    $VMwareInstallPath = "C:\Program Files\VMware\VMware Workstation"
}
$vmnetcfg = "$VMwareInstallPath\vmnetcfg.exe"

Write-Host ""
Write-Host "=== VMware Workstation Network Setup ===" -ForegroundColor Cyan
Write-Host "Production-like FCI Lab Network Configuration" -ForegroundColor Gray
Write-Host ""

# Check if VMware Workstation is installed
if (-not (Test-Path $VMwareInstallPath)) {
    Write-Error "VMware Workstation not found!"
    Write-Host "Expected paths:" -ForegroundColor Yellow
    Write-Host "  - C:\Program Files (x86)\VMware\VMware Workstation"
    Write-Host "  - C:\Program Files\VMware\VMware Workstation"
    exit 1
}

Write-Host "VMware Workstation found: $VMwareInstallPath" -ForegroundColor Green

# Check if running as Administrator
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "This script must be run as Administrator!"
    Write-Host "Right-click PowerShell and select 'Run as Administrator'" -ForegroundColor Yellow
    exit 1
}

Write-Host ""
Write-Host "=== Network Architecture (Dedicated Cluster Heartbeat) ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Based on: Microsoft Best Practices for Failover Clustering" -ForegroundColor Gray
Write-Host ""
Write-Host "LAB (VMware Workstation):" -ForegroundColor Yellow
Write-Host "  - 2 vNIC per SQL node (VMXNET3)" -ForegroundColor White
Write-Host "  - NIC1: VMnet8 (192.168.48.0/24) - Management + iSCSI" -ForegroundColor White
Write-Host "  - NIC2: VMnet1 (10.0.0.0/24) - Cluster heartbeat ONLY (isolated)" -ForegroundColor White
Write-Host "  - NO NIC Teaming" -ForegroundColor White
Write-Host "  - Prevents routing conflicts and improves reliability" -ForegroundColor White
Write-Host ""

Write-Host "Why VMnet8 (NAT)?" -ForegroundColor Cyan
Write-Host "  - Built-in VMware network (no manual config needed)" -ForegroundColor Green
Write-Host "  - Internet access for VMs (SQL installer, Windows Update)" -ForegroundColor Green
Write-Host "  - NAT gateway provided by VMware" -ForegroundColor Green
Write-Host "  - SAME network for both NICs (like production single VLAN)" -ForegroundColor Green
Write-Host ""

# Verify VMnet8 exists (should be default)
$vmnetRegistry = "HKLM:\SOFTWARE\VMware, Inc.\VMnetLib\VMnetConfig"
$vmnet8Exists = $false
$vmnet8Subnet = ""

if (Test-Path $vmnetRegistry) {
    $vmnet8Path = "$vmnetRegistry\vmnet8"
    if (Test-Path $vmnet8Path) {
        $vmnet8Config = Get-ItemProperty -Path $vmnet8Path -ErrorAction SilentlyContinue
        if ($vmnet8Config) {
            $vmnet8Exists = $true
            $vmnet8Subnet = $vmnet8Config.Subnets
        }
    }
}

if ($vmnet8Exists) {
    Write-Host "VMnet8 Configuration:" -ForegroundColor Cyan
    Write-Host "  Status: Configured (default NAT network)" -ForegroundColor Green
    Write-Host "  Subnet: $vmnet8Subnet" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "WARNING: VMnet8 not found!" -ForegroundColor Yellow
    Write-Host "VMnet8 should exist by default after VMware Workstation installation." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Please verify VMware installation or configure VMnet8 manually:" -ForegroundColor Cyan
    Write-Host "  1. Open VMware Workstation"
    Write-Host "  2. Edit > Virtual Network Editor"
    Write-Host "  3. Ensure VMnet8 (NAT) exists"
    Write-Host ""

    if (Test-Path $vmnetcfg) {
        $response = Read-Host "Open Virtual Network Editor now? (Y/N)"
        if ($response -eq "Y" -or $response -eq "y") {
            Write-Host "Opening Virtual Network Editor..." -ForegroundColor Green
            Start-Process -FilePath $vmnetcfg -Verb RunAs
            Write-Host ""
            Write-Host "Verify VMnet8 configuration and return here." -ForegroundColor Yellow
            Read-Host "Press Enter when done"
        }
    }
}

Write-Host ""
Write-Host "=== IP Address Plan ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "NOTE: VMnet8 default subnet varies by installation." -ForegroundColor Yellow
Write-Host "Common defaults: 192.168.x.0/24 (e.g., 192.168.136.0/24)" -ForegroundColor Gray
Write-Host ""
Write-Host "We'll use static IPs within VMnet8 subnet:" -ForegroundColor White
Write-Host ""
Write-Host "VM          NIC1 (Primary)        NIC2 (Heartbeat)      Notes" -ForegroundColor Cyan
Write-Host "----------------------------------------------------------------------"
Write-Host "LAB-DC      192.168.x.10          N/A                   Domain Controller" -ForegroundColor White
Write-Host "SQLNODE1    192.168.x.11          10.0.0.11             FCI Node 1" -ForegroundColor White
Write-Host "            +GW +DNS              NO GW, NO DNS         (isolated heartbeat)" -ForegroundColor Gray
Write-Host "SQLNODE2    192.168.x.12          10.0.0.12             FCI Node 2" -ForegroundColor White
Write-Host "            +GW +DNS              NO GW, NO DNS         (isolated heartbeat)" -ForegroundColor Gray
Write-Host ""
Write-Host "Where 'x' = VMnet8 subnet third octet (check Virtual Network Editor)" -ForegroundColor Gray
Write-Host "Example: If VMnet8 is 192.168.136.0/24:" -ForegroundColor Gray
Write-Host "  NIC1: Use 192.168.136.10, .11, .12" -ForegroundColor Gray
Write-Host "  NIC2: Use 10.0.0.11, 10.0.0.12 (dedicated heartbeat subnet)" -ForegroundColor Gray
Write-Host ""

Write-Host "Gateway and DNS:" -ForegroundColor Cyan
Write-Host "  - Gateway: 192.168.x.2 (VMnet8 NAT gateway, auto-configured)" -ForegroundColor White
Write-Host "  - DNS: 192.168.x.10 (LAB-DC, after domain controller setup)" -ForegroundColor White
Write-Host "        or 8.8.8.8 (Google DNS, temporarily during setup)" -ForegroundColor White
Write-Host ""

Write-Host "=== Cluster Network Behavior ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Windows Failover Cluster will detect:" -ForegroundColor White
Write-Host "  - 2 network interfaces per node (NIC1 + NIC2)" -ForegroundColor Green
Write-Host "  - Network 1 (192.168.48.0/24): ClusterAndClient (3)" -ForegroundColor Green
Write-Host "    ^ Client connections + iSCSI traffic" -ForegroundColor Gray
Write-Host "  - Network 2 (10.0.0.0/24): ClusterOnly (1)" -ForegroundColor Green
Write-Host "    ^ Dedicated heartbeat traffic (isolated)" -ForegroundColor Gray
Write-Host "  - NO cluster validation warnings about network redundancy" -ForegroundColor Green
Write-Host ""
Write-Host "This follows Microsoft best practice!" -ForegroundColor Green
Write-Host "  - Separate subnet for cluster heartbeat" -ForegroundColor Gray
Write-Host "  - Prevents routing conflicts and split-brain scenarios" -ForegroundColor Gray
Write-Host "  - Improves cluster reliability" -ForegroundColor Gray
Write-Host ""

Write-Host "=== Next Steps ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "1. Verify VMnet8 subnet in Virtual Network Editor:" -ForegroundColor Yellow
if (Test-Path $vmnetcfg) {
    Write-Host "   Run: Start-Process '$vmnetcfg' -Verb RunAs" -ForegroundColor Cyan
} else {
    Write-Host "   VMware > Edit > Virtual Network Editor" -ForegroundColor Cyan
}
Write-Host ""
Write-Host "2. Note the VMnet8 subnet (e.g., 192.168.136.0/24)" -ForegroundColor Yellow
Write-Host ""
Write-Host "3. Update IP addresses in VMware-LabSetup.ps1 if needed" -ForegroundColor Yellow
Write-Host "   (Default IPs in script: 192.168.145.x - adjust to your VMnet8 subnet)" -ForegroundColor Gray
Write-Host ""
Write-Host "4. Run VM creation script:" -ForegroundColor Yellow
Write-Host "   .\VMware-LabSetup.ps1" -ForegroundColor Cyan
Write-Host ""

Write-Host "Network setup verification complete!" -ForegroundColor Green
Write-Host ""
