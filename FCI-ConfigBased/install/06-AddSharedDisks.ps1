<#
.SYNOPSIS
    Adds shared storage disks to Windows Failover Cluster.

.DESCRIPTION
    Adds SQL Server disks to the cluster as resources:
    - T: drive (TempDB disk) - OPTIONAL if SharedTempDBDrive is configured
    - D: drive (Data disk)
    - L: drive (Log disk)
    - M: drive (Backup disk)
    - OPTIONAL: Witness disk (if QuorumType=NodeAndDiskMajority)

    These disks will be used by SQL Server FCI for database files.

.NOTES
    Author: István Sáfár
    Date: 2026-01-05
    Prerequisites:
    - Windows Failover Cluster created (05-CreateCluster.ps1)
    - Shared disks initialized (04-InitializeSharedStorage.ps1)
    - Run on SQLNODE1 (or current cluster owner)
    - Run as Domain Administrator
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Add Shared Disks to Cluster" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config
$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
$TempDBDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBDrive" -Default $null
$TempDBLogDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBLogDrive" -Default $null
$DataDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataDrive"
$LogDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogDrive"
$BackupDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupDrive"
$PrimaryNode = Get-ConfigValue -Config $Config -Section "Nodes" -Key "PrimaryNode"

# Quorum configuration (for optional witness disk)
$QuorumType = Get-ConfigValue -Config $Config -Section "Quorum" -Key "QuorumType"
$WitnessDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "WitnessDiskSizeGB" -Default 1

# ============================================================================
# NODE VALIDATION: Ensure this runs on Primary Node only
# ============================================================================
$currentNode = $env:COMPUTERNAME

if ($PrimaryNode -and $currentNode -ne $PrimaryNode) {
    Write-Host ""
    Write-Host "[ERROR] This script should run on the PRIMARY NODE only!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Current node:  $currentNode" -ForegroundColor Yellow
    Write-Host "  Primary node:  $PrimaryNode (from config.ini)" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Adding shared disks to cluster should be done from ONE node only." -ForegroundColor White
    Write-Host "  This ensures proper cluster resource ownership." -ForegroundColor White
    Write-Host ""
    Write-Host "  Please run this script on: $PrimaryNode" -ForegroundColor Cyan
    Write-Host ""

    $override = Read-Host "Override and continue anyway? (Type 'FORCE' to override)"
    if ($override -ne 'FORCE') {
        Write-Host "[INFO] Operation cancelled - run on $PrimaryNode instead" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "[WARNING] Overriding node validation!" -ForegroundColor Yellow
    Write-Host ""
}

Write-Host "[CONFIG] Cluster Configuration:" -ForegroundColor Cyan
Write-Host "  Cluster Name:     $ClusterName" -ForegroundColor White
if ($TempDBDrive) {
    Write-Host "  TempDB Data:      $TempDBDrive (SHARED)" -ForegroundColor Green
} else {
    Write-Host "  TempDB Data:      LOCAL (not added to cluster)" -ForegroundColor Yellow
}
if ($TempDBLogDrive) {
    Write-Host "  TempDB Log:       $TempDBLogDrive (SHARED)" -ForegroundColor Green
} else {
    Write-Host "  TempDB Log:       LOCAL (not added to cluster)" -ForegroundColor Yellow
}
Write-Host "  Data Drive:       $DataDrive" -ForegroundColor White
Write-Host "  Log Drive:        $LogDrive" -ForegroundColor White
Write-Host "  Backup Drive:     $BackupDrive" -ForegroundColor White
Write-Host "  Quorum Type:      $QuorumType" -ForegroundColor White

if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "  Witness Disk:  ENABLED (will be added to cluster)" -ForegroundColor Green
} else {
    Write-Host "  Witness Disk:  DISABLED (QuorumType=$QuorumType)" -ForegroundColor Yellow
}
Write-Host ""

# ============================================================================
# STEP 1: Verify Cluster Exists
# ============================================================================
Write-Host "[STEP 1] Verify Cluster" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $cluster = Get-Cluster -Name $ClusterName -ErrorAction Stop
    Write-Host "[OK] Cluster found: $($cluster.Name)" -ForegroundColor Green
    Write-Host "  Nodes: $($cluster.Nodes.Count)" -ForegroundColor Gray
} catch {
    Write-Host "[ERROR] Cannot find cluster: $ClusterName" -ForegroundColor Red
    Write-Host "[INFO] Run 05-CreateCluster.ps1 first" -ForegroundColor Yellow
    exit 1
}

# ============================================================================
# STEP 2: Identify Shared Disks
# ============================================================================
Write-Host "`n[STEP 2] Identify Shared Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Searching for shared disks..." -ForegroundColor Cyan
Write-Host ""

# Find TempDB disk (T:) - OPTIONAL
$tempDBDiskNumber = $null
$tempDBDisk = $null

if ($TempDBDrive) {
    $tempDBDriveLetter = $TempDBDrive.TrimEnd(':')
    $tempDBPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $tempDBDriveLetter }

    if (-not $tempDBPartition) {
        Write-Host "[ERROR] TempDB disk ($TempDBDrive) not found!" -ForegroundColor Red
        Write-Host "[INFO] Run 04-InitializeSharedStorage.ps1 first" -ForegroundColor Yellow
        exit 1
    }

    $tempDBDiskNumber = $tempDBPartition.DiskNumber
    $tempDBDisk = Get-Disk -Number $tempDBDiskNumber

    Write-Host "[OK] TempDB Data Disk Found:" -ForegroundColor Green
    Write-Host "  Drive Letter: $TempDBDrive" -ForegroundColor White
    Write-Host "  Disk Number:  $tempDBDiskNumber" -ForegroundColor White
    Write-Host "  Friendly Name: $($tempDBDisk.FriendlyName)" -ForegroundColor White
    Write-Host "  Size: $([math]::Round($tempDBDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[INFO] TempDB Data on LOCAL disk (not managed by cluster)" -ForegroundColor Yellow
    Write-Host ""
}

# Find TempDB Log disk (V:) - OPTIONAL
$tempDBLogDiskNumber = $null
$tempDBLogDisk = $null

if ($TempDBLogDrive) {
    $tempDBLogDriveLetter = $TempDBLogDrive.TrimEnd(':')
    $tempDBLogPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $tempDBLogDriveLetter }

    if (-not $tempDBLogPartition) {
        Write-Host "[ERROR] TempDB Log disk ($TempDBLogDrive) not found!" -ForegroundColor Red
        Write-Host "[INFO] Run 04-InitializeSharedStorage.ps1 first" -ForegroundColor Yellow
        exit 1
    }

    $tempDBLogDiskNumber = $tempDBLogPartition.DiskNumber
    $tempDBLogDisk = Get-Disk -Number $tempDBLogDiskNumber

    Write-Host "[OK] TempDB Log Disk Found:" -ForegroundColor Green
    Write-Host "  Drive Letter: $TempDBLogDrive" -ForegroundColor White
    Write-Host "  Disk Number:  $tempDBLogDiskNumber" -ForegroundColor White
    Write-Host "  Friendly Name: $($tempDBLogDisk.FriendlyName)" -ForegroundColor White
    Write-Host "  Size: $([math]::Round($tempDBLogDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[INFO] TempDB Log on LOCAL disk (not managed by cluster)" -ForegroundColor Yellow
    Write-Host ""
}

# Find data disk (D:)
$dataDriveLetter = $DataDrive.TrimEnd(':')
$dataPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $dataDriveLetter }

if (-not $dataPartition) {
    Write-Host "[ERROR] Data disk ($DataDrive) not found!" -ForegroundColor Red
    Write-Host "[INFO] Run 04-InitializeSharedStorage.ps1 first" -ForegroundColor Yellow
    exit 1
}

$dataDiskNumber = $dataPartition.DiskNumber
$dataDisk = Get-Disk -Number $dataDiskNumber

Write-Host "[OK] Data Disk Found:" -ForegroundColor Green
Write-Host "  Drive Letter: $DataDrive" -ForegroundColor White
Write-Host "  Disk Number:  $dataDiskNumber" -ForegroundColor White
Write-Host "  Friendly Name: $($dataDisk.FriendlyName)" -ForegroundColor White
Write-Host "  Size: $([math]::Round($dataDisk.Size / 1GB, 2)) GB" -ForegroundColor White
Write-Host ""

# Find log disk (L:)
$logDriveLetter = $LogDrive.TrimEnd(':')
$logPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $logDriveLetter }

if (-not $logPartition) {
    Write-Host "[ERROR] Log disk ($LogDrive) not found!" -ForegroundColor Red
    Write-Host "[INFO] Run 04-InitializeSharedStorage.ps1 first" -ForegroundColor Yellow
    exit 1
}

$logDiskNumber = $logPartition.DiskNumber
$logDisk = Get-Disk -Number $logDiskNumber

Write-Host "[OK] Log Disk Found:" -ForegroundColor Green
Write-Host "  Drive Letter: $LogDrive" -ForegroundColor White
Write-Host "  Disk Number:  $logDiskNumber" -ForegroundColor White
Write-Host "  Friendly Name: $($logDisk.FriendlyName)" -ForegroundColor White
Write-Host "  Size: $([math]::Round($logDisk.Size / 1GB, 2)) GB" -ForegroundColor White
Write-Host ""

# Find backup disk (M:)
$backupDriveLetter = $BackupDrive.TrimEnd(':')
$backupPartition = Get-Partition | Where-Object { $_.DriveLetter -eq $backupDriveLetter }

if (-not $backupPartition) {
    Write-Host "[ERROR] Backup disk ($BackupDrive) not found!" -ForegroundColor Red
    Write-Host "[INFO] Run 04-InitializeSharedStorage.ps1 first" -ForegroundColor Yellow
    exit 1
}

$backupDiskNumber = $backupPartition.DiskNumber
$backupDisk = Get-Disk -Number $backupDiskNumber

Write-Host "[OK] Backup Disk Found:" -ForegroundColor Green
Write-Host "  Drive Letter: $BackupDrive" -ForegroundColor White
Write-Host "  Disk Number:  $backupDiskNumber" -ForegroundColor White
Write-Host "  Friendly Name: $($backupDisk.FriendlyName)" -ForegroundColor White
Write-Host "  Size: $([math]::Round($backupDisk.Size / 1GB, 2)) GB" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 3: Check if Already in Cluster
# ============================================================================
Write-Host "[STEP 3] Check Cluster Resources" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

Write-Host "[INFO] Current cluster disks: $($clusterDisks.Count)" -ForegroundColor Cyan
if ($clusterDisks) {
    $clusterDisks | Format-Table Name, State, OwnerNode -AutoSize
}
Write-Host ""

# ============================================================================
# STEP 4: Add TempDB Disk to Cluster (OPTIONAL)
# ============================================================================
if ($TempDBDiskNumber) {
    Write-Host "[STEP 4] Add TempDB Disk ($TempDBDrive) to Cluster" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        # Check if already in cluster
        $existingTempDBDisk = $clusterDisks | Where-Object {
            $resource = $_
            $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
            if ($diskInfo) {
                $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
                $clusterDiskNumber -eq $tempDBDiskNumber
            }
        }

        if ($existingTempDBDisk) {
            Write-Host "[INFO] TempDB disk already in cluster: $($existingTempDBDisk.Name)" -ForegroundColor Yellow
        } else {
            Write-Host "[INFO] Adding TempDB disk $tempDBDiskNumber to cluster..." -ForegroundColor Cyan

            $addedTempDBDisk = Get-Disk -Number $tempDBDiskNumber | Add-ClusterDisk -ErrorAction Stop

            Write-Host "[OK] TempDB disk added to cluster: $($addedTempDBDisk.Name)" -ForegroundColor Green

            # Bring online
            Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
            Start-ClusterResource -Name $addedTempDBDisk.Name -ErrorAction Stop
            Write-Host "[OK] Disk is online" -ForegroundColor Green
        }
    } catch {
        Write-Host "[ERROR] Failed to add TempDB disk: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    Write-Host ""
} else {
    Write-Host "[STEP 4] Add TempDB Data Disk - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] TempDB Data is on LOCAL disk (not managed by cluster)" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# STEP 4.5: Add TempDB Log Disk to Cluster (OPTIONAL)
# ============================================================================
if ($tempDBLogDiskNumber) {
    Write-Host "[STEP 4.5] Add TempDB Log Disk ($TempDBLogDrive) to Cluster" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        # Check if already in cluster
        $existingTempDBLogDisk = $clusterDisks | Where-Object {
            $resource = $_
            $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
            if ($diskInfo) {
                $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
                $clusterDiskNumber -eq $tempDBLogDiskNumber
            }
        }

        if ($existingTempDBLogDisk) {
            Write-Host "[INFO] TempDB Log disk already in cluster: $($existingTempDBLogDisk.Name)" -ForegroundColor Yellow
        } else {
            Write-Host "[INFO] Adding TempDB Log disk $tempDBLogDiskNumber to cluster..." -ForegroundColor Cyan

            $addedTempDBLogDisk = Get-Disk -Number $tempDBLogDiskNumber | Add-ClusterDisk -ErrorAction Stop

            Write-Host "[OK] TempDB Log disk added to cluster: $($addedTempDBLogDisk.Name)" -ForegroundColor Green

            # Bring online
            Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
            Start-ClusterResource -Name $addedTempDBLogDisk.Name -ErrorAction Stop
            Write-Host "[OK] Disk is online" -ForegroundColor Green
        }
    } catch {
        Write-Host "[ERROR] Failed to add TempDB Log disk: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }

    Write-Host ""
} else {
    Write-Host "[STEP 4.5] Add TempDB Log Disk - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] TempDB Log is on LOCAL disk (not managed by cluster)" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# STEP 5: Add Data Disk to Cluster
# ============================================================================
Write-Host "[STEP 5] Add Data Disk ($DataDrive) to Cluster" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if already in cluster
    $existingDataDisk = $clusterDisks | Where-Object {
        $resource = $_
        $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
        if ($diskInfo) {
            $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
            $clusterDiskNumber -eq $dataDiskNumber
        }
    }

    if ($existingDataDisk) {
        Write-Host "[INFO] Data disk already in cluster: $($existingDataDisk.Name)" -ForegroundColor Yellow
    } else {
        Write-Host "[INFO] Adding data disk $dataDiskNumber to cluster..." -ForegroundColor Cyan

        $addedDataDisk = Get-Disk -Number $dataDiskNumber | Add-ClusterDisk -ErrorAction Stop

        Write-Host "[OK] Data disk added to cluster: $($addedDataDisk.Name)" -ForegroundColor Green

        # Bring online
        Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
        Start-ClusterResource -Name $addedDataDisk.Name -ErrorAction Stop
        Write-Host "[OK] Disk is online" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] Failed to add data disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 6: Add Log Disk to Cluster
# ============================================================================
Write-Host "[STEP 6] Add Log Disk ($LogDrive) to Cluster" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if already in cluster
    $existingLogDisk = $clusterDisks | Where-Object {
        $resource = $_
        $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
        if ($diskInfo) {
            $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
            $clusterDiskNumber -eq $logDiskNumber
        }
    }

    if ($existingLogDisk) {
        Write-Host "[INFO] Log disk already in cluster: $($existingLogDisk.Name)" -ForegroundColor Yellow
    } else {
        Write-Host "[INFO] Adding log disk $logDiskNumber to cluster..." -ForegroundColor Cyan

        $addedLogDisk = Get-Disk -Number $logDiskNumber | Add-ClusterDisk -ErrorAction Stop

        Write-Host "[OK] Log disk added to cluster: $($addedLogDisk.Name)" -ForegroundColor Green

        # Bring online
        Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
        Start-ClusterResource -Name $addedLogDisk.Name -ErrorAction Stop
        Write-Host "[OK] Disk is online" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] Failed to add log disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 7: Add Backup Disk to Cluster
# ============================================================================
Write-Host "[STEP 7] Add Backup Disk ($BackupDrive) to Cluster" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if already in cluster
    $existingBackupDisk = $clusterDisks | Where-Object {
        $resource = $_
        $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
        if ($diskInfo) {
            $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
            $clusterDiskNumber -eq $backupDiskNumber
        }
    }

    if ($existingBackupDisk) {
        Write-Host "[INFO] Backup disk already in cluster: $($existingBackupDisk.Name)" -ForegroundColor Yellow
    } else {
        Write-Host "[INFO] Adding backup disk $backupDiskNumber to cluster..." -ForegroundColor Cyan

        $addedBackupDisk = Get-Disk -Number $backupDiskNumber | Add-ClusterDisk -ErrorAction Stop

        Write-Host "[OK] Backup disk added to cluster: $($addedBackupDisk.Name)" -ForegroundColor Green

        # Bring online
        Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
        Start-ClusterResource -Name $addedBackupDisk.Name -ErrorAction Stop
        Write-Host "[OK] Disk is online" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] Failed to add backup disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 8: Add Witness Disk to Cluster (OPTIONAL)
# ============================================================================
if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "[STEP 8] Add Witness Disk to Cluster (Quorum Witness)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Searching for Witness disk..." -ForegroundColor Cyan
    Write-Host "[INFO] Expected size: $WitnessDiskSizeGB GB" -ForegroundColor Cyan
    Write-Host ""

    # Auto-detect BusType from Data disk (works for both iSCSI Lab and VMware Production)
    $dataDiskObj = Get-Disk -Number $dataDiskNumber
    $expectedBusType = $dataDiskObj.BusType
    Write-Host "[INFO] Detected shared storage BusType: $expectedBusType" -ForegroundColor Cyan

    # Find witness disk by size (smallest disk, typically 1 GB)
    # Exclude already added disks (Data, Log, Backup, TempDB Data, TempDB Log if shared)
    $excludedDisks = @($dataDiskNumber, $logDiskNumber, $backupDiskNumber)
    if ($TempDBDiskNumber) {
        $excludedDisks += $TempDBDiskNumber
    }
    if ($tempDBLogDiskNumber) {
        $excludedDisks += $tempDBLogDiskNumber
    }

    $allDisks = Get-Disk | Where-Object {
        $_.BusType -eq $expectedBusType -and
        $_.PartitionStyle -eq 'GPT' -and
        $_.Number -notin $excludedDisks
    }

    # Find the smallest disk (likely the witness)
    $witnessDisk = $allDisks | Sort-Object Size | Select-Object -First 1

    if (-not $witnessDisk) {
        Write-Host "[WARNING] No witness disk found!" -ForegroundColor Yellow
        Write-Host "[INFO] Skipping witness disk configuration" -ForegroundColor Yellow
        Write-Host "[INFO] You can configure quorum manually later using:" -ForegroundColor Cyan
        Write-Host "       Set-ClusterQuorum -NodeAndDiskMajority 'Cluster Disk X'" -ForegroundColor White
        Write-Host ""
    } else {
        $witnessDiskNumber = $witnessDisk.Number
        $witnessDiskSizeDisplay = [math]::Round($witnessDisk.Size / 1GB, 2)

        # Get LUN info (if available)
        $witnessLunInfo = "N/A"
        try {
            $cimDisk = Get-CimInstance -ClassName MSFT_Disk -Namespace root/Microsoft/Windows/Storage |
                Where-Object Number -eq $witnessDiskNumber
            if ($cimDisk -and $null -ne $cimDisk.ScsiTargetLun) {
                $witnessLunInfo = $cimDisk.ScsiTargetLun
            }
        } catch {
            # LUN info not available
        }

        Write-Host "[OK] Witness Disk Found:" -ForegroundColor Green
        Write-Host "  Disk Number:   $witnessDiskNumber" -ForegroundColor White
        Write-Host "  Friendly Name: $($witnessDisk.FriendlyName)" -ForegroundColor White
        Write-Host "  Size: $witnessDiskSizeDisplay GB" -ForegroundColor White
        if ($witnessLunInfo -ne "N/A") {
            Write-Host "  LUN: $witnessLunInfo (expected: LUN 4 in iSCSI LAB)" -ForegroundColor Cyan
        }
        Write-Host ""

        try {
            # Check if already in cluster
            $existingWitnessDisk = $clusterDisks | Where-Object {
                $resource = $_
                $diskInfo = Get-ClusterParameter -InputObject $resource -Name DiskIdGuid -ErrorAction SilentlyContinue
                if ($diskInfo) {
                    $clusterDiskNumber = (Get-Disk | Where-Object { $_.Guid -eq $diskInfo.Value }).Number
                    $clusterDiskNumber -eq $witnessDiskNumber
                }
            }

            if ($existingWitnessDisk) {
                Write-Host "[INFO] Witness disk already in cluster: $($existingWitnessDisk.Name)" -ForegroundColor Yellow
            } else {
                Write-Host "[INFO] Adding witness disk $witnessDiskNumber to cluster..." -ForegroundColor Cyan

                $addedWitnessDisk = Get-Disk -Number $witnessDiskNumber | Add-ClusterDisk -ErrorAction Stop

                Write-Host "[OK] Witness disk added to cluster: $($addedWitnessDisk.Name)" -ForegroundColor Green

                # Bring online
                Write-Host "[INFO] Bringing disk online..." -ForegroundColor Cyan
                Start-ClusterResource -Name $addedWitnessDisk.Name -ErrorAction Stop
                Write-Host "[OK] Disk is online" -ForegroundColor Green

                # Configure as quorum witness
                Write-Host "[INFO] Configuring as quorum witness..." -ForegroundColor Cyan
                Set-ClusterQuorum -NodeAndDiskMajority $addedWitnessDisk.Name -ErrorAction Stop
                Write-Host "[OK] Quorum configured: NodeAndDiskMajority" -ForegroundColor Green
            }
        } catch {
            Write-Host "[ERROR] Failed to add witness disk: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "[WARNING] Continuing without witness disk..." -ForegroundColor Yellow
        }
    }

    Write-Host ""
} else {
    Write-Host "[STEP 8] Add Witness Disk - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] Witness disk not configured (QuorumType=$QuorumType)" -ForegroundColor Cyan
    Write-Host "[INFO] File share witness or other quorum type will be used" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# STEP 9: Verify Cluster Disks
# ============================================================================
Write-Host "[STEP 9] Verify Cluster Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$finalClusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

Write-Host "[INFO] Total cluster disks: $($finalClusterDisks.Count)" -ForegroundColor Cyan
Write-Host ""
$finalClusterDisks | Format-Table Name, State, OwnerNode, ResourceType -AutoSize

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Shared Disks Added Successfully!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[CLUSTER DISKS]:" -ForegroundColor Cyan
if ($TempDBDrive) {
    Write-Host "  TempDB Data ($TempDBDrive):     [OK] Online" -ForegroundColor White
}
if ($TempDBLogDrive) {
    Write-Host "  TempDB Log ($TempDBLogDrive):      [OK] Online" -ForegroundColor White
}
Write-Host "  Data Disk ($DataDrive):        [OK] Online" -ForegroundColor White
Write-Host "  Log Disk ($LogDrive):          [OK] Online" -ForegroundColor White
Write-Host "  Backup Disk ($BackupDrive):    [OK] Online" -ForegroundColor White

if ($QuorumType -eq "NodeAndDiskMajority") {
    # Check if witness disk was added
    $witnessResource = Get-ClusterQuorum -ErrorAction SilentlyContinue | Select-Object -ExpandProperty QuorumResource
    if ($witnessResource) {
        Write-Host "  Witness Disk:               [OK] Online (Quorum)" -ForegroundColor Green
    } else {
        Write-Host "  Witness Disk:               [WARNING] Not configured" -ForegroundColor Yellow
    }
}
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  STEP 1 (CRITICAL): Grant CNO permissions on DC" -ForegroundColor Red
Write-Host "    Switch to Domain Controller and run:" -ForegroundColor White
Write-Host "    cd C:\SQLFCIToolkit\FCI-ConfigBased\dc" -ForegroundColor Cyan
Write-Host "    .\06-GrantCNO-CreateComputerObjects.ps1" -ForegroundColor Cyan
Write-Host "    (Required for SQL FCI installation!)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  STEP 2: Install SQL Server FCI on SQLNODE1" -ForegroundColor White
Write-Host "    .\07-InstallFCI.ps1 -Phase CreateFCI" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] The SQL setup will use these disks for:" -ForegroundColor Cyan
if ($TempDBDrive) {
    Write-Host "  $TempDBDrive → TempDB data files (SQLTempDB)" -ForegroundColor White
}
if ($TempDBLogDrive) {
    Write-Host "  $TempDBLogDrive → TempDB log file (SQLTempDBLog)" -ForegroundColor White
}
Write-Host "  $DataDrive → Data files (SQLData)" -ForegroundColor White
Write-Host "  $LogDrive → Log files (SQLLog)" -ForegroundColor White
Write-Host "  $BackupDrive → Backup files (SQLBackup)" -ForegroundColor White
Write-Host ""
Write-Host "[VERIFY] Check in Failover Cluster Manager:" -ForegroundColor Cyan
Write-Host "  Failover Cluster Manager → $ClusterName → Storage → Disks" -ForegroundColor White
Write-Host ""
