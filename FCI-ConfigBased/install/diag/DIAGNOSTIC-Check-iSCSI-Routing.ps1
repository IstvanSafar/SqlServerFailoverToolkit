# ============================================================================
# iSCSI Routing Diagnostic
# ============================================================================
# Checks which interface is used for iSCSI traffic to LAB-DC
# Run this on SQLNODE1 or SQLNODE2
# ============================================================================

$ErrorActionPreference = "Continue"

$DCIP = "192.168.48.10"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  iSCSI Routing Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[INFO] Node: $env:COMPUTERNAME" -ForegroundColor Cyan
Write-Host "[INFO] Target: LAB-DC ($DCIP)" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CHECK 1: All IP Addresses
# ============================================================================
Write-Host "[CHECK 1] All IP Addresses" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -notlike '127.*' } |
    Format-Table IPAddress, InterfaceAlias, InterfaceIndex, PrefixLength -AutoSize

Write-Host ""

# ============================================================================
# CHECK 2: Routing to LAB-DC
# ============================================================================
Write-Host "[CHECK 2] Routing to LAB-DC ($DCIP)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$route = Find-NetRoute -RemoteIPAddress $DCIP

if ($route) {
    Write-Host "[INFO] Route details:" -ForegroundColor Cyan
    $route | Format-Table InterfaceAlias, InterfaceIndex, NextHop, RouteMetric -AutoSize

    Write-Host ""

    # Get source IP for this route
    $sourceIP = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 |
                Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
                Select-Object -First 1

    if ($sourceIP) {
        Write-Host "[CRITICAL] Source IP that will be used for iSCSI:" -ForegroundColor Yellow
        Write-Host "  Interface:  $($route.InterfaceAlias)" -ForegroundColor White
        Write-Host "  Source IP:  $($sourceIP.IPAddress)" -ForegroundColor White
        Write-Host ""

        if ($route.InterfaceAlias -eq "Ethernet0") {
            Write-Host "[OK] Traffic will go via Ethernet0 (correct!)" -ForegroundColor Green
        } else {
            Write-Host "[ERROR] Traffic will go via $($route.InterfaceAlias) (WRONG!)" -ForegroundColor Red
            Write-Host "[INFO] It should go via Ethernet0" -ForegroundColor Yellow
        }

        Write-Host ""

        if ($sourceIP.IPAddress -match "^192\.168\.48\.(11|12)$") {
            Write-Host "[OK] Source IP ($($sourceIP.IPAddress)) is in LAB-DC ACL (192.168.48.11/12)" -ForegroundColor Green
        } else {
            Write-Host "[ERROR] Source IP ($($sourceIP.IPAddress)) is NOT in LAB-DC ACL!" -ForegroundColor Red
            Write-Host "[INFO] LAB-DC ACL expects: 192.168.48.11 or 192.168.48.12" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "[ERROR] No route found to LAB-DC!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# CHECK 3: Interface Metrics (Route Priority)
# ============================================================================
Write-Host "[CHECK 3] Interface Metrics (Lower = Higher Priority)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Get-NetIPInterface -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -like 'Ethernet*' } |
    Format-Table InterfaceAlias, InterfaceIndex, InterfaceMetric, ConnectionState -AutoSize

Write-Host ""
Write-Host "[INFO] Ethernet0 should have LOWER metric than Ethernet1" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CHECK 4: Routing Table for 192.168.48.0/24
# ============================================================================
Write-Host "[CHECK 4] Routes to 192.168.48.0/24 Subnet" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$routes48 = Get-NetRoute -DestinationPrefix "192.168.48.0/24" -ErrorAction SilentlyContinue

if ($routes48) {
    $routes48 | Format-Table DestinationPrefix, InterfaceAlias, InterfaceIndex, NextHop, RouteMetric, ifMetric -AutoSize
    Write-Host ""

    $ethernet0Route = $routes48 | Where-Object { $_.InterfaceAlias -eq "Ethernet0" }
    $ethernet1Route = $routes48 | Where-Object { $_.InterfaceAlias -eq "Ethernet1" }

    if ($ethernet0Route -and -not $ethernet1Route) {
        Write-Host "[OK] Only Ethernet0 has route to 192.168.48.0/24 (correct!)" -ForegroundColor Green
    } elseif ($ethernet0Route -and $ethernet1Route) {
        Write-Host "[WARNING] BOTH Ethernet0 and Ethernet1 have routes to 192.168.48.0/24!" -ForegroundColor Yellow
        Write-Host "[INFO] This causes routing ambiguity!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[FIX] Delete Ethernet1 route:" -ForegroundColor Cyan
        Write-Host "  Remove-NetRoute -InterfaceAlias 'Ethernet1' -DestinationPrefix '192.168.48.0/24' -Confirm:`$false" -ForegroundColor White
    }
} else {
    Write-Host "[ERROR] No routes found to 192.168.48.0/24!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# CHECK 5: Ping Test
# ============================================================================
Write-Host "[CHECK 5] Connectivity Test" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Testing ping to LAB-DC ($DCIP)..." -ForegroundColor Cyan
$pingResult = Test-Connection -ComputerName $DCIP -Count 2 -ErrorAction SilentlyContinue

if ($pingResult) {
    Write-Host "[OK] Can ping LAB-DC" -ForegroundColor Green
    Write-Host ""
    $pingResult | Format-Table Source, Destination, IPV4Address, ResponseTime -AutoSize
} else {
    Write-Host "[ERROR] Cannot ping LAB-DC!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# CHECK 6: iSCSI Service and Targets
# ============================================================================
Write-Host "[CHECK 6] iSCSI Initiator Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$iscsiService = Get-Service -Name MSiSCSI -ErrorAction SilentlyContinue

if ($iscsiService) {
    Write-Host "[INFO] iSCSI Initiator Service: $($iscsiService.Status)" -ForegroundColor $(if($iscsiService.Status -eq "Running"){"Green"}else{"Yellow"})
} else {
    Write-Host "[ERROR] iSCSI Initiator Service not found!" -ForegroundColor Red
}

Write-Host ""

# Check for target portals
$portals = Get-IscsiTargetPortal -ErrorAction SilentlyContinue

if ($portals) {
    Write-Host "[INFO] Registered iSCSI Target Portals:" -ForegroundColor Cyan
    $portals | Format-Table TargetPortalAddress, TargetPortalPortNumber, IsAvailable -AutoSize
} else {
    Write-Host "[WARNING] No iSCSI target portals registered" -ForegroundColor Yellow
}

Write-Host ""

# Check for discovered targets
$targets = Get-IscsiTarget -ErrorAction SilentlyContinue

if ($targets) {
    Write-Host "[OK] Discovered iSCSI Targets: $($targets.Count)" -ForegroundColor Green
    $targets | Format-Table NodeAddress, IsConnected, IsPersistent -AutoSize
} else {
    Write-Host "[ERROR] No iSCSI targets discovered!" -ForegroundColor Red
    Write-Host "[INFO] This means the node cannot see the iSCSI target on LAB-DC" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($route -and $sourceIP) {
    Write-Host "[ROUTING SUMMARY]:" -ForegroundColor Yellow
    Write-Host "  Interface used for LAB-DC:  $($route.InterfaceAlias)" -ForegroundColor White
    Write-Host "  Source IP:                  $($sourceIP.IPAddress)" -ForegroundColor White
    Write-Host ""

    if ($route.InterfaceAlias -eq "Ethernet0" -and $sourceIP.IPAddress -match "^192\.168\.48\.(11|12)$") {
        Write-Host "[VERDICT] Routing is CORRECT - iSCSI should work!" -ForegroundColor Green
        Write-Host ""
        Write-Host "If iSCSI still doesn't work, the problem is likely on LAB-DC:" -ForegroundColor Yellow
        Write-Host "  1. Run diagnostic on LAB-DC: .\DIAGNOSTIC-Check-iSCSI-Target-ACL.ps1" -ForegroundColor White
        Write-Host "  2. Verify iSCSI Target Server service is running" -ForegroundColor White
        Write-Host "  3. Check firewall allows TCP port 3260" -ForegroundColor White
    } else {
        Write-Host "[VERDICT] Routing is INCORRECT!" -ForegroundColor Red
        Write-Host ""

        if ($routes48 -and ($routes48 | Where-Object { $_.InterfaceAlias -eq "Ethernet1" })) {
            Write-Host "[FIX 1] Remove Ethernet1 route to 192.168.48.0/24:" -ForegroundColor Cyan
            Write-Host "  Remove-NetRoute -InterfaceAlias 'Ethernet1' -DestinationPrefix '192.168.48.0/24' -Confirm:`$false" -ForegroundColor White
            Write-Host ""
        }

        Write-Host "[FIX 2] Adjust interface metrics (Ethernet0 = lower priority number):" -ForegroundColor Cyan
        Write-Host "  Set-NetIPInterface -InterfaceAlias 'Ethernet0' -InterfaceMetric 10" -ForegroundColor White
        Write-Host "  Set-NetIPInterface -InterfaceAlias 'Ethernet1' -InterfaceMetric 20" -ForegroundColor White
        Write-Host ""
    }
}

Write-Host "Diagnostic complete!" -ForegroundColor Green
Write-Host ""
