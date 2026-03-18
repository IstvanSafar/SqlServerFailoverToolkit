<#
.SYNOPSIS
    Diagnoses why SQL Server FCI installation cannot see cluster disks.

.DESCRIPTION
    Checks:
    1. Cluster status and nodes
    2. Cluster disk resources (Physical Disk type)
    3. Local disk visibility (D:, L:, M:)
    4. Available Storage group contents
    5. Why SQL setup might not see disks

.NOTES
    Author: István Sáfár
    Date: 2025-01-XX
    Run on: Node1 (primary node)

    Use this when SQL Server setup shows:
    - "Available Storage is reserved by Windows Failover Clustering"
    - Cannot select disks in setup wizard
    - Disks show as offline in Server Manager
#>

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Cluster Disks Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Import config
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$InstallDir = Split-Path -Parent $ScriptDir
$RootDir = Split-Path -Parent $InstallDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
$DataDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataDrive"
$LogDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogDrive"
$BackupDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupDrive"

Write-Host "[CONFIG]" -ForegroundColor Cyan
Write-Host "  Cluster:     $ClusterName" -ForegroundColor White
Write-Host "  Data Drive:  $DataDrive" -ForegroundColor White
Write-Host "  Log Drive:   $LogDrive" -ForegroundColor White
Write-Host "  Backup Drive: $BackupDrive" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Check Cluster Status
# ============================================================================
Write-Host "[STEP 1] Cluster Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $cluster = Get-Cluster -Name $ClusterName -ErrorAction Stop
    Write-Host "[OK] Cluster is running: $($cluster.Name)" -ForegroundColor Green
    Write-Host "  Nodes: $($cluster.Nodes.Count)" -ForegroundColor White

    foreach ($node in $cluster.Nodes) {
        Write-Host "    - $($node.Name) [$($node.State)]" -ForegroundColor Gray
    }
    Write-Host ""
} catch {
    Write-Host "[ERROR] Cannot access cluster: $ClusterName" -ForegroundColor Red
    Write-Host "  Error: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[FIX] Run 05-CreateCluster.ps1 to recreate cluster" -ForegroundColor Cyan
    exit 1
}

# ============================================================================
# STEP 2: Check Cluster Resource Groups
# ============================================================================
Write-Host "[STEP 2] Cluster Resource Groups" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$groups = Get-ClusterGroup -ErrorAction SilentlyContinue

if ($groups) {
    Write-Host "[INFO] Found $($groups.Count) resource group(s):" -ForegroundColor Cyan
    Write-Host ""
    $groups | Format-Table Name, State, OwnerNode, GroupType -AutoSize
    Write-Host ""
} else {
    Write-Host "[WARNING] No resource groups found" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 3: Check Cluster Disk Resources
# ============================================================================
Write-Host "[STEP 3] Cluster Disk Resources" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

if ($clusterDisks) {
    Write-Host "[OK] Found $($clusterDisks.Count) cluster disk(s):" -ForegroundColor Green
    Write-Host ""

    foreach ($disk in $clusterDisks) {
        Write-Host "  Disk: $($disk.Name)" -ForegroundColor White
        Write-Host "    State:      $($disk.State)" -ForegroundColor $(if ($disk.State -eq 'Online') { 'Green' } else { 'Yellow' })
        Write-Host "    Owner Node: $($disk.OwnerNode)" -ForegroundColor Gray
        Write-Host "    Group:      $($disk.OwnerGroup)" -ForegroundColor Gray

        # Get disk GUID
        $diskGuid = Get-ClusterParameter -InputObject $disk -Name DiskIdGuid -ErrorAction SilentlyContinue
        if ($diskGuid) {
            $localDisk = Get-Disk | Where-Object { $_.Guid -eq $diskGuid.Value }
            if ($localDisk) {
                $partition = Get-Partition -DiskNumber $localDisk.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter }
                if ($partition) {
                    Write-Host "    Drive:      $($partition.DriveLetter):" -ForegroundColor Cyan
                    Write-Host "    Size:       $([math]::Round($localDisk.Size / 1GB, 2)) GB" -ForegroundColor Gray
                }
            }
        }
        Write-Host ""
    }
} else {
    Write-Host "[ERROR] NO CLUSTER DISKS FOUND!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  THIS IS THE PROBLEM!" -ForegroundColor Yellow
    Write-Host "  SQL Server setup cannot see disks because they are NOT added to the cluster." -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 4: Check Local Disk Visibility
# ============================================================================
Write-Host "[STEP 4] Local Disk Visibility" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Checking expected drives ($DataDrive, $LogDrive, $BackupDrive)..." -ForegroundColor Cyan
Write-Host ""

# Check data drive
$dataDriveLetter = $DataDrive.TrimEnd(':')
$dataPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $dataDriveLetter }

if ($dataPartition) {
    $dataDisk = Get-Disk -Number $dataPartition.DiskNumber
    Write-Host "[OK] Data Drive ($DataDrive) is visible locally" -ForegroundColor Green
    Write-Host "  Disk Number: $($dataPartition.DiskNumber)" -ForegroundColor White
    Write-Host "  Size:        $([math]::Round($dataDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "  Label:       $((Get-Volume -DriveLetter $dataDriveLetter).FileSystemLabel)" -ForegroundColor White

    # Check if writeable
    $testFile = "$DataDrive\test_write_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
    try {
        "Test" | Out-File -FilePath $testFile -ErrorAction Stop
        Remove-Item -Path $testFile -Force -ErrorAction SilentlyContinue
        Write-Host "  Writable:    YES" -ForegroundColor Green
    } catch {
        Write-Host "  Writable:    NO" -ForegroundColor Red
    }
    Write-Host ""
} else {
    Write-Host "[ERROR] Data Drive ($DataDrive) NOT FOUND!" -ForegroundColor Red
    Write-Host ""
}

# Check log drive
$logDriveLetter = $LogDrive.TrimEnd(':')
$logPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $logDriveLetter }

if ($logPartition) {
    $logDisk = Get-Disk -Number $logPartition.DiskNumber
    Write-Host "[OK] Log Drive ($LogDrive) is visible locally" -ForegroundColor Green
    Write-Host "  Disk Number: $($logPartition.DiskNumber)" -ForegroundColor White
    Write-Host "  Size:        $([math]::Round($logDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "  Label:       $((Get-Volume -DriveLetter $logDriveLetter).FileSystemLabel)" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[ERROR] Log Drive ($LogDrive) NOT FOUND!" -ForegroundColor Red
    Write-Host ""
}

# Check backup drive
$backupDriveLetter = $BackupDrive.TrimEnd(':')
$backupPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $backupDriveLetter }

if ($backupPartition) {
    $backupDisk = Get-Disk -Number $backupPartition.DiskNumber
    Write-Host "[OK] Backup Drive ($BackupDrive) is visible locally" -ForegroundColor Green
    Write-Host "  Disk Number: $($backupPartition.DiskNumber)" -ForegroundColor White
    Write-Host "  Size:        $([math]::Round($backupDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "  Label:       $((Get-Volume -DriveLetter $backupDriveLetter).FileSystemLabel)" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[ERROR] Backup Drive ($BackupDrive) NOT FOUND!" -ForegroundColor Red
    Write-Host ""
}

# ============================================================================
# STEP 5: Check "Available Storage" Group
# ============================================================================
Write-Host "[STEP 5] Available Storage Group" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$availStorage = Get-ClusterGroup -Name "Available Storage" -ErrorAction SilentlyContinue

if ($availStorage) {
    Write-Host "[OK] Available Storage group exists" -ForegroundColor Green
    Write-Host "  State:      $($availStorage.State)" -ForegroundColor White
    Write-Host "  Owner Node: $($availStorage.OwnerNode)" -ForegroundColor White
    Write-Host ""

    # Check resources in this group
    $storageResources = Get-ClusterResource | Where-Object { $_.OwnerGroup -eq "Available Storage" }

    if ($storageResources) {
        Write-Host "  Resources in Available Storage:" -ForegroundColor Cyan
        foreach ($res in $storageResources) {
            Write-Host "    - $($res.Name) [$($res.State)]" -ForegroundColor White
        }
        Write-Host ""
    } else {
        Write-Host "[WARNING] Available Storage group is EMPTY!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  THIS IS WHY SQL setup shows:" -ForegroundColor Yellow
        Write-Host "    'Available Storage is reserved by Windows Failover Clustering'" -ForegroundColor Red
        Write-Host "    'and cannot be used as SQL group'" -ForegroundColor Red
        Write-Host ""
        Write-Host "  The group EXISTS but has NO DISKS in it!" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[WARNING] Available Storage group does not exist" -ForegroundColor Yellow
    Write-Host "  This group is created when you add disks to cluster" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# DIAGNOSIS SUMMARY
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSIS SUMMARY" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$hasClusterDisks = $clusterDisks -and $clusterDisks.Count -gt 0
$hasLocalDisks = $dataPartition -and $logPartition -and $backupPartition

if ($hasClusterDisks) {
    Write-Host "[OK] Cluster disks are configured!" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Cluster disks:  $($clusterDisks.Count) disk(s)" -ForegroundColor Green
    Write-Host "  Local disks:    $(if ($hasLocalDisks) { 'All present' } else { 'Missing' })" -ForegroundColor $(if ($hasLocalDisks) { 'Green' } else { 'Red' })
    Write-Host ""
    Write-Host "[NEXT STEP] Try SQL Server FCI installation:" -ForegroundColor Cyan
    Write-Host "  .\07-InstallFCI.ps1 -Phase CreateFCI" -ForegroundColor White
    Write-Host ""
    Write-Host "  OR manually via SQL Server setup GUI:" -ForegroundColor Cyan
    Write-Host "    - Select 'Available Storage' as cluster resource group" -ForegroundColor White
    Write-Host "    - Select disks from the list" -ForegroundColor White
    Write-Host ""

} elseif ($hasLocalDisks -and -not $hasClusterDisks) {
    Write-Host "[PROBLEM IDENTIFIED]" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Local disks:    YES ($DataDrive, $LogDrive, $BackupDrive exist)" -ForegroundColor Green
    Write-Host "  Cluster disks:  NO (not added to cluster)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ROOT CAUSE]" -ForegroundColor Yellow
    Write-Host "  Disks are formatted locally but NOT added to cluster." -ForegroundColor White
    Write-Host ""
    Write-Host "  This typically happens when:" -ForegroundColor Cyan
    Write-Host "    1. You restored a snapshot taken BEFORE running 06-AddSharedDisks.ps1" -ForegroundColor White
    Write-Host "    2. The cluster configuration was reset" -ForegroundColor White
    Write-Host "    3. The 06-AddSharedDisks.ps1 script was skipped" -ForegroundColor White
    Write-Host ""
    Write-Host "[FIX] Run this script to add disks to cluster:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  .\06-AddSharedDisks.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "  This will:" -ForegroundColor Gray
    Write-Host "    - Add $DataDrive (Data) to cluster" -ForegroundColor Gray
    Write-Host "    - Add $LogDrive (Log) to cluster" -ForegroundColor Gray
    Write-Host "    - Add $BackupDrive (Backup) to cluster" -ForegroundColor Gray
    Write-Host "    - Bring all disks online in 'Available Storage' group" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  After running it, the SQL setup will see the disks!" -ForegroundColor Green
    Write-Host ""

} else {
    Write-Host "[ERROR] Both local AND cluster disks are missing!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Local disks:    NO" -ForegroundColor Red
    Write-Host "  Cluster disks:  NO" -ForegroundColor Red
    Write-Host ""
    Write-Host "[FIX] Run these scripts in order:" -ForegroundColor Cyan
    Write-Host "  1. .\04-InitializeSharedStorage.ps1  (formats local disks)" -ForegroundColor White
    Write-Host "  2. .\06-AddSharedDisks.ps1           (adds to cluster)" -ForegroundColor White
    Write-Host ""
}

Write-Host ""
