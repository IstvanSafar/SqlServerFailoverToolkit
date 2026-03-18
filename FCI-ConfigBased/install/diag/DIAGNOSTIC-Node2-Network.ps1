# Network Diagnostic for Node2
# Run this on SQLNODE02 to diagnose network adapter issues

$ErrorActionPreference = "Continue"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Node2 Network Diagnostic" -ForegroundColor Cyan
Write-Host "  Run this on SQLNODE02" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# STEP 1: Check Network Adapters
# ============================================================================
Write-Host "[STEP 1] Network Adapters Status" -ForegroundColor Green
Write-Host "=================================" -ForegroundColor Green
Write-Host ""

$adapters = Get-NetAdapter | Where-Object { $_.Name -like 'Ethernet*' }

if ($adapters) {
    Write-Host "Found $($adapters.Count) network adapter(s):" -ForegroundColor Cyan
    $adapters | Format-Table Name, Status, LinkSpeed, MacAddress -AutoSize

    Write-Host ""
    foreach ($adapter in $adapters) {
        if ($adapter.Status -ne 'Up') {
            Write-Host "[ERROR] Adapter '$($adapter.Name)' is NOT Up! Status: $($adapter.Status)" -ForegroundColor Red
        } else {
            Write-Host "[OK] Adapter '$($adapter.Name)' is Up" -ForegroundColor Green
        }
    }
} else {
    Write-Host "[ERROR] No Ethernet adapters found!" -ForegroundColor Red
}

# ============================================================================
# STEP 2: Check IP Configuration
# ============================================================================
Write-Host ""
Write-Host "[STEP 2] IP Configuration" -ForegroundColor Green
Write-Host "==========================" -ForegroundColor Green
Write-Host ""

foreach ($adapter in $adapters) {
    Write-Host "Adapter: $($adapter.Name)" -ForegroundColor Cyan

    $ipConfig = Get-NetIPAddress -InterfaceAlias $adapter.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue

    if ($ipConfig) {
        Write-Host "  IP Address: $($ipConfig.IPAddress)" -ForegroundColor White
        Write-Host "  Prefix Length: $($ipConfig.PrefixLength)" -ForegroundColor White

        # Check if APIPA (169.254.x.x)
        if ($ipConfig.IPAddress -like '169.254.*') {
            Write-Host "  [WARNING] APIPA address detected! No DHCP/Static IP configured!" -ForegroundColor Red
        }
    } else {
        Write-Host "  [ERROR] No IPv4 address configured!" -ForegroundColor Red
    }

    Write-Host ""
}

# ============================================================================
# STEP 3: Check Default Gateway
# ============================================================================
Write-Host "[STEP 3] Default Gateway" -ForegroundColor Green
Write-Host "========================" -ForegroundColor Green
Write-Host ""

$routes = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue

if ($routes) {
    $routes | Format-Table DestinationPrefix, NextHop, InterfaceAlias, RouteMetric -AutoSize
} else {
    Write-Host "[WARNING] No default gateway configured!" -ForegroundColor Yellow
}

# ============================================================================
# STEP 4: Check DNS Configuration
# ============================================================================
Write-Host ""
Write-Host "[STEP 4] DNS Configuration" -ForegroundColor Green
Write-Host "===========================" -ForegroundColor Green
Write-Host ""

foreach ($adapter in $adapters) {
    $dnsServers = Get-DnsClientServerAddress -InterfaceAlias $adapter.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue

    if ($dnsServers -and $dnsServers.ServerAddresses) {
        Write-Host "Adapter: $($adapter.Name)" -ForegroundColor Cyan
        Write-Host "  DNS Servers: $($dnsServers.ServerAddresses -join ', ')" -ForegroundColor White
    } else {
        Write-Host "Adapter: $($adapter.Name)" -ForegroundColor Cyan
        Write-Host "  [WARNING] No DNS servers configured!" -ForegroundColor Yellow
    }
    Write-Host ""
}

# ============================================================================
# STEP 5: Connectivity Test to Node1
# ============================================================================
Write-Host "[STEP 5] Connectivity Test to Node1 (SQLNODE01)" -ForegroundColor Green
Write-Host "=================================================" -ForegroundColor Green
Write-Host ""

Write-Host "Pinging SQLNODE01..." -ForegroundColor Cyan
$pingResult = Test-NetConnection -ComputerName SQLNODE01 -ErrorAction SilentlyContinue

if ($pingResult.PingSucceeded) {
    Write-Host "[OK] Can ping SQLNODE01" -ForegroundColor Green
    Write-Host "  IP Address: $($pingResult.RemoteAddress)" -ForegroundColor White
    Write-Host "  Ping Latency: $($pingResult.PingReplyDetails.RoundtripTime) ms" -ForegroundColor White
} else {
    Write-Host "[ERROR] Cannot ping SQLNODE01!" -ForegroundColor Red
    Write-Host "  This is a critical issue - Node2 cannot communicate with Node1!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# STEP 6: Check Cluster Network Interfaces
# ============================================================================
Write-Host "[STEP 6] Cluster Network Interfaces" -ForegroundColor Green
Write-Host "====================================" -ForegroundColor Green
Write-Host ""

try {
    $clusterNetworkInterfaces = Get-ClusterNetworkInterface | Where-Object { $_.Node -eq $env:COMPUTERNAME }

    if ($clusterNetworkInterfaces) {
        Write-Host "Cluster network interfaces on this node:" -ForegroundColor Cyan
        $clusterNetworkInterfaces | Format-Table Name, State, Node, Network -AutoSize

        Write-Host ""
        foreach ($interface in $clusterNetworkInterfaces) {
            if ($interface.State -ne 'Up') {
                Write-Host "[ERROR] Cluster interface '$($interface.Name)' is $($interface.State)!" -ForegroundColor Red
            }
        }
    } else {
        Write-Host "[ERROR] No cluster network interfaces found for this node!" -ForegroundColor Red
    }
} catch {
    Write-Host "[ERROR] Cannot query cluster network interfaces!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
}

# ============================================================================
# Summary
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CHECKLIST]:" -ForegroundColor Yellow
Write-Host "  [ ] Both Ethernet adapters show Status = 'Up'" -ForegroundColor White
Write-Host "  [ ] At least one adapter has valid IP address (not 169.254.x.x)" -ForegroundColor White
Write-Host "  [ ] Default gateway configured" -ForegroundColor White
Write-Host "  [ ] DNS server configured" -ForegroundColor White
Write-Host "  [ ] Can ping SQLNODE01 (Node1)" -ForegroundColor White
Write-Host "  [ ] Cluster network interfaces show State = 'Up'" -ForegroundColor White
Write-Host ""

Write-Host "[COMMON FIXES]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "If adapters are disabled:" -ForegroundColor Cyan
Write-Host "  Enable-NetAdapter -Name 'Ethernet'" -ForegroundColor Gray
Write-Host "  Enable-NetAdapter -Name 'Ethernet 2'" -ForegroundColor Gray
Write-Host ""
Write-Host "If no IP address (or APIPA 169.254.x.x):" -ForegroundColor Cyan
Write-Host "  # Configure static IP on first adapter:" -ForegroundColor Gray
Write-Host "  New-NetIPAddress -InterfaceAlias 'Ethernet' -IPAddress 192.168.1.12 ``" -ForegroundColor Gray
Write-Host "    -PrefixLength 20 -DefaultGateway 192.168.1.1" -ForegroundColor Gray
Write-Host "  Set-DnsClientServerAddress -InterfaceAlias 'Ethernet' -ServerAddresses 192.168.1.10" -ForegroundColor Gray
Write-Host ""
Write-Host "After fixing network issues:" -ForegroundColor Cyan
Write-Host "  Restart-Service ClusSvc" -ForegroundColor Gray
Write-Host "  Start-ClusterNode -Name SQLNODE02" -ForegroundColor Gray
Write-Host ""
