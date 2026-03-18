# Diagnostic: Check if Node2 can access cluster resources
# Run this ON NODE2 (SQLNODE02)

$ErrorActionPreference = "Continue"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Node2 Cluster Access Diagnostic" -ForegroundColor Cyan
Write-Host "  Run this on SQLNODE02 (Node2)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
if ($env:COMPUTERNAME -ne "SQLNODE02") {
    Write-Host "[WARNING] This script should be run on SQLNODE02!" -ForegroundColor Red
}
Write-Host ""

# ============================================================================
# STEP 1: Check Cluster Service
# ============================================================================
Write-Host "[STEP 1] Cluster Service Status" -ForegroundColor Green
Write-Host "================================" -ForegroundColor Green
Write-Host ""

$clusterService = Get-Service -Name ClusSvc -ErrorAction SilentlyContinue

if ($clusterService) {
    Write-Host "Cluster Service Status: $($clusterService.Status)" -ForegroundColor $(if ($clusterService.Status -eq 'Running') { 'Green' } else { 'Red' })
    Write-Host "Startup Type: $($clusterService.StartType)" -ForegroundColor White

    if ($clusterService.Status -ne 'Running') {
        Write-Host ""
        Write-Host "[ERROR] Cluster service is NOT running!" -ForegroundColor Red
        Write-Host "[FIX] Run: Start-Service ClusSvc" -ForegroundColor Yellow
    }
} else {
    Write-Host "[ERROR] Cluster service not found!" -ForegroundColor Red
    Write-Host "[INFO] Has Failover Clustering feature been installed on this node?" -ForegroundColor Yellow
}

# ============================================================================
# STEP 2: Check Cluster Membership
# ============================================================================
Write-Host ""
Write-Host "[STEP 2] Cluster Membership" -ForegroundColor Green
Write-Host "============================" -ForegroundColor Green
Write-Host ""

try {
    $cluster = Get-Cluster -ErrorAction Stop
    Write-Host "[OK] Connected to cluster: $($cluster.Name)" -ForegroundColor Green
    Write-Host ""

    $nodes = Get-ClusterNode -ErrorAction Stop
    Write-Host "Cluster Nodes:" -ForegroundColor Cyan
    $nodes | Format-Table Name, State, Id -AutoSize

    $thisNode = $nodes | Where-Object { $_.Name -eq $env:COMPUTERNAME }
    if ($thisNode) {
        Write-Host ""
        Write-Host "This node ($env:COMPUTERNAME) status:" -ForegroundColor Yellow
        Write-Host "  State: $($thisNode.State)" -ForegroundColor $(if ($thisNode.State -eq 'Up') { 'Green' } else { 'Red' })

        if ($thisNode.State -ne 'Up') {
            Write-Host ""
            Write-Host "[ERROR] This node is not 'Up' in the cluster!" -ForegroundColor Red
        }
    } else {
        Write-Host ""
        Write-Host "[ERROR] This node ($env:COMPUTERNAME) is not a member of the cluster!" -ForegroundColor Red
    }
} catch {
    Write-Host "[ERROR] Cannot connect to cluster!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
}

# ============================================================================
# STEP 3: Can Node2 See Cluster Resources?
# ============================================================================
Write-Host ""
Write-Host "[STEP 3] Cluster Resources Visibility" -ForegroundColor Green
Write-Host "======================================" -ForegroundColor Green
Write-Host ""

try {
    $resources = Get-ClusterResource -ErrorAction Stop
    Write-Host "[OK] Can query cluster resources. Total resources: $($resources.Count)" -ForegroundColor Green
    Write-Host ""

    # Check for Network Name resources
    $networkNames = $resources | Where-Object { $_.ResourceType -eq 'Network Name' }
    Write-Host "Network Name resources visible from this node:" -ForegroundColor Cyan
    if ($networkNames) {
        $networkNames | Format-Table Name, State, OwnerNode -AutoSize
    } else {
        Write-Host "[ERROR] No Network Name resources visible!" -ForegroundColor Red
    }

    # Check specifically for SQL Network Name
    Write-Host ""
    $sqlNetworkName = $resources | Where-Object { $_.Name -like '*SQLFCI01*' }
    if ($sqlNetworkName) {
        Write-Host "[OK] Found SQL Network Name resource:" -ForegroundColor Green
        $sqlNetworkName | Format-Table Name, State, OwnerNode, ResourceType -AutoSize

        # Check the Name parameter
        Write-Host ""
        Write-Host "Checking 'Name' parameter of SQL Network Name resource:" -ForegroundColor Yellow
        try {
            $nameParam = Get-ClusterParameter -InputObject $sqlNetworkName[0] -Name "Name" -ErrorAction Stop
            Write-Host "  Name parameter value: '$($nameParam.Value)'" -ForegroundColor White

            if ($nameParam.Value -eq "SQLFCI01") {
                Write-Host "  [OK] Name parameter matches expected value 'SQLFCI01'" -ForegroundColor Green
            } else {
                Write-Host "  [ERROR] Name parameter does NOT match! Expected 'SQLFCI01', got '$($nameParam.Value)'" -ForegroundColor Red
            }
        } catch {
            Write-Host "  [ERROR] Cannot read Name parameter: $($_.Exception.Message)" -ForegroundColor Red
        }
    } else {
        Write-Host "[ERROR] Cannot find SQL Network Name resource containing 'SQLFCI01'!" -ForegroundColor Red
    }

} catch {
    Write-Host "[ERROR] Cannot query cluster resources!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
}

# ============================================================================
# STEP 4: SQL Server Role Visibility
# ============================================================================
Write-Host ""
Write-Host "[STEP 4] SQL Server Role Visibility" -ForegroundColor Green
Write-Host "====================================" -ForegroundColor Green
Write-Host ""

try {
    $sqlRole = Get-ClusterGroup | Where-Object { $_.Name -like '*SQL Server*' }
    if ($sqlRole) {
        Write-Host "[OK] SQL Server role visible:" -ForegroundColor Green
        $sqlRole | Format-Table Name, State, OwnerNode -AutoSize

        Write-Host ""
        Write-Host "Resources in SQL Server role:" -ForegroundColor Cyan
        Get-ClusterResource | Where-Object { $_.OwnerGroup -eq $sqlRole.Name } | Format-Table Name, State, ResourceType -AutoSize
    } else {
        Write-Host "[ERROR] SQL Server role not visible!" -ForegroundColor Red
    }
} catch {
    Write-Host "[ERROR] Cannot query cluster groups!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
}

# ============================================================================
# STEP 5: Check SQL Service Account Permissions
# ============================================================================
Write-Host ""
Write-Host "[STEP 5] Current User Context" -ForegroundColor Green
Write-Host "==============================" -ForegroundColor Green
Write-Host ""

Write-Host "Running as: $env:USERDOMAIN\$env:USERNAME" -ForegroundColor White
Write-Host ""
Write-Host "[INFO] SQL Setup must run with cluster admin permissions!" -ForegroundColor Yellow
Write-Host "Check if this account is in the local Administrators group." -ForegroundColor Yellow

# ============================================================================
# Summary
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CHECKLIST]:" -ForegroundColor Yellow
Write-Host "  [ ] Cluster service running on Node2" -ForegroundColor White
Write-Host "  [ ] Node2 state is 'Up' in cluster" -ForegroundColor White
Write-Host "  [ ] Node2 can query cluster resources (Get-ClusterResource works)" -ForegroundColor White
Write-Host "  [ ] SQL Network Name resource visible from Node2" -ForegroundColor White
Write-Host "  [ ] Name parameter of Network Name = 'SQLFCI01'" -ForegroundColor White
Write-Host "  [ ] SQL Server role visible from Node2" -ForegroundColor White
Write-Host ""
