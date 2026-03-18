<#
.SYNOPSIS
    First boot configuration for FCI cluster nodes.

.DESCRIPTION
    Configures a fresh Windows Server installation for SQL FCI deployment:
    - Sets computer name (hostname)
    - Configures static IP address
    - Sets DNS servers
    - Sets default gateway
    - Prepares for domain join

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - Fresh Windows Server installation
    - Local Administrator rights
    - Network connectivity

    Run this on EACH node (Node1 and Node2)
    This is the FIRST script to run on a clean server
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL FCI Node - First Boot Configuration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config - automatic hierarchical merge (root + local)
$Config = Get-Config

$Node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
$Node1IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1IP"
$Node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"
$Node2IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2IP"

Write-Host "[INFO] Available nodes from config:" -ForegroundColor Cyan
Write-Host "  1 - $Node1 ($Node1IP)" -ForegroundColor White
Write-Host "  2 - $Node2 ($Node2IP)" -ForegroundColor White
Write-Host ""

$choice = Read-Host "Select node number (1 or 2)"

$nodeConfig = switch ($choice) {
    "1" { @{
        Name = $Node1
        IP = $Node1IP
    }}
    "2" { @{
        Name = $Node2
        IP = $Node2IP
    }}
    default {
        Write-Host "[ERROR] Invalid choice: $choice" -ForegroundColor Red
        Write-Host "[INFO] Valid choices: 1 or 2" -ForegroundColor Yellow
        exit 1
    }
}

$NodeName = $nodeConfig.Name
$IPAddress = $nodeConfig.IP
$Gateway = Get-ConfigValue -Config $Config -Section "Network" -Key "Gateway"
$DNS = Get-ConfigValue -Config $Config -Section "Network" -Key "DNS"
$SubnetMask = Get-ConfigValue -Config $Config -Section "Network" -Key "SubnetMask"

# NIC2 configuration (redundancy, no gateway/DNS)
$NIC2IP = switch ($choice) {
    "1" { Get-ConfigValue -Config $Config -Section "Network" -Key "Node1NIC2IP" }
    "2" { Get-ConfigValue -Config $Config -Section "Network" -Key "Node2NIC2IP" }
}

# Calculate prefix length from subnet mask (e.g., 255.255.255.0 = /24)
$PrefixLength = switch ($SubnetMask) {
    "255.255.255.0" { 24 }
    "255.255.240.0" { 20 }
    "255.255.0.0" { 16 }
    "255.0.0.0" { 8 }
    default { 24 }
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Configuration Summary" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "[NODE CONFIGURATION]:" -ForegroundColor Cyan
Write-Host "  Computer Name: $NodeName" -ForegroundColor White
Write-Host ""
Write-Host "[NETWORK CONFIGURATION - NIC1 (Primary)]:" -ForegroundColor Cyan
Write-Host "  IP Address:    $IPAddress/$PrefixLength" -ForegroundColor White
Write-Host "  Gateway:       $Gateway" -ForegroundColor White
Write-Host "  DNS Server:    $DNS" -ForegroundColor White
Write-Host ""
Write-Host "[NETWORK CONFIGURATION - NIC2 (Redundant)]:" -ForegroundColor Cyan
Write-Host "  IP Address:    $NIC2IP/$PrefixLength" -ForegroundColor White
Write-Host "  Gateway:       NONE (only on NIC1!)" -ForegroundColor Yellow
Write-Host "  DNS Server:    NONE (only on NIC1!)" -ForegroundColor Yellow
Write-Host ""

$confirm = Read-Host "Proceed with configuration? (Type 'YES' to continue)"
if ($confirm -ne 'YES') {
    Write-Host "[INFO] Configuration cancelled" -ForegroundColor Yellow
    exit 0
}

# ============================================================================
# STEP 1: Rename Computer
# ============================================================================
Write-Host "`n[STEP 1] Renaming computer to: $NodeName" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$currentName = $env:COMPUTERNAME
Write-Host "[INFO] Current name: $currentName" -ForegroundColor Cyan

if ($currentName -eq $NodeName) {
    Write-Host "[OK] Computer name already set to: $NodeName" -ForegroundColor Green
} else {
    try {
        Rename-Computer -NewName $NodeName -Force -ErrorAction Stop
        Write-Host "[OK] Computer renamed to: $NodeName" -ForegroundColor Green
    } catch {
        Write-Host "[ERROR] Failed to rename computer: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# ============================================================================
# STEP 2: Configure Network (DUAL NIC for cluster redundancy)
# ============================================================================
Write-Host "`n[STEP 2] Configuring network adapters (2 NICs)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Get all active network adapters
    $adapters = Get-NetAdapter | Where-Object Status -eq "Up" | Sort-Object Name

    if ($adapters.Count -lt 2) {
        Write-Host "[WARNING] Only $($adapters.Count) network adapter(s) found!" -ForegroundColor Yellow
        Write-Host "[WARNING] Cluster requires 2 NICs for redundancy (validation warning otherwise)" -ForegroundColor Yellow
        Write-Host "[INFO] Add a second NIC in Hyper-V/VMware before continuing" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "Press any key to configure available adapter(s) only..." -ForegroundColor Yellow
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }

    # NIC1 (Primary): IP + Gateway + DNS
    $nic1 = $adapters[0]
    Write-Host "`n[NIC1 - PRIMARY] $($nic1.Name) ($($nic1.InterfaceDescription))" -ForegroundColor Cyan

    Write-Host "[INFO] Removing existing IP configuration..." -ForegroundColor Cyan
    $nic1 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    $nic1 | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    Write-Host "[INFO] Setting static IP: $IPAddress/$PrefixLength" -ForegroundColor Cyan
    $nic1 | New-NetIPAddress -IPAddress $IPAddress -PrefixLength $PrefixLength -DefaultGateway $Gateway -ErrorAction Stop

    Write-Host "[INFO] Setting DNS server: $DNS" -ForegroundColor Cyan
    $nic1 | Set-DnsClientServerAddress -ServerAddresses @($DNS) -ErrorAction Stop

    Write-Host "[OK] NIC1 configured: $IPAddress (with Gateway + DNS)" -ForegroundColor Green

    # NIC2 (Redundant): IP only, NO Gateway, NO DNS
    if ($adapters.Count -ge 2) {
        $nic2 = $adapters[1]
        Write-Host "`n[NIC2 - REDUNDANT] $($nic2.Name) ($($nic2.InterfaceDescription))" -ForegroundColor Cyan

        Write-Host "[INFO] Removing existing IP configuration..." -ForegroundColor Cyan
        $nic2 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
        $nic2 | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

        Write-Host "[INFO] Setting static IP: $NIC2IP/$PrefixLength (NO Gateway, NO DNS)" -ForegroundColor Cyan
        $nic2 | New-NetIPAddress -IPAddress $NIC2IP -PrefixLength $PrefixLength -ErrorAction Stop

        # Explicitly set NO DNS on NIC2 (important!)
        $nic2 | Set-DnsClientServerAddress -ServerAddresses @() -ErrorAction Stop

        Write-Host "[OK] NIC2 configured: $NIC2IP (cluster redundancy only)" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] NIC2 not configured (adapter not found)" -ForegroundColor Yellow
    }

    Write-Host "`n[OK] Network configuration completed" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Network configuration failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[WARNING] You may need to configure network manually" -ForegroundColor Yellow
}

# ============================================================================
# STEP 3: Verify Configuration
# ============================================================================
Write-Host "`n[STEP 3] Verifying configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Get all configured adapters
$allAdapters = Get-NetAdapter | Where-Object Status -eq "Up" | Sort-Object Name

# Verify NIC1 (Primary)
Write-Host "[NIC1 - PRIMARY VERIFICATION]:" -ForegroundColor Cyan
$nic1Config = Get-NetIPAddress -InterfaceAlias $allAdapters[0].Name -AddressFamily IPv4 -ErrorAction SilentlyContinue

if ($nic1Config -and $nic1Config.IPAddress -eq $IPAddress) {
    Write-Host "  [OK] IP Address: $($nic1Config.IPAddress)" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] IP Address verification failed" -ForegroundColor Yellow
}

$dnsConfig = Get-DnsClientServerAddress -InterfaceAlias $allAdapters[0].Name -AddressFamily IPv4 -ErrorAction SilentlyContinue
if ($dnsConfig -and $dnsConfig.ServerAddresses.Count -gt 0) {
    Write-Host "  [OK] DNS Servers: $($dnsConfig.ServerAddresses -join ', ')" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] DNS configuration verification failed" -ForegroundColor Yellow
}

# Verify NIC2 (Redundant) if exists
if ($allAdapters.Count -ge 2) {
    Write-Host ""
    Write-Host "[NIC2 - REDUNDANT VERIFICATION]:" -ForegroundColor Cyan
    $nic2Config = Get-NetIPAddress -InterfaceAlias $allAdapters[1].Name -AddressFamily IPv4 -ErrorAction SilentlyContinue

    if ($nic2Config -and $nic2Config.IPAddress -eq $NIC2IP) {
        Write-Host "  [OK] IP Address: $($nic2Config.IPAddress)" -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] NIC2 IP verification failed" -ForegroundColor Yellow
    }

    $dns2Config = Get-DnsClientServerAddress -InterfaceAlias $allAdapters[1].Name -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if (-not $dns2Config -or $dns2Config.ServerAddresses.Count -eq 0) {
        Write-Host "  [OK] No DNS configured (correct for NIC2!)" -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] NIC2 has DNS configured (should be empty!)" -ForegroundColor Yellow
    }
}

# Test connectivity
Write-Host ""
Write-Host "[INFO] Testing network connectivity..." -ForegroundColor Cyan

$gatewayTest = Test-Connection -ComputerName $Gateway -Count 1 -Quiet -ErrorAction SilentlyContinue
if ($gatewayTest) {
    Write-Host "[OK] Gateway reachable: $Gateway" -ForegroundColor Green
} else {
    Write-Host "[WARNING] Gateway not reachable: $Gateway (network may still be initializing)" -ForegroundColor Yellow
}

$dnsTest = Test-Connection -ComputerName $DNS -Count 1 -Quiet -ErrorAction SilentlyContinue
if ($dnsTest) {
    Write-Host "[OK] DNS server reachable: $DNS" -ForegroundColor Green
} else {
    Write-Host "[WARNING] DNS server not reachable: $DNS (network may still be initializing)" -ForegroundColor Yellow
}

# ============================================================================
# Summary and Reboot
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  First Boot Configuration Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[CONFIGURATION APPLIED]:" -ForegroundColor Green
Write-Host "  Computer Name: $NodeName" -ForegroundColor White
Write-Host ""
Write-Host "  NIC1 (Primary):   $IPAddress (GW: $Gateway, DNS: $DNS)" -ForegroundColor White
if ($allAdapters.Count -ge 2) {
    Write-Host "  NIC2 (Redundant): $NIC2IP (cluster heartbeat redundancy)" -ForegroundColor White
} else {
    Write-Host "  NIC2 (Redundant): NOT CONFIGURED (add NIC in Hyper-V/VMware!)" -ForegroundColor Yellow
}
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Computer will reboot to apply hostname change" -ForegroundColor White
Write-Host "  2. After reboot, log in with local administrator" -ForegroundColor White
Write-Host "  3. Run: .\02-JoinDomain.ps1 (to join Active Directory)" -ForegroundColor White
Write-Host ""
Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
Write-Host "  Run this same script on the OTHER node as well!" -ForegroundColor White
Write-Host "  (Select different node number when prompted)" -ForegroundColor White
Write-Host ""
Write-Host "Computer will reboot in 15 seconds..." -ForegroundColor Yellow
Write-Host "Press Ctrl+C to cancel" -ForegroundColor Gray
Write-Host ""

Start-Sleep -Seconds 15
Restart-Computer -Force
