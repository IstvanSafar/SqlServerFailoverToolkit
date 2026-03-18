<#
.SYNOPSIS
    Diagnoses network interface order and metrics on cluster nodes.

.DESCRIPTION
    Checks network adapter order, interface metrics, and route metrics.
    Compares configuration between Node1 and Node2 to ensure consistency.

    CRITICAL: Both cluster nodes MUST have the same network interface order
    and metrics to ensure proper cluster network communication!

.NOTES
    Author: István Sáfár
    Date: 2025-12-25

    Microsoft Best Practice:
    - NIC1 (Management + iSCSI): Lower metric (e.g., 10)
    - NIC2 (Cluster Heartbeat): Higher metric (e.g., 20)
    - SAME configuration on BOTH nodes!

.EXAMPLE
    .\DIAGNOSTIC-Network-Metrics.ps1

    Displays network interface order and metrics on current node.
#>

$ErrorActionPreference = "Continue"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSTIC: Network Interface Order and Metrics" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Get Current Node Information
# ============================================================================
$currentNode = $env:COMPUTERNAME
Write-Host "[STEP 1] Current Node: $currentNode" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 2: Get Network Adapters (Physical Only)
# ============================================================================
Write-Host "[STEP 2] Network Adapters (Physical Only)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$adapters = Get-NetAdapter | Where-Object {
    $_.Status -eq 'Up' -and
    $_.Virtual -eq $false -and
    $_.Name -notlike '*Loopback*'
} | Sort-Object InterfaceIndex

if ($adapters.Count -eq 0) {
    Write-Host "[ERROR] No physical network adapters found!" -ForegroundColor Red
    exit 1
}

Write-Host "Found $($adapters.Count) physical network adapter(s):" -ForegroundColor White
Write-Host ""

$adapterInfo = @()

foreach ($adapter in $adapters) {
    $ipConfig = Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $ipAddress = if ($ipConfig) { $ipConfig.IPAddress } else { "N/A" }

    $gateway = Get-NetRoute -InterfaceIndex $adapter.InterfaceIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue
    $hasGateway = if ($gateway) { "YES" } else { "NO" }

    $dnsServers = Get-DnsClientServerAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $hasDNS = if ($dnsServers.ServerAddresses.Count -gt 0) { "YES" } else { "NO" }

    $adapterInfo += [PSCustomObject]@{
        InterfaceIndex = $adapter.InterfaceIndex
        Name = $adapter.Name
        Description = $adapter.InterfaceDescription
        Status = $adapter.Status
        LinkSpeed = $adapter.LinkSpeed
        IPAddress = $ipAddress
        InterfaceMetric = $adapter.InterfaceMetric
        Gateway = $hasGateway
        DNS = $hasDNS
        MacAddress = $adapter.MacAddress
    }
}

$adapterInfo | Format-Table -AutoSize

# ============================================================================
# STEP 3: Check Interface Metrics
# ============================================================================
Write-Host ""
Write-Host "[STEP 3] Interface Metrics Analysis" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "Microsoft Best Practice:" -ForegroundColor Cyan
Write-Host "  - NIC1 (Management + iSCSI): Lower metric (automatic, typically 10-25)" -ForegroundColor Gray
Write-Host "  - NIC2 (Cluster Heartbeat):  Higher metric (automatic, typically 10-25)" -ForegroundColor Gray
Write-Host "  - NIC with Gateway:          Lower metric (Windows automatic)" -ForegroundColor Gray
Write-Host "  - NIC without Gateway:       Higher metric (Windows automatic)" -ForegroundColor Gray
Write-Host ""

$sortedByMetric = $adapterInfo | Sort-Object InterfaceMetric

Write-Host "Adapters sorted by Interface Metric (LOWER = HIGHER PRIORITY):" -ForegroundColor Yellow
Write-Host ""

foreach ($adapter in $sortedByMetric) {
    $priority = if ($adapter.InterfaceMetric -lt 20) { "HIGH" } elseif ($adapter.InterfaceMetric -lt 50) { "MEDIUM" } else { "LOW" }
    $priorityColor = if ($adapter.InterfaceMetric -lt 20) { "Green" } elseif ($adapter.InterfaceMetric -lt 50) { "Yellow" } else { "Red" }

    Write-Host "  [$priority]" -ForegroundColor $priorityColor -NoNewline
    Write-Host " Metric: $($adapter.InterfaceMetric)" -NoNewline
    Write-Host " | $($adapter.Name) ($($adapter.IPAddress))" -ForegroundColor White
    Write-Host "         Gateway: $($adapter.Gateway) | DNS: $($adapter.DNS)" -ForegroundColor Gray
}

Write-Host ""

# ============================================================================
# STEP 4: Check Route Metrics
# ============================================================================
Write-Host "[STEP 4] Route Metrics (Default Gateway)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$defaultRoutes = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue

if ($defaultRoutes) {
    Write-Host "Default Routes (0.0.0.0/0):" -ForegroundColor White
    Write-Host ""

    foreach ($route in $defaultRoutes) {
        $routeAdapter = $adapters | Where-Object { $_.InterfaceIndex -eq $route.InterfaceIndex }
        $adapterName = if ($routeAdapter) { $routeAdapter.Name } else { "Unknown" }
        $adapterIP = ($adapterInfo | Where-Object { $_.InterfaceIndex -eq $route.InterfaceIndex }).IPAddress

        Write-Host "  Interface: $adapterName ($adapterIP)" -ForegroundColor White
        Write-Host "    NextHop: $($route.NextHop)" -ForegroundColor Gray
        Write-Host "    RouteMetric: $($route.RouteMetric)" -ForegroundColor Gray
        Write-Host "    InterfaceMetric: $($route.InterfaceMetric)" -ForegroundColor Gray
        Write-Host "    TOTAL Metric: $($route.RouteMetric + $route.InterfaceMetric)" -ForegroundColor Cyan
        Write-Host ""
    }
} else {
    Write-Host "  [INFO] No default gateway configured" -ForegroundColor Yellow
}

# ============================================================================
# STEP 5: Check Cluster Network Configuration (if cluster exists)
# ============================================================================
Write-Host "[STEP 5] Cluster Network Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Import-Module FailoverClusters -ErrorAction Stop
    $cluster = Get-Cluster -ErrorAction SilentlyContinue

    if ($cluster) {
        Write-Host "Cluster: $($cluster.Name)" -ForegroundColor White
        Write-Host ""

        $clusterNetworks = Get-ClusterNetwork | Sort-Object Metric

        Write-Host "Cluster Networks (sorted by Metric):" -ForegroundColor Yellow
        Write-Host ""

        foreach ($network in $clusterNetworks) {
            $roleColor = switch ($network.Role) {
                "ClusterAndClient" { "Green" }
                "ClusterOnly" { "Yellow" }
                "None" { "Red" }
                default { "Gray" }
            }

            Write-Host "  Network: $($network.Name)" -ForegroundColor White
            Write-Host "    Address: $($network.Address)/$($network.AddressMask)" -ForegroundColor Gray
            Write-Host "    Role: $($network.Role)" -ForegroundColor $roleColor
            Write-Host "    Metric: $($network.Metric)" -ForegroundColor Cyan
            Write-Host "    State: $($network.State)" -ForegroundColor Gray
            Write-Host ""
        }

        # Check cluster network adapters on this node
        Write-Host "Cluster Network Adapters on $currentNode" ":" -ForegroundColor Yellow
        Write-Host ""

        $clusterNetAdapters = Get-ClusterNetworkInterface | Where-Object { $_.Node -eq $currentNode } | Sort-Object Network

        foreach ($netAdapter in $clusterNetAdapters) {
            Write-Host "  Adapter: $($netAdapter.Name)" -ForegroundColor White
            Write-Host "    Network: $($netAdapter.Network)" -ForegroundColor Gray
            Write-Host "    Address: $($netAdapter.Address)" -ForegroundColor Gray
            Write-Host "    State: $($netAdapter.State)" -ForegroundColor Gray
            Write-Host ""
        }

    } else {
        Write-Host "[INFO] No cluster found on this node" -ForegroundColor Yellow
        Write-Host "[INFO] This diagnostic is most useful when run on cluster nodes" -ForegroundColor Yellow
    }
} catch {
    Write-Host "[INFO] Failover Clustering feature not installed or not available" -ForegroundColor Yellow
    Write-Host "[INFO] This is normal if cluster is not yet created" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 6: Recommendations
# ============================================================================
Write-Host "[STEP 6] Recommendations and Warnings" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check if we have exactly 2 adapters (expected for cluster)
if ($adapters.Count -ne 2) {
    Write-Host "[WARNING] Expected 2 network adapters for cluster, found $($adapters.Count)" -ForegroundColor Yellow
    Write-Host "[INFO] SQL FCI clusters typically use 2 NICs:" -ForegroundColor Cyan
    Write-Host "        - NIC1: Management + iSCSI (with Gateway + DNS)" -ForegroundColor Gray
    Write-Host "        - NIC2: Cluster Heartbeat (NO Gateway, NO DNS)" -ForegroundColor Gray
    Write-Host ""
}

# Check if adapter with Gateway has lower metric (expected)
$adapterWithGateway = $adapterInfo | Where-Object { $_.Gateway -eq "YES" }
$adapterWithoutGateway = $adapterInfo | Where-Object { $_.Gateway -eq "NO" }

if ($adapterWithGateway -and $adapterWithoutGateway) {
    if ($adapterWithGateway.InterfaceMetric -gt $adapterWithoutGateway.InterfaceMetric) {
        Write-Host "[WARNING] Network metric configuration issue detected!" -ForegroundColor Red
        Write-Host ""
        Write-Host "  Problem:" -ForegroundColor Yellow
        Write-Host "    - Adapter WITH Gateway has HIGHER metric ($($adapterWithGateway.InterfaceMetric))" -ForegroundColor Red
        Write-Host "    - Adapter WITHOUT Gateway has LOWER metric ($($adapterWithoutGateway.InterfaceMetric))" -ForegroundColor Red
        Write-Host ""
        Write-Host "  Expected:" -ForegroundColor Yellow
        Write-Host "    - Adapter WITH Gateway (Management + iSCSI) should have LOWER metric" -ForegroundColor Green
        Write-Host "    - Adapter WITHOUT Gateway (Cluster Heartbeat) should have HIGHER metric" -ForegroundColor Green
        Write-Host ""
        Write-Host "  Impact:" -ForegroundColor Yellow
        Write-Host "    - Cluster may route traffic incorrectly" -ForegroundColor Red
        Write-Host "    - iSCSI traffic may use wrong network interface" -ForegroundColor Red
        Write-Host "    - Performance degradation possible" -ForegroundColor Red
        Write-Host ""
        Write-Host "  FIX: Run network metric correction script (if available)" -ForegroundColor Cyan
        Write-Host "       Or manually adjust interface metrics in Network Adapter settings" -ForegroundColor Cyan
        Write-Host ""
    } else {
        Write-Host "[OK] Network metric configuration is correct!" -ForegroundColor Green
        Write-Host "     - Adapter WITH Gateway has lower metric ($($adapterWithGateway.InterfaceMetric)) - CORRECT" -ForegroundColor Green
        Write-Host "     - Adapter WITHOUT Gateway has higher metric ($($adapterWithoutGateway.InterfaceMetric)) - CORRECT" -ForegroundColor Green
        Write-Host ""
    }
}

# Check interface index order
Write-Host "Interface Index Order:" -ForegroundColor Cyan
$sortedByIndex = $adapters | Sort-Object InterfaceIndex
foreach ($adapter in $sortedByIndex) {
    $adapterData = $adapterInfo | Where-Object { $_.InterfaceIndex -eq $adapter.InterfaceIndex }
    Write-Host "  [$($adapter.InterfaceIndex)]" -NoNewline
    Write-Host " $($adapter.Name) - $($adapterData.IPAddress)" -ForegroundColor White
    Write-Host "      Gateway: $($adapterData.Gateway) | Metric: $($adapterData.InterfaceMetric)" -ForegroundColor Gray
}
Write-Host ""

Write-Host "[ACTION] Compare this output with the OTHER cluster node!" -ForegroundColor Yellow
Write-Host "         Both nodes MUST have:" -ForegroundColor Yellow
Write-Host "         - Same adapter order (InterfaceIndex should match by role)" -ForegroundColor Yellow
Write-Host "         - Same metrics (InterfaceMetric should be identical)" -ForegroundColor Yellow
Write-Host "         - Same Gateway/DNS configuration" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# STEP 7: Export Results to File
# ============================================================================
Write-Host "[STEP 7] Export Results" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$exportPath = ".\Network-Metrics-$currentNode-$(Get-Date -Format 'yyyyMMdd-HHmmss').txt"

$exportContent = @"
============================================================
Network Interface Diagnostics - $currentNode
Date: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
============================================================

NETWORK ADAPTERS:
$($adapterInfo | Format-Table -AutoSize | Out-String)

ADAPTERS SORTED BY METRIC (LOWER = HIGHER PRIORITY):
$($sortedByMetric | Select-Object InterfaceMetric, Name, IPAddress, Gateway, DNS | Format-Table -AutoSize | Out-String)

DEFAULT ROUTES:
$(if ($defaultRoutes) { $defaultRoutes | Select-Object DestinationPrefix, NextHop, InterfaceIndex, RouteMetric, InterfaceMetric | Format-Table -AutoSize | Out-String } else { "No default gateway configured" })

CLUSTER NETWORKS:
$(if ($cluster) {
    Get-ClusterNetwork | Select-Object Name, Address, AddressMask, Role, Metric, State | Format-Table -AutoSize | Out-String
} else {
    "No cluster found"
})

CLUSTER NETWORK ADAPTERS ON $currentNode :
$(if ($cluster) {
    Get-ClusterNetworkInterface | Where-Object { $_.Node -eq $currentNode } | Select-Object Name, Network, Address, State | Format-Table -AutoSize | Out-String
} else {
    "No cluster found"
})

============================================================
COMPARE THIS OUTPUT WITH OTHER NODE!
============================================================
Both nodes MUST have identical configuration:
- Same adapter order (by role: Management vs Heartbeat)
- Same metrics (InterfaceMetric values)
- Same Gateway/DNS configuration

If different, cluster network communication may fail!
============================================================
"@

Set-Content -Path $exportPath -Value $exportContent -Encoding UTF8

Write-Host "[OK] Results exported to: $exportPath" -ForegroundColor Green
Write-Host ""
Write-Host "[INFO] Copy this file to compare with the other cluster node!" -ForegroundColor Cyan
Write-Host ""

Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Diagnostic Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
