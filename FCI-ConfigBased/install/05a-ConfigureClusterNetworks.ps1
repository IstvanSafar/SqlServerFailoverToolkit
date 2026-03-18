<#
.SYNOPSIS
    Configures Windows Failover Cluster network roles and metrics.

.DESCRIPTION
    OPTIONAL script to configure cluster network settings after cluster creation.

    This script is NOT required - Windows automatically detects networks.
    Use this script to GUARANTEE correct network configuration for SQL FCI.

    What this script does:
    - Renames cluster networks to descriptive names (Heartbeat, Management)
    - Sets network roles (ClusterOnly vs ClusterAndClient)
    - Sets network metrics (priority for cluster communication)

    Microsoft Best Practice:
    - Heartbeat network (no Gateway): ClusterOnly, lower metric (higher priority)
    - Management network (with Gateway): ClusterAndClient, higher metric

.NOTES
    Author: István Sáfár
    Date: 2026-01-03
    Run on: Node1 (primary node) ONLY
    Run AFTER: 05-CreateCluster.ps1
    Run BEFORE: 06-AddSharedDisks.ps1

.EXAMPLE
    .\05a-ConfigureClusterNetworks.ps1

    Automatically detects and configures cluster networks.

.EXAMPLE
    .\05a-ConfigureClusterNetworks.ps1 -WhatIf

    Shows what would be changed without making actual changes.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$WhatIf
)

$ErrorActionPreference = "Stop"

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Configure Cluster Networks" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Check if cluster exists
# ============================================================================

Write-Host "[STEP 1] Checking cluster status..." -ForegroundColor Yellow
Write-Host ""

try {
    Import-Module FailoverClusters -ErrorAction Stop
    $cluster = Get-Cluster -ErrorAction Stop
    Write-Host "[OK] Cluster found: $($cluster.Name)" -ForegroundColor Green
    Write-Host ""
} catch {
    Write-Host "[ERROR] Cannot access cluster!" -ForegroundColor Red
    Write-Host "[ERROR] Run 05-CreateCluster.ps1 first to create the cluster" -ForegroundColor Red
    Write-Host ""
    exit 1
}

# ============================================================================
# Get current cluster networks
# ============================================================================

Write-Host "[STEP 2] Detecting cluster networks..." -ForegroundColor Yellow
Write-Host ""

$clusterNetworks = Get-ClusterNetwork

if (-not $clusterNetworks) {
    Write-Host "[ERROR] No cluster networks found!" -ForegroundColor Red
    exit 1
}

Write-Host "Found $($clusterNetworks.Count) cluster network(s):" -ForegroundColor Cyan
$clusterNetworks | Format-Table Name, Address, Role, Metric, State -AutoSize
Write-Host ""

# ============================================================================
# Detect network roles based on Gateway presence
# ============================================================================

Write-Host "[STEP 3] Analyzing network configurations..." -ForegroundColor Yellow
Write-Host ""

$networkConfigs = @()

foreach ($network in $clusterNetworks) {
    # Get network adapters on this cluster network
    $adapters = Get-ClusterNetworkInterface | Where-Object { $_.Network -eq $network.Name }

    # Check if any adapter on this network has a default gateway
    $hasGateway = $false

    foreach ($adapter in $adapters) {
        $adapterIP = $adapter.Address

        # Find matching Windows network adapter
        $winAdapter = Get-NetIPAddress -IPAddress $adapterIP -ErrorAction SilentlyContinue

        if ($winAdapter) {
            $route = Get-NetRoute -InterfaceIndex $winAdapter.InterfaceIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue
            if ($route) {
                $hasGateway = $true
                break
            }
        }
    }

    # Determine role based on Gateway presence
    if ($hasGateway) {
        # Management network (has Gateway) - for cluster + client traffic
        $recommendedName = "Management"
        $recommendedRole = "ClusterAndClient"
        $recommendedMetric = 20  # Higher metric = lower priority (clients can tolerate latency)
        $purpose = "Cluster + Client + iSCSI traffic"
    } else {
        # Heartbeat network (no Gateway) - dedicated cluster-only
        $recommendedName = "Heartbeat"
        $recommendedRole = "ClusterOnly"
        $recommendedMetric = 10  # Lower metric = higher priority (fast failover detection)
        $purpose = "Cluster heartbeat only (isolated)"
    }

    $networkConfigs += [PSCustomObject]@{
        CurrentName = $network.Name
        CurrentRole = $network.Role
        CurrentMetric = $network.Metric
        Subnet = $network.Address
        HasGateway = $hasGateway
        RecommendedName = $recommendedName
        RecommendedRole = $recommendedRole
        RecommendedMetric = $recommendedMetric
        Purpose = $purpose
        NeedsChange = ($network.Name -ne $recommendedName -or
                       $network.Role -ne $recommendedRole -or
                       $network.Metric -ne $recommendedMetric)
    }
}

# Display analysis
Write-Host "Network Analysis:" -ForegroundColor Cyan
Write-Host ""

foreach ($config in $networkConfigs) {
    $statusColor = if ($config.NeedsChange) { "Yellow" } else { "Green" }
    $statusText = if ($config.NeedsChange) { "NEEDS CONFIGURATION" } else { "OK" }

    Write-Host "[$statusText]" -ForegroundColor $statusColor -NoNewline
    Write-Host " $($config.Subnet)" -ForegroundColor White
    Write-Host "  Current:     $($config.CurrentName) | Role: $($config.CurrentRole) | Metric: $($config.CurrentMetric)" -ForegroundColor Gray
    Write-Host "  Recommended: $($config.RecommendedName) | Role: $($config.RecommendedRole) | Metric: $($config.RecommendedMetric)" -ForegroundColor Cyan
    Write-Host "  Purpose:     $($config.Purpose)" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# Check if changes needed
# ============================================================================

$networksNeedingChange = $networkConfigs | Where-Object { $_.NeedsChange }

if ($networksNeedingChange.Count -eq 0) {
    Write-Host "[OK] All cluster networks are already correctly configured!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Current configuration matches Microsoft Best Practices:" -ForegroundColor Cyan
    foreach ($config in $networkConfigs) {
        Write-Host "  - $($config.RecommendedName) ($($config.Subnet)): $($config.RecommendedRole), Metric $($config.RecommendedMetric)" -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "[INFO] No changes needed. Exiting." -ForegroundColor White
    exit 0
}

# ============================================================================
# Apply changes
# ============================================================================

Write-Host "[STEP 4] Applying cluster network configuration..." -ForegroundColor Yellow
Write-Host ""

if ($WhatIf) {
    Write-Host "[WHATIF MODE] No changes will be made. Showing what WOULD be changed:" -ForegroundColor Yellow
    Write-Host ""
}

$changesMade = $false

foreach ($config in $networksNeedingChange) {
    $network = Get-ClusterNetwork | Where-Object { $_.Address -eq $config.Subnet }

    Write-Host "Configuring network: $($config.Subnet)" -ForegroundColor White
    Write-Host "  Name:   $($config.CurrentName) → $($config.RecommendedName)" -ForegroundColor Cyan
    Write-Host "  Role:   $($config.CurrentRole) → $($config.RecommendedRole)" -ForegroundColor Cyan
    Write-Host "  Metric: $($config.CurrentMetric) → $($config.RecommendedMetric)" -ForegroundColor Cyan

    if (-not $WhatIf) {
        try {
            # Update network properties
            $network.Name = $config.RecommendedName
            $network.Role = $config.RecommendedRole
            $network.Metric = $config.RecommendedMetric

            Write-Host "  [OK] Network configured successfully!" -ForegroundColor Green
            $changesMade = $true
        } catch {
            Write-Host "  [ERROR] Failed to configure network: $($_.Exception.Message)" -ForegroundColor Red
        }
    } else {
        Write-Host "  [WHATIF] Would execute network configuration" -ForegroundColor Yellow
    }

    Write-Host ""
}

# ============================================================================
# Verify changes
# ============================================================================

if ($changesMade) {
    Write-Host "[STEP 5] Verifying changes..." -ForegroundColor Yellow
    Write-Host ""

    Start-Sleep -Seconds 2

    $updatedNetworks = Get-ClusterNetwork | Sort-Object Metric

    Write-Host "Updated Cluster Networks:" -ForegroundColor Cyan
    $updatedNetworks | Format-Table Name, Address, Role, Metric, State -AutoSize
    Write-Host ""
}

# ============================================================================
# Summary
# ============================================================================

Write-Host "========================================" -ForegroundColor Green
Write-Host "  Cluster Networks Configured!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

if (-not $WhatIf) {
    Write-Host "Network configuration summary:" -ForegroundColor Cyan

    foreach ($config in $networkConfigs) {
        $icon = if ($config.RecommendedRole -eq "ClusterOnly") { "⚡" } else { "🌐" }
        Write-Host "  $icon $($config.RecommendedName) ($($config.Subnet))" -ForegroundColor White
        Write-Host "     Role: $($config.RecommendedRole)" -ForegroundColor Gray
        Write-Host "     Metric: $($config.RecommendedMetric) ($(if($config.RecommendedMetric -lt 15){"Higher priority"}else{"Lower priority"}))" -ForegroundColor Gray
        Write-Host "     Purpose: $($config.Purpose)" -ForegroundColor Gray
        Write-Host ""
    }

    Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
    Write-Host "  1. Add shared disks to cluster:" -ForegroundColor White
    Write-Host "     .\06-AddSharedDisks.ps1" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  2. Grant CNO permissions (on DC):" -ForegroundColor White
    Write-Host "     cd ..\dc" -ForegroundColor Cyan
    Write-Host "     .\06-GrantCNO-CreateComputerObjects.ps1" -ForegroundColor Cyan
    Write-Host ""
} else {
    Write-Host "[WHATIF MODE] No changes were made" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] To apply changes, run without -WhatIf parameter:" -ForegroundColor Cyan
    Write-Host "       .\05a-ConfigureClusterNetworks.ps1" -ForegroundColor White
}

Write-Host ""
