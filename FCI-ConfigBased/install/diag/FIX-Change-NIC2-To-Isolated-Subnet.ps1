# ============================================================================
# FIX SCRIPT: Change NIC2 to Isolated Cluster Heartbeat Subnet
# ============================================================================
# Changes Ethernet1 (NIC2) from 192.168.48.x to 10.0.0.x
# Fixes routing conflicts between cluster heartbeat and iSCSI traffic
# ============================================================================
# Run this on BOTH SQLNODE1 and SQLNODE2
# ============================================================================

param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  FIX: Change NIC2 to Isolated Heartbeat Subnet" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Detect Current Node
# ============================================================================

$hostname = $env:COMPUTERNAME

Write-Host "[INFO] Current node: $hostname" -ForegroundColor Cyan
Write-Host ""

# Determine target IP based on hostname
if ($hostname -like "*NODE1*" -or $hostname -like "*01A*") {
    $newIP = "10.0.0.11"
    $oldIP = "192.168.48.21"
    $nodeName = "SQLNODE1"
} elseif ($hostname -like "*NODE2*" -or $hostname -like "*01B*") {
    $newIP = "10.0.0.12"
    $oldIP = "192.168.48.22"
    $nodeName = "SQLNODE2"
} else {
    Write-Host "[ERROR] Cannot determine node identity from hostname: $hostname" -ForegroundColor Red
    Write-Host "[INFO] This script should only run on SQLNODE1 or SQLNODE2" -ForegroundColor Yellow
    exit 1
}

Write-Host "[CONFIG] Node detected: $nodeName" -ForegroundColor Green
Write-Host "  Old NIC2 IP: $oldIP (192.168.48.0/24)" -ForegroundColor Yellow
Write-Host "  New NIC2 IP: $newIP (10.0.0.0/24)" -ForegroundColor Green
Write-Host ""

# ============================================================================
# Check Current Network Configuration
# ============================================================================

Write-Host "[STEP 1] Current Network Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$adapters = Get-NetAdapter | Where-Object { $_.Name -like 'Ethernet*' -and $_.Status -eq 'Up' }

if ($adapters.Count -lt 2) {
    Write-Host "[ERROR] Expected 2 Ethernet adapters, found: $($adapters.Count)" -ForegroundColor Red
    exit 1
}

Write-Host "[INFO] Active Ethernet adapters:" -ForegroundColor Cyan
foreach ($adapter in $adapters) {
    Write-Host ""
    Write-Host "ADAPTER: $($adapter.Name)" -ForegroundColor Yellow
    Write-Host "  Status:     $($adapter.Status)" -ForegroundColor White
    Write-Host "  Interface:  $($adapter.InterfaceDescription)" -ForegroundColor Gray

    $ipConfig = Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue

    if ($ipConfig) {
        foreach ($ip in $ipConfig) {
            Write-Host "  IP Address: $($ip.IPAddress)/$($ip.PrefixLength)" -ForegroundColor White
        }
    }
}

Write-Host ""

# Find Ethernet1 (NIC2)
$nic2 = $adapters | Where-Object { $_.Name -eq 'Ethernet1' }

if (-not $nic2) {
    Write-Host "[ERROR] Ethernet1 (NIC2) not found!" -ForegroundColor Red
    Write-Host "[INFO] Available adapters:" -ForegroundColor Yellow
    $adapters | Format-Table Name, Status, InterfaceDescription -AutoSize
    exit 1
}

Write-Host "[OK] Ethernet1 (NIC2) found: $($nic2.InterfaceDescription)" -ForegroundColor Green
Write-Host ""

# ============================================================================
# Check Current IP on NIC2
# ============================================================================

Write-Host "[STEP 2] Verify Current NIC2 IP Address" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$currentIP = Get-NetIPAddress -InterfaceIndex $nic2.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1

if ($currentIP) {
    Write-Host "[INFO] Current NIC2 IP: $($currentIP.IPAddress)/$($currentIP.PrefixLength)" -ForegroundColor Cyan
    Write-Host ""

    if ($currentIP.IPAddress -eq $newIP) {
        Write-Host "[OK] NIC2 already configured with correct IP: $newIP" -ForegroundColor Green
        Write-Host "[INFO] No changes needed!" -ForegroundColor Yellow
        exit 0
    }

    if ($currentIP.IPAddress -ne $oldIP) {
        Write-Host "[WARNING] Current IP ($($currentIP.IPAddress)) does not match expected old IP ($oldIP)" -ForegroundColor Yellow
        Write-Host "[INFO] Will proceed with changing to: $newIP" -ForegroundColor Cyan
    }

} else {
    Write-Host "[WARNING] No IP address configured on NIC2" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# Confirmation
# ============================================================================

if (-not $Force) {
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  CONFIRMATION REQUIRED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "This script will:" -ForegroundColor White
    Write-Host "  1. Remove current IP from Ethernet1 (NIC2)" -ForegroundColor White
    Write-Host "  2. Configure new IP: $newIP/24" -ForegroundColor White
    Write-Host "  3. Ensure NO gateway or DNS on NIC2" -ForegroundColor White
    Write-Host ""
    Write-Host "WARNING: This will briefly interrupt cluster heartbeat!" -ForegroundColor Red
    Write-Host ""

    $response = Read-Host "Continue with network reconfiguration? [Y/N]"
    if ($response -ne "Y" -and $response -ne "y") {
        Write-Host "[ABORTED] Network reconfiguration cancelled" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host ""

# ============================================================================
# Remove Existing IP from NIC2
# ============================================================================

Write-Host "[STEP 3] Remove Existing IP from NIC2" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if ($currentIP) {
    Write-Host "[INFO] Removing IP: $($currentIP.IPAddress)" -ForegroundColor Cyan

    try {
        Remove-NetIPAddress -InterfaceIndex $nic2.InterfaceIndex `
                            -IPAddress $currentIP.IPAddress `
                            -Confirm:$false `
                            -ErrorAction Stop

        Write-Host "[OK] IP removed successfully" -ForegroundColor Green
    } catch {
        Write-Host "[ERROR] Failed to remove IP: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
} else {
    Write-Host "[INFO] No IP to remove" -ForegroundColor Gray
}

Write-Host ""

# ============================================================================
# Configure New IP on NIC2
# ============================================================================

Write-Host "[STEP 4] Configure New IP on NIC2" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Configuring IP: $newIP/24" -ForegroundColor Cyan

try {
    New-NetIPAddress -InterfaceIndex $nic2.InterfaceIndex `
                     -IPAddress $newIP `
                     -PrefixLength 24 `
                     -ErrorAction Stop | Out-Null

    Write-Host "[OK] IP configured successfully" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to configure IP: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# Verify Gateway and DNS are NOT Configured
# ============================================================================

Write-Host "[STEP 5] Verify Gateway and DNS Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check for default gateway on NIC2
$nic2Routes = Get-NetRoute -InterfaceIndex $nic2.InterfaceIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue

if ($nic2Routes) {
    Write-Host "[WARNING] Default gateway found on NIC2, removing..." -ForegroundColor Yellow

    foreach ($route in $nic2Routes) {
        Remove-NetRoute -InterfaceIndex $nic2.InterfaceIndex `
                        -DestinationPrefix "0.0.0.0/0" `
                        -Confirm:$false `
                        -ErrorAction SilentlyContinue
    }

    Write-Host "[OK] Default gateway removed from NIC2" -ForegroundColor Green
} else {
    Write-Host "[OK] No default gateway on NIC2 (correct)" -ForegroundColor Green
}

Write-Host ""

# Check for DNS servers on NIC2
$nic2DNS = Get-DnsClientServerAddress -InterfaceIndex $nic2.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue

if ($nic2DNS -and $nic2DNS.ServerAddresses -and $nic2DNS.ServerAddresses.Count -gt 0) {
    Write-Host "[WARNING] DNS servers found on NIC2, removing..." -ForegroundColor Yellow

    Set-DnsClientServerAddress -InterfaceIndex $nic2.InterfaceIndex -ResetServerAddresses -ErrorAction SilentlyContinue

    Write-Host "[OK] DNS servers removed from NIC2" -ForegroundColor Green
} else {
    Write-Host "[OK] No DNS servers on NIC2 (correct)" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# Verify Network Configuration
# ============================================================================

Write-Host "[STEP 6] Verify New Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Verify IP
$verifyIP = Get-NetIPAddress -InterfaceIndex $nic2.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1

if ($verifyIP -and $verifyIP.IPAddress -eq $newIP) {
    Write-Host "[OK] NIC2 IP verified: $($verifyIP.IPAddress)/$($verifyIP.PrefixLength)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] IP verification failed!" -ForegroundColor Red
    exit 1
}

# Verify no gateway
$verifyGW = Get-NetRoute -InterfaceIndex $nic2.InterfaceIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue

if ($verifyGW) {
    Write-Host "[WARNING] Default gateway still configured on NIC2!" -ForegroundColor Yellow
} else {
    Write-Host "[OK] No default gateway on NIC2" -ForegroundColor Green
}

# Verify no DNS
$verifyDNS = Get-DnsClientServerAddress -InterfaceIndex $nic2.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue

if ($verifyDNS -and $verifyDNS.ServerAddresses -and $verifyDNS.ServerAddresses.Count -gt 0) {
    Write-Host "[WARNING] DNS servers still configured on NIC2: $($verifyDNS.ServerAddresses -join ', ')" -ForegroundColor Yellow
} else {
    Write-Host "[OK] No DNS servers on NIC2" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# Test Connectivity
# ============================================================================

Write-Host "[STEP 7] Test Network Connectivity" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Test ping to other cluster node
$otherNodeIP = if ($nodeName -eq "SQLNODE1") { "10.0.0.12" } else { "10.0.0.11" }

Write-Host "[INFO] Testing connectivity to other cluster node ($otherNodeIP)..." -ForegroundColor Cyan
Write-Host "[INFO] (This will FAIL if the other node hasn't been reconfigured yet)" -ForegroundColor Yellow
Write-Host ""

$pingResult = Test-Connection -ComputerName $otherNodeIP -Count 2 -ErrorAction SilentlyContinue

if ($pingResult) {
    Write-Host "[OK] Can ping other cluster node at $otherNodeIP" -ForegroundColor Green
} else {
    Write-Host "[WARNING] Cannot ping other cluster node at $otherNodeIP" -ForegroundColor Yellow
    Write-Host "[INFO] This is expected if you haven't run this script on the other node yet" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# Summary
# ============================================================================

Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Network Reconfiguration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "  Node: $nodeName" -ForegroundColor White
Write-Host "  NIC2 (Ethernet1) Configuration:" -ForegroundColor White
Write-Host "    IP Address: $newIP/24" -ForegroundColor Green
Write-Host "    Subnet:     10.0.0.0/24 (isolated heartbeat network)" -ForegroundColor Green
Write-Host "    Gateway:    NONE (correct)" -ForegroundColor Green
Write-Host "    DNS:        NONE (correct)" -ForegroundColor Green
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""

if ($nodeName -eq "SQLNODE1") {
    Write-Host "1. Run this script on SQLNODE2:" -ForegroundColor Cyan
    Write-Host "   .\FIX-Change-NIC2-To-Isolated-Subnet.ps1" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "1. Verify both nodes can ping each other on 10.0.0.0/24:" -ForegroundColor Cyan
    Write-Host "   Test-Connection 10.0.0.11" -ForegroundColor White
    Write-Host "   Test-Connection 10.0.0.12" -ForegroundColor White
    Write-Host ""
}

Write-Host "2. Verify LAB-DC iSCSI connectivity still works:" -ForegroundColor Cyan
Write-Host "   Get-IscsiTarget | Where-Object IsConnected" -ForegroundColor White
Write-Host ""

Write-Host "3. If cluster is already created, restart cluster service:" -ForegroundColor Cyan
Write-Host "   Restart-Service ClusSvc" -ForegroundColor White
Write-Host ""

Write-Host "4. After both nodes are reconfigured, re-run iSCSI connection:" -ForegroundColor Cyan
Write-Host "   .\03a-ConnectISCSI.ps1" -ForegroundColor White
Write-Host ""

Write-Host "Script complete!" -ForegroundColor Green
Write-Host ""
