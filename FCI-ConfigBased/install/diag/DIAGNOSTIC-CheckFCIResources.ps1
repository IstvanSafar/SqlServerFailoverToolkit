# SQL FCI AddNode Failure Diagnostic Script
# Run this on SQLNODE1 (SQLNODE01) to diagnose the AddNode failure

$ErrorActionPreference = "Continue"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL FCI Resource Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[STEP 1] Cluster Network Name Resources" -ForegroundColor Green
Write-Host "=========================================" -ForegroundColor Green
Write-Host ""

$networkNameResources = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Network Name' }

if ($networkNameResources) {
    Write-Host "Found $($networkNameResources.Count) Network Name resource(s):" -ForegroundColor Yellow
    $networkNameResources | Format-Table Name, State, OwnerNode, ResourceType -AutoSize
} else {
    Write-Host "[ERROR] No Network Name resources found!" -ForegroundColor Red
}

Write-Host ""
Write-Host "[STEP 2] SQL Server Resources" -ForegroundColor Green
Write-Host "=============================" -ForegroundColor Green
Write-Host ""

$sqlResources = Get-ClusterResource | Where-Object { $_.Name -like '*SQL Server*' }

if ($sqlResources) {
    Write-Host "Found $($sqlResources.Count) SQL Server resource(s):" -ForegroundColor Yellow
    $sqlResources | Format-Table Name, State, OwnerNode, ResourceType -AutoSize
} else {
    Write-Host "[ERROR] No SQL Server resources found!" -ForegroundColor Red
}

Write-Host ""
Write-Host "[STEP 3] All Cluster Resources" -ForegroundColor Green
Write-Host "==============================" -ForegroundColor Green
Write-Host ""

Get-ClusterResource | Format-Table Name, State, OwnerNode, ResourceType -AutoSize

Write-Host ""
Write-Host "[STEP 4] SQL Server Role (Cluster Group)" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

$sqlRole = Get-ClusterGroup | Where-Object { $_.Name -like '*SQL Server*' }

if ($sqlRole) {
    Write-Host "Found SQL Server role:" -ForegroundColor Yellow
    $sqlRole | Format-Table Name, State, OwnerNode -AutoSize

    Write-Host ""
    Write-Host "Resources in SQL Server role:" -ForegroundColor Yellow
    Get-ClusterResource | Where-Object { $_.OwnerGroup -eq $sqlRole.Name } | Format-Table Name, State, ResourceType -AutoSize
} else {
    Write-Host "[ERROR] No SQL Server role found!" -ForegroundColor Red
}

Write-Host ""
Write-Host "[STEP 5] Check for SQLFCI01 Resource" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green
Write-Host ""

$targetResource = Get-ClusterResource | Where-Object { $_.Name -eq 'SQLFCI01' }

if ($targetResource) {
    Write-Host "[OK] Found resource 'SQLFCI01':" -ForegroundColor Green
    $targetResource | Format-List Name, State, OwnerNode, ResourceType, OwnerGroup

    Write-Host ""
    Write-Host "Resource parameters:" -ForegroundColor Cyan
    Get-ClusterParameter -InputObject $targetResource | Format-Table Name, Value -AutoSize
} else {
    Write-Host "[ERROR] Resource 'SQLFCI01' NOT FOUND!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Possible Network Name resources:" -ForegroundColor Yellow
    Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Network Name' } | ForEach-Object {
        Write-Host "  - $($_.Name) (State: $($_.State), OwnerGroup: $($_.OwnerGroup))" -ForegroundColor White
    }
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Complete" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[NEXT STEP]:" -ForegroundColor Yellow
Write-Host "  Send the output of this script to troubleshoot the AddNode failure." -ForegroundColor White
Write-Host ""
