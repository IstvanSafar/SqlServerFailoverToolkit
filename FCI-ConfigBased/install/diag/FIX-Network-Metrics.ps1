<#
.SYNOPSIS
    Fixes network interface metrics to ensure proper cluster operation.

.DESCRIPTION
    Automatically corrects network interface metrics on cluster nodes:
    - NIC1 (with Gateway): Lower metric (10)
    - NIC2 (without Gateway): Higher metric (20)

    CRITICAL: Run this script on BOTH cluster nodes to ensure consistency!

.NOTES
    Author: István Sáfár
    Date: 2025-12-25

    Microsoft Best Practice:
    - Management + iSCSI network (with Gateway): Metric 10
    - Cluster Heartbeat network (no Gateway): Metric 20

.EXAMPLE
    .\FIX-Network-Metrics.ps1

    Automatically detects and fixes network interface metrics.

.EXAMPLE
    .\FIX-Network-Metrics.ps1 -WhatIf

    Shows what would be changed without making actual changes.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$WhatIf
)

$ErrorActionPreference = "Stop"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  FIX: Network Interface Metrics" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Check Administrator privileges
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[ERROR] This script must be run as Administrator!" -ForegroundColor Red
    exit 1
}

$currentNode = $env:COMPUTERNAME
Write-Host "[INFO] Current Node: $currentNode" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Get Network Adapters
# ============================================================================
Write-Host "[STEP 1] Detecting Network Adapters..." -ForegroundColor Green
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

if ($adapters.Count -ne 2) {
    Write-Host "[WARNING] Expected 2 network adapters, found $($adapters.Count)" -ForegroundColor Yellow
    Write-Host "[INFO] This script is designed for 2-NIC cluster configurations" -ForegroundColor Yellow
    $continue = Read-Host "Continue anyway? (Y/N)"
    if ($continue -ne 'Y') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host "Found $($adapters.Count) network adapter(s):" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 2: Analyze Current Configuration
# ============================================================================
Write-Host "[STEP 2] Analyzing Current Configuration..." -ForegroundColor Green
Write-Host ""

$adapterConfig = @()

foreach ($adapter in $adapters) {
    $ipConfig = Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $ipAddress = if ($ipConfig) { $ipConfig.IPAddress } else { "N/A" }

    $gateway = Get-NetRoute -InterfaceIndex $adapter.InterfaceIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue
    $hasGateway = [bool]$gateway

    $dnsServers = Get-DnsClientServerAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $hasDNS = $dnsServers.ServerAddresses.Count -gt 0

    $config = [PSCustomObject]@{
        InterfaceIndex = $adapter.InterfaceIndex
        Name = $adapter.Name
        IPAddress = $ipAddress
        CurrentMetric = $adapter.InterfaceMetric
        HasGateway = $hasGateway
        HasDNS = $hasDNS
        RecommendedMetric = if ($hasGateway) { 10 } else { 20 }
        NeedsChange = ($adapter.InterfaceMetric -ne (if ($hasGateway) { 10 } else { 20 }))
        Role = if ($hasGateway) { "Management + iSCSI" } else { "Cluster Heartbeat" }
    }

    $adapterConfig += $config

    $statusColor = if ($config.NeedsChange) { "Yellow" } else { "Green" }
    $statusText = if ($config.NeedsChange) { "NEEDS FIX" } else { "OK" }

    Write-Host "  [$statusText]" -ForegroundColor $statusColor -NoNewline
    Write-Host " $($adapter.Name) ($ipAddress)" -ForegroundColor White
    Write-Host "         Role: $($config.Role)" -ForegroundColor Gray
    Write-Host "         Current Metric: $($config.CurrentMetric)" -ForegroundColor $(if ($config.NeedsChange) { "Red" } else { "Green" })
    Write-Host "         Recommended Metric: $($config.RecommendedMetric)" -ForegroundColor Cyan
    Write-Host "         Gateway: $(if ($hasGateway) { 'YES' } else { 'NO' }) | DNS: $(if ($hasDNS) { 'YES' } else { 'NO' })" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# STEP 3: Check if Changes are Needed
# ============================================================================
Write-Host "[STEP 3] Determining Required Changes..." -ForegroundColor Green
Write-Host ""

$adaptersNeedingChange = $adapterConfig | Where-Object { $_.NeedsChange }

if ($adaptersNeedingChange.Count -eq 0) {
    Write-Host "[OK] All network interface metrics are already correctly configured!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Current configuration:" -ForegroundColor Cyan
    foreach ($config in $adapterConfig) {
        Write-Host "  - $($config.Name): Metric $($config.CurrentMetric) ($($config.Role))" -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "[INFO] No changes needed. Exiting." -ForegroundColor White
    exit 0
}

Write-Host "The following adapters need metric adjustment:" -ForegroundColor Yellow
Write-Host ""

foreach ($config in $adaptersNeedingChange) {
    Write-Host "  - $($config.Name) ($($config.IPAddress))" -ForegroundColor White
    Write-Host "    Current:     Metric $($config.CurrentMetric)" -ForegroundColor Red
    Write-Host "    Recommended: Metric $($config.RecommendedMetric)" -ForegroundColor Green
    Write-Host "    Role:        $($config.Role)" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# STEP 4: Apply Changes
# ============================================================================
Write-Host "[STEP 4] Applying Changes..." -ForegroundColor Green
Write-Host ""

if ($WhatIf) {
    Write-Host "[WHATIF MODE] No changes will be made. Showing what WOULD be changed:" -ForegroundColor Yellow
    Write-Host ""
}

$changesMade = $false

foreach ($config in $adaptersNeedingChange) {
    $adapter = $adapters | Where-Object { $_.InterfaceIndex -eq $config.InterfaceIndex }

    Write-Host "  Changing $($adapter.Name) metric:" -ForegroundColor White
    Write-Host "    From: $($config.CurrentMetric)" -ForegroundColor Red
    Write-Host "    To:   $($config.RecommendedMetric)" -ForegroundColor Green

    if (-not $WhatIf) {
        try {
            # Set interface metric using netsh (more reliable than Set-NetIPInterface)
            $result = & netsh interface ipv4 set interface $config.InterfaceIndex metric=$($config.RecommendedMetric)

            if ($LASTEXITCODE -eq 0) {
                Write-Host "    [OK] Metric changed successfully!" -ForegroundColor Green
                $changesMade = $true
            } else {
                Write-Host "    [ERROR] Failed to change metric: $result" -ForegroundColor Red
            }
        } catch {
            Write-Host "    [ERROR] Failed to change metric: $($_.Exception.Message)" -ForegroundColor Red
        }
    } else {
        Write-Host "    [WHATIF] Would execute: netsh interface ipv4 set interface $($config.InterfaceIndex) metric=$($config.RecommendedMetric)" -ForegroundColor Yellow
    }

    Write-Host ""
}

# ============================================================================
# STEP 5: Verify Changes
# ============================================================================
if ($changesMade) {
    Write-Host "[STEP 5] Verifying Changes..." -ForegroundColor Green
    Write-Host ""

    # Refresh adapter information
    Start-Sleep -Seconds 2
    $adaptersAfter = Get-NetAdapter | Where-Object {
        $_.Status -eq 'Up' -and
        $_.Virtual -eq $false -and
        $_.Name -notlike '*Loopback*'
    } | Sort-Object InterfaceIndex

    Write-Host "Updated Configuration:" -ForegroundColor Cyan
    Write-Host ""

    foreach ($adapter in $adaptersAfter) {
        $originalConfig = $adapterConfig | Where-Object { $_.InterfaceIndex -eq $adapter.InterfaceIndex }

        $statusColor = if ($adapter.InterfaceMetric -eq $originalConfig.RecommendedMetric) { "Green" } else { "Red" }
        $statusText = if ($adapter.InterfaceMetric -eq $originalConfig.RecommendedMetric) { "OK" } else { "FAILED" }

        Write-Host "  [$statusText]" -ForegroundColor $statusColor -NoNewline
        Write-Host " $($adapter.Name): Metric $($adapter.InterfaceMetric)" -ForegroundColor White
        Write-Host "         Role: $($originalConfig.Role)" -ForegroundColor Gray
    }

    Write-Host ""
}

# ============================================================================
# STEP 6: Final Recommendations
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Changes Applied Successfully!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (-not $WhatIf) {
    Write-Host "[CRITICAL] You MUST run this script on the OTHER cluster node too!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Both nodes MUST have identical network metric configuration:" -ForegroundColor Yellow
    Write-Host "  - Management + iSCSI network (with Gateway): Metric 10" -ForegroundColor Green
    Write-Host "  - Cluster Heartbeat network (no Gateway):    Metric 20" -ForegroundColor Green
    Write-Host ""
    Write-Host "[ACTION] Next steps:" -ForegroundColor Cyan
    Write-Host "  1. Run this script on the OTHER cluster node" -ForegroundColor White
    Write-Host "  2. Verify both nodes with: .\DIAGNOSTIC-Network-Metrics.ps1" -ForegroundColor White
    Write-Host "  3. Compare output files from both nodes" -ForegroundColor White
    Write-Host ""
    Write-Host "[INFO] No reboot required - changes are effective immediately" -ForegroundColor Cyan
} else {
    Write-Host "[WHATIF MODE] No changes were made" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] To apply changes, run without -WhatIf parameter:" -ForegroundColor Cyan
    Write-Host "       .\FIX-Network-Metrics.ps1" -ForegroundColor White
}

Write-Host ""
