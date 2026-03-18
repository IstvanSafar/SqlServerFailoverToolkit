<#
.SYNOPSIS
    Initializes shared storage disks for SQL Server FCI.

.DESCRIPTION
    Phase 2 of FCI deployment:
    - TempDB Data Disk (T:) - TempDB data files
    - TempDB Log Disk (V:) - TempDB log file
    - Data Disk (D:) - SQL data files
    - Log Disk (L:) - SQL log files
    - Backup Disk (M:) - SQL backups
    - OPTIONAL: Witness Disk (~1 GB) - Cluster quorum (if QuorumType=NodeAndDiskMajority)
    - Initializes disks (GPT partition style)
    - Creates partitions and formats volumes
    - Assigns drive letters
    - Creates SQL Server folder structure

.NOTES
    Author: István Sáfár
    Date: 2025-11-05
    Prerequisites:
    - 5-6 shared disks accessible from both nodes (6th disk optional for quorum witness)
    - Failover Clustering feature installed
    - Both nodes joined to domain
    - Run as Domain Administrator

    WARNING: This script will format disks! Verify disk numbers carefully!

    Run this on ONE node only (typically Node1)
#>

$ErrorActionPreference = "Stop"

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  FCI Shared Storage Initialization" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host '[IMPORTANT]:' -ForegroundColor Red
Write-Host '  This script should be run on ONE NODE ONLY!' -ForegroundColor Yellow
Write-Host '  Typically run on SQLNODE1 (first node)' -ForegroundColor Yellow
Write-Host '  After initialization, both nodes will see the formatted disks' -ForegroundColor Yellow
Write-Host ""

Write-Host "[WARNING] This script will initialize and format shared disks!" -ForegroundColor Yellow
Write-Host "[WARNING] All data on target disks will be lost!" -ForegroundColor Yellow
Write-Host ""

# Check if target drive letters already exist (safety check)
$existingDrives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Name -in @('D', 'L', 'M') }
if ($existingDrives) {
    Write-Host "[WARNING] Target drive letters already exist on this system:" -ForegroundColor Yellow
    $existingDrives | ForEach-Object {
        $volume = Get-Volume -DriveLetter $_.Name -ErrorAction SilentlyContinue
        if ($volume) {
            Write-Host "  $($_.Name): $($volume.FileSystemLabel) - $([math]::Round($volume.Size / 1GB, 2)) GB ($($volume.FileSystem))" -ForegroundColor Yellow
        }
    }
    Write-Host ""
    Write-Host "[INFO] This usually means:" -ForegroundColor Cyan
    Write-Host "  1. Storage was already initialized (possibly on another node)" -ForegroundColor White
    Write-Host "  2. You are running this script on the SECOND node (not recommended)" -ForegroundColor White
    Write-Host "  3. Local disks are using these drive letters (conflict)" -ForegroundColor White
    Write-Host ""
    $continueAnyway = Read-Host "Continue anyway and re-initialize? (Type 'YES' to force)"
    if ($continueAnyway -ne 'YES') {
        Write-Host "[INFO] Operation cancelled - disks NOT modified" -ForegroundColor Green
        exit 0
    }
    Write-Host ""
}

$proceed = Read-Host "Continue with disk initialization? (Type 'YES' to proceed)"
if ($proceed -ne 'YES') {
    Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
    exit 0
}

# Read config - automatic hierarchical merge (root + local)
$config = Get-Config

# Read quorum configuration to determine if witness disk is needed
$QuorumType = Get-ConfigValue -Config $config -Section "Quorum" -Key "QuorumType"

Write-Host ""
if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "[INFO] Quorum Type: NodeAndDiskMajority" -ForegroundColor Cyan
    Write-Host "[INFO] A 4th disk (Witness, ~1 GB) will be configured for cluster quorum" -ForegroundColor Cyan
} else {
    Write-Host "[INFO] Quorum Type: $QuorumType" -ForegroundColor Cyan
    Write-Host "[INFO] No witness disk will be configured (file share or cloud witness)" -ForegroundColor Cyan
}
Write-Host ""

# ============================================================================
# NODE VALIDATION: Ensure this runs on Primary Node only
# ============================================================================
$currentNode = $env:COMPUTERNAME
$primaryNode = Get-ConfigValue -Config $config -Section "Nodes" -Key "PrimaryNode"
$node1 = Get-ConfigValue -Config $config -Section "Nodes" -Key "Node1"

if ($primaryNode -and $currentNode -ne $primaryNode) {
    Write-Host ""
    Write-Host "[ERROR] This script should run on the PRIMARY NODE only!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Current node:  $currentNode" -ForegroundColor Yellow
    Write-Host "  Primary node:  $primaryNode (from config.ini)" -ForegroundColor Green
    Write-Host ""
    Write-Host "  This script initializes SHARED storage and should only run ONCE." -ForegroundColor White
    Write-Host "  After initialization, both nodes will see the formatted disks." -ForegroundColor White
    Write-Host ""
    Write-Host "  Please run this script on: $primaryNode" -ForegroundColor Cyan
    Write-Host ""

    $override = Read-Host "Override and continue anyway? (Type 'FORCE' to override)"
    if ($override -ne 'FORCE') {
        Write-Host "[INFO] Operation cancelled - run on $primaryNode instead" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "[WARNING] Overriding node validation - proceeding at your own risk!" -ForegroundColor Yellow
    Write-Host ""
}

# TempDB disk config (check if SHARED - if LocalTempDBDrive doesn't exist, TempDB is SHARED)
$tempDBDrive = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBDrive" -Default $null
$tempDBLabel = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBLabel" -Default "SQL_TempDB"

# TempDB log disk config
$tempDBLogDrive = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBLogDrive" -Default $null
$tempDBLogLabel = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBLogLabel" -Default "SQL_TempDBLog"

# Data disk config
$dataDrive = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedDataDrive"
$dataLabel = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedDataLabel" -Default "SQL_Data"

# Log disk config
$logDrive = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedLogDrive"
$logLabel = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedLogLabel" -Default "SQL_Log"

# Backup disk config
$backupDrive = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedBackupDrive"
$backupLabel = Get-ConfigValue -Config $config -Section "Storage" -Key "SharedBackupLabel" -Default "SQL_Backup"

# Common settings
$fileSystem = "NTFS"
$allocationUnitSize = Get-ConfigValue -Config $config -Section "Storage" -Key "AllocationUnitSize" -Default "65536"

# Paths from config
$dataPath = Get-ConfigValue -Config $config -Section "Backup" -Key "SharedDataPath"
$logPath = Get-ConfigValue -Config $config -Section "Backup" -Key "SharedLogPath"
$tempDBPath = Get-ConfigValue -Config $config -Section "Backup" -Key "SharedTempDBPath"
$tempDBLogPath = Get-ConfigValue -Config $config -Section "Backup" -Key "SharedTempDBLogPath" -Default $null
$backupPath = Get-ConfigValue -Config $config -Section "Backup" -Key "SharedBackupPath"

if ($tempDBDrive) {
    Write-Host "[CONFIG] TempDB Data Disk: (SHARED!)" -ForegroundColor Cyan
    Write-Host "  Drive:  $tempDBDrive" -ForegroundColor White
    Write-Host "  Label:  $tempDBLabel" -ForegroundColor White
    Write-Host "  Path:   $tempDBPath" -ForegroundColor White
    Write-Host ""
}

if ($tempDBLogDrive) {
    Write-Host "[CONFIG] TempDB Log Disk: (SHARED!)" -ForegroundColor Cyan
    Write-Host "  Drive:  $tempDBLogDrive" -ForegroundColor White
    Write-Host "  Label:  $tempDBLogLabel" -ForegroundColor White
    Write-Host "  Path:   $tempDBLogPath" -ForegroundColor White
    Write-Host ""
}

Write-Host "[CONFIG] Data Disk:" -ForegroundColor Cyan
Write-Host "  Drive:  $dataDrive" -ForegroundColor White
Write-Host "  Label:  $dataLabel" -ForegroundColor White
Write-Host "  Path:   $dataPath" -ForegroundColor White
Write-Host ""
Write-Host "[CONFIG] Log Disk:" -ForegroundColor Cyan
Write-Host "  Drive:  $logDrive" -ForegroundColor White
Write-Host "  Label:  $logLabel" -ForegroundColor White
Write-Host "  Path:   $logPath" -ForegroundColor White
Write-Host ""
Write-Host "[CONFIG] Backup Disk:" -ForegroundColor Cyan
Write-Host "  Drive:  $backupDrive" -ForegroundColor White
Write-Host "  Label:  $backupLabel" -ForegroundColor White
Write-Host "  Path:   $backupPath" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Identify Shared Disks
# ============================================================================
Write-Host "`n[STEP 1] Identify Shared Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Scanning for disks..." -ForegroundColor Cyan

# Get all RAW disks (not initialized)
$rawDisks = Get-Disk | Where-Object { $_.PartitionStyle -eq 'RAW' }

$expectedDiskCount = 3
if ($tempDBDrive) {
    $expectedDiskCount++
}
if ($tempDBLogDrive) {
    $expectedDiskCount++
}

if ($rawDisks.Count -lt $expectedDiskCount) {
    Write-Host "[WARNING] Found $($rawDisks.Count) RAW disk(s), need $expectedDiskCount!" -ForegroundColor Yellow
    Write-Host "[INFO] Available disks:" -ForegroundColor Cyan
    Get-Disk | Format-Table Number, FriendlyName, Size, PartitionStyle, OperationalStatus -AutoSize
    Write-Host ""
    if ($tempDBDrive -and $tempDBLogDrive) {
        Write-Host "[ERROR] Please ensure 5 shared disks are connected (TempDB Data, TempDB Log, Data, Log, Backup)" -ForegroundColor Red
        Write-Host "        Expected: TempDB Data (500 GB), TempDB Log (50 GB), Data (5 TB), Log (1 TB), Backup (2 TB)" -ForegroundColor Yellow
    } elseif ($tempDBDrive) {
        Write-Host "[ERROR] Please ensure 4 shared disks are connected (TempDB, Data, Log, Backup)" -ForegroundColor Red
        Write-Host "        Expected: TempDB (500 GB), Data (5 TB), Log (1 TB), Backup (2 TB)" -ForegroundColor Yellow
    } else {
        Write-Host "[ERROR] Please ensure 3 shared disks are connected (Data, Log, Backup)" -ForegroundColor Red
        Write-Host "        Expected: Data (5 TB), Log (1 TB), Backup (2 TB)" -ForegroundColor Yellow
    }
    exit 1
}

Write-Host "[INFO] Found $($rawDisks.Count) RAW disk(s):" -ForegroundColor Cyan
$rawDisks | Format-Table Number, FriendlyName, @{Label="Size(GB)"; Expression={[math]::Round($_.Size / 1GB, 2)}}, BusType, OperationalStatus -AutoSize

# ============================================================================
# STEP 2: Select Disks (Manual Selection)
# ============================================================================
Write-Host "`n[STEP 2] Select Disks to Initialize" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Read expected disk sizes from config (informational only)
$expectedTempDBSizeGB = [int](Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBSizeGB" -Default "500")
$expectedTempDBLogSizeGB = [int](Get-ConfigValue -Config $config -Section "Storage" -Key "SharedTempDBLogSizeGB" -Default "50")
$expectedDataSizeGB = [int](Get-ConfigValue -Config $config -Section "Storage" -Key "SharedDataSizeGB" -Default "5120")
$expectedLogSizeGB = [int](Get-ConfigValue -Config $config -Section "Storage" -Key "SharedLogSizeGB" -Default "1024")
$expectedBackupSizeGB = [int](Get-ConfigValue -Config $config -Section "Storage" -Key "SharedBackupSizeGB" -Default "2048")
$expectedWitnessSizeGB = [int](Get-ConfigValue -Config $config -Section "iSCSI" -Key "WitnessDiskSizeGB" -Default "1")

Write-Host "[INFO] Expected disk sizes from config.ini:" -ForegroundColor Cyan
if ($tempDBDrive) {
    Write-Host "  TempDB Data: $expectedTempDBSizeGB GB → Drive $tempDBDrive" -ForegroundColor White
}
if ($tempDBLogDrive) {
    Write-Host "  TempDB Log:  $expectedTempDBLogSizeGB GB → Drive $tempDBLogDrive" -ForegroundColor White
}
Write-Host "  Data:        $expectedDataSizeGB GB → Drive $dataDrive" -ForegroundColor White
Write-Host "  Log:         $expectedLogSizeGB GB → Drive $logDrive" -ForegroundColor White
Write-Host "  Backup:      $expectedBackupSizeGB GB → Drive $backupDrive" -ForegroundColor White

if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "  Witness: $expectedWitnessSizeGB GB → Quorum disk (no drive letter)" -ForegroundColor Green
}
Write-Host ""

Write-Host "[INFO] Available RAW disks:" -ForegroundColor Cyan

# Display disks with LUN information (for iSCSI environments)
$diskList = @()
foreach ($disk in $rawDisks) {
    $lunInfo = "N/A"

    # Try to get LUN number for iSCSI/SCSI disks
    if ($disk.BusType -in @('iSCSI', 'SCSI')) {
        try {
            $cimDisk = Get-CimInstance -ClassName MSFT_Disk -Namespace root/Microsoft/Windows/Storage |
                Where-Object Number -eq $disk.Number
            if ($cimDisk -and $null -ne $cimDisk.ScsiTargetLun) {
                $lunInfo = $cimDisk.ScsiTargetLun
            }
        } catch {
            # LUN info not available
        }
    }

    $diskList += [PSCustomObject]@{
        Number = $disk.Number
        'Size(GB)' = [math]::Round($disk.Size / 1GB, 2)
        LUN = $lunInfo
        BusType = $disk.BusType
        FriendlyName = $disk.FriendlyName
    }
}

$diskList | Format-Table Number, 'Size(GB)', LUN, BusType, FriendlyName -AutoSize
Write-Host ""

Write-Host "[ACTION] Please match disks to roles:" -ForegroundColor Yellow
Write-Host "  (Compare 'Size(GB)' and 'LUN' columns above with expected sizes)" -ForegroundColor Gray
Write-Host "  Expected LUN order (iSCSI LAB): 0=Data, 1=Log, 2=Backup, 3=TempDB, 4=Witness" -ForegroundColor Gray
Write-Host ""

# Ask for TempDB disk if SHARED
$tempDBDiskNumber = $null
if ($tempDBDrive) {
    $tempDBDiskNumber = Read-Host "Enter disk NUMBER for TEMPDB DATA disk ($tempDBDrive drive, expected ~$expectedTempDBSizeGB GB)"
}

$tempDBLogDiskNumber = $null
if ($tempDBLogDrive) {
    $tempDBLogDiskNumber = Read-Host "Enter disk NUMBER for TEMPDB LOG disk ($tempDBLogDrive drive, expected ~$expectedTempDBLogSizeGB GB)"
}

$dataDiskNumber = Read-Host "Enter disk NUMBER for DATA disk ($dataDrive drive, expected ~$expectedDataSizeGB GB)"
$logDiskNumber = Read-Host "Enter disk NUMBER for LOG disk ($logDrive drive, expected ~$expectedLogSizeGB GB)"
$backupDiskNumber = Read-Host "Enter disk NUMBER for BACKUP disk ($backupDrive drive, expected ~$expectedBackupSizeGB GB)"

# OPTIONAL: Witness disk (only if QuorumType=NodeAndDiskMajority)
$witnessDiskNumber = $null
if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host ""
    Write-Host "[QUORUM WITNESS DISK]:" -ForegroundColor Cyan
    $witnessDiskNumber = Read-Host "Enter disk NUMBER for WITNESS disk (Quorum, expected ~$expectedWitnessSizeGB GB)"
}

# Get disk objects
if ($tempDBDiskNumber) {
    $tempDBDisk = Get-Disk -Number $tempDBDiskNumber
}
if ($tempDBLogDiskNumber) {
    $tempDBLogDisk = Get-Disk -Number $tempDBLogDiskNumber
}
$dataDisk = Get-Disk -Number $dataDiskNumber
$logDisk = Get-Disk -Number $logDiskNumber
$backupDisk = Get-Disk -Number $backupDiskNumber

Write-Host ""
Write-Host "[WARNING] Selected disks:" -ForegroundColor Yellow
if ($tempDBDiskNumber) {
    Write-Host "  TEMPDB DATA ($tempDBDrive): Disk $tempDBDiskNumber - $([math]::Round($tempDBDisk.Size / 1GB, 2)) GB" -ForegroundColor Yellow
}
if ($tempDBLogDiskNumber) {
    Write-Host "  TEMPDB LOG  ($tempDBLogDrive): Disk $tempDBLogDiskNumber - $([math]::Round($tempDBLogDisk.Size / 1GB, 2)) GB" -ForegroundColor Yellow
}
Write-Host "  DATA        ($dataDrive): Disk $dataDiskNumber - $([math]::Round($dataDisk.Size / 1GB, 2)) GB" -ForegroundColor Yellow
Write-Host "  LOG         ($logDrive): Disk $logDiskNumber - $([math]::Round($logDisk.Size / 1GB, 2)) GB" -ForegroundColor Yellow
Write-Host "  BACKUP      ($backupDrive): Disk $backupDiskNumber - $([math]::Round($backupDisk.Size / 1GB, 2)) GB" -ForegroundColor Yellow

if ($witnessDiskNumber) {
    $witnessDisk = Get-Disk -Number $witnessDiskNumber
    Write-Host "  WITNESS (Quorum): Disk $witnessDiskNumber - $([math]::Round($witnessDisk.Size / 1GB, 2)) GB" -ForegroundColor Green
}

Write-Host "[WARNING] ALL DATA WILL BE LOST!" -ForegroundColor Yellow
Write-Host ""

$diskCount = 3
if ($tempDBDiskNumber) { $diskCount++ }
if ($tempDBLogDiskNumber) { $diskCount++ }
if ($witnessDiskNumber) { $diskCount++ }
$confirm = Read-Host "Initialize $diskCount disk(s)? (Type 'YES' to continue)"
if ($confirm -ne 'YES') {
    Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
    exit 0
}

# ============================================================================
# STEP 3: Initialize TempDB Disk (T:) - OPTIONAL
# ============================================================================
if ($tempDBDiskNumber) {
    Write-Host "`n[STEP 3] Initialize TempDB Disk ($tempDBDrive)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        Write-Host "[INFO] Initializing disk $tempDBDiskNumber as GPT..." -ForegroundColor Cyan
        Initialize-Disk -Number $tempDBDiskNumber -PartitionStyle GPT -ErrorAction Stop

        Write-Host "[INFO] Creating partition..." -ForegroundColor Cyan
        $tempDBPartition = New-Partition -DiskNumber $tempDBDiskNumber -UseMaximumSize -DriveLetter $tempDBDrive.TrimEnd(':') -ErrorAction Stop

        Write-Host "[INFO] Formatting volume ($tempDBLabel)..." -ForegroundColor Cyan
        Format-Volume -DriveLetter $tempDBDrive.TrimEnd(':') -FileSystem $fileSystem -NewFileSystemLabel $tempDBLabel -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

        Write-Host "[OK] TempDB disk initialized: $tempDBDrive" -ForegroundColor Green
    } catch {
        Write-Host "[ERROR] Failed to initialize TempDB disk: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
} else {
    Write-Host "`n[STEP 3] Initialize TempDB Disk - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] TempDB is on LOCAL disk (T:\), not SHARED" -ForegroundColor Cyan
    Write-Host "[INFO] TempDB initialized by 02-InitializeLocalDisks.ps1 on each node" -ForegroundColor Cyan
}

# ============================================================================
# STEP 3.5: Initialize TempDB Log Disk (V:) - OPTIONAL
# ============================================================================
if ($tempDBLogDiskNumber) {
    Write-Host "`n[STEP 3.5] Initialize TempDB Log Disk ($tempDBLogDrive)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        Write-Host "[INFO] Initializing disk $tempDBLogDiskNumber as GPT..." -ForegroundColor Cyan
        Initialize-Disk -Number $tempDBLogDiskNumber -PartitionStyle GPT -ErrorAction Stop

        Write-Host "[INFO] Creating partition..." -ForegroundColor Cyan
        $tempDBLogPartition = New-Partition -DiskNumber $tempDBLogDiskNumber -UseMaximumSize -DriveLetter $tempDBLogDrive.TrimEnd(':') -ErrorAction Stop

        Write-Host "[INFO] Formatting volume ($tempDBLogLabel)..." -ForegroundColor Cyan
        Format-Volume -DriveLetter $tempDBLogDrive.TrimEnd(':') -FileSystem $fileSystem -NewFileSystemLabel $tempDBLogLabel -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

        Write-Host "[OK] TempDB log disk initialized: $tempDBLogDrive" -ForegroundColor Green
    } catch {
        Write-Host "[ERROR] Failed to initialize TempDB log disk: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# ============================================================================
# STEP 4: Initialize Data Disk (D:)
# ============================================================================
Write-Host "`n[STEP 4] Initialize Data Disk ($dataDrive)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Write-Host "[INFO] Initializing disk $dataDiskNumber as GPT..." -ForegroundColor Cyan
    Initialize-Disk -Number $dataDiskNumber -PartitionStyle GPT -ErrorAction Stop

    Write-Host "[INFO] Creating partition..." -ForegroundColor Cyan
    $dataPartition = New-Partition -DiskNumber $dataDiskNumber -UseMaximumSize -DriveLetter $dataDrive.TrimEnd(':') -ErrorAction Stop

    Write-Host "[INFO] Formatting volume ($dataLabel)..." -ForegroundColor Cyan
    Format-Volume -DriveLetter $dataDrive.TrimEnd(':') -FileSystem $fileSystem -NewFileSystemLabel $dataLabel -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

    Write-Host "[OK] Data disk initialized: $dataDrive" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to initialize data disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 5: Initialize Log Disk (L:)
# ============================================================================
Write-Host "`n[STEP 5] Initialize Log Disk ($logDrive)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Write-Host "[INFO] Initializing disk $logDiskNumber as GPT..." -ForegroundColor Cyan
    Initialize-Disk -Number $logDiskNumber -PartitionStyle GPT -ErrorAction Stop

    Write-Host "[INFO] Creating partition..." -ForegroundColor Cyan
    $logPartition = New-Partition -DiskNumber $logDiskNumber -UseMaximumSize -DriveLetter $logDrive.TrimEnd(':') -ErrorAction Stop

    Write-Host "[INFO] Formatting volume ($logLabel)..." -ForegroundColor Cyan
    Format-Volume -DriveLetter $logDrive.TrimEnd(':') -FileSystem $fileSystem -NewFileSystemLabel $logLabel -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

    Write-Host "[OK] Log disk initialized: $logDrive" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to initialize log disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 6: Initialize Backup Disk (M:)
# ============================================================================
Write-Host "`n[STEP 6] Initialize Backup Disk ($backupDrive)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Write-Host "[INFO] Initializing disk $backupDiskNumber as GPT..." -ForegroundColor Cyan
    Initialize-Disk -Number $backupDiskNumber -PartitionStyle GPT -ErrorAction Stop

    Write-Host "[INFO] Creating partition..." -ForegroundColor Cyan
    $backupPartition = New-Partition -DiskNumber $backupDiskNumber -UseMaximumSize -DriveLetter $backupDrive.TrimEnd(':') -ErrorAction Stop

    Write-Host "[INFO] Formatting volume ($backupLabel)..." -ForegroundColor Cyan
    Format-Volume -DriveLetter $backupDrive.TrimEnd(':') -FileSystem $fileSystem -NewFileSystemLabel $backupLabel -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

    Write-Host "[OK] Backup disk initialized: $backupDrive" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to initialize backup disk: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 7: Initialize Witness Disk (OPTIONAL)
# ============================================================================
if ($witnessDiskNumber) {
    Write-Host "`n[STEP 7] Initialize Witness Disk (Quorum)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        Write-Host "[INFO] Initializing disk $witnessDiskNumber as GPT (Quorum witness)..." -ForegroundColor Cyan
        Initialize-Disk -Number $witnessDiskNumber -PartitionStyle GPT -ErrorAction Stop

        Write-Host "[INFO] Creating partition (no drive letter)..." -ForegroundColor Cyan
        $witnessPartition = New-Partition -DiskNumber $witnessDiskNumber -UseMaximumSize -ErrorAction Stop

        Write-Host "[INFO] Formatting volume (Witness)..." -ForegroundColor Cyan
        Format-Volume -Partition $witnessPartition -FileSystem NTFS -NewFileSystemLabel "Witness" -AllocationUnitSize $allocationUnitSize -Confirm:$false -ErrorAction Stop

        Write-Host "[OK] Witness disk initialized (no drive letter assigned)" -ForegroundColor Green
        Write-Host "[INFO] This disk will be used as cluster quorum witness" -ForegroundColor Cyan
    } catch {
        Write-Host "[ERROR] Failed to initialize witness disk: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[WARNING] Continuing without witness disk..." -ForegroundColor Yellow
    }
} else {
    Write-Host "`n[STEP 7] Initialize Witness Disk - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] No witness disk selected (QuorumType=$QuorumType)" -ForegroundColor Cyan
}

# ============================================================================
# STEP 8: Create SQL Server Folder Structure
# ============================================================================
Write-Host "`n[STEP 8] Create SQL Server Folder Structure" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Creating SQL Server folders..." -ForegroundColor Cyan

try {
    # TempDB folder (if on SHARED drive T:\)
    if ($tempDBDrive -and $tempDBPath -like "${tempDBDrive}:\*") {
        New-Item -ItemType Directory -Path "$tempDBPath" -Force | Out-Null
        Write-Host "[OK] Created: $tempDBPath (SHARED TempDB data)" -ForegroundColor Green
    } elseif ($tempDBPath -like "${dataDrive}:\*" -or $tempDBPath -like "${logDrive}:\*") {
        New-Item -ItemType Directory -Path "$tempDBPath" -Force | Out-Null
        Write-Host "[OK] Created: $tempDBPath (on shared Data/Log drive)" -ForegroundColor Green
    } else {
        Write-Host "[SKIPPED] $tempDBPath (local drive, created by 02-InitializeLocalDisks.ps1 on each node)" -ForegroundColor Yellow
    }

    # TempDB log folder (if on SHARED drive V:\)
    if ($tempDBLogDrive -and $tempDBLogPath -like "${tempDBLogDrive}:\*") {
        New-Item -ItemType Directory -Path "$tempDBLogPath" -Force | Out-Null
        Write-Host "[OK] Created: $tempDBLogPath (SHARED TempDB log)" -ForegroundColor Green
    }

    # Data disk folders
    New-Item -ItemType Directory -Path "$dataPath" -Force | Out-Null
    Write-Host "[OK] Created: $dataPath" -ForegroundColor Green

    # Log disk folders
    New-Item -ItemType Directory -Path "$logPath" -Force | Out-Null
    Write-Host "[OK] Created: $logPath" -ForegroundColor Green

    New-Item -ItemType Directory -Path "$backupPath" -Force | Out-Null
    Write-Host "[OK] Created: $backupPath" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Failed to create folders: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# Set Permissions for SQL Service Account
# ============================================================================
Write-Host ""
Write-Host "[INFO] Setting permissions for SQL service account..." -ForegroundColor Cyan

try {
    # Get SQL service account
    $DomainNetBIOS = Get-ConfigValue -Config $config -Section "General" -Key "DomainNetBIOS"
    $AccountType = Get-ConfigValue -Config $config -Section "ServiceAccounts" -Key "AccountType" -Default "Standard"

    if ($AccountType -eq "gMSA") {
        $gMSAName = Get-ConfigValue -Config $config -Section "ServiceAccounts" -Key "gMSAName"
        $sqlSvcAccount = "$DomainNetBIOS\$gMSAName$"
    } else {
        $StandardAccountName = Get-ConfigValue -Config $config -Section "ServiceAccounts" -Key "StandardAccountName"
        $sqlSvcAccount = "$DomainNetBIOS\$StandardAccountName"
    }

    Write-Host "[INFO] SQL Service Account: $sqlSvcAccount" -ForegroundColor Cyan

    # Set permissions on all SQL folders
    $foldersToPermission = @($dataPath, $logPath, $backupPath)

    # Add TempDB path if SHARED
    if ($tempDBDrive -and ($tempDBPath -like "${tempDBDrive}:\*" -or $tempDBPath -like "${dataDrive}:\*" -or $tempDBPath -like "${logDrive}:\*")) {
        $foldersToPermission += $tempDBPath
    }

    # Add TempDB log path if SHARED
    if ($tempDBLogDrive -and $tempDBLogPath -like "${tempDBLogDrive}:\*") {
        $foldersToPermission += $tempDBLogPath
    }

    foreach ($folder in $foldersToPermission) {
        if (Test-Path $folder) {
            Write-Host "[INFO] Setting permissions on: $folder" -ForegroundColor Cyan

            $acl = Get-Acl $folder
            $permission = $sqlSvcAccount, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow"
            $accessRule = New-Object System.Security.AccessControl.FileSystemAccessRule $permission
            $acl.SetAccessRule($accessRule)
            Set-Acl $folder $acl

            Write-Host "[OK] Permissions set: $folder" -ForegroundColor Green
        }
    }

    Write-Host "[OK] All permissions set for $sqlSvcAccount" -ForegroundColor Green

} catch {
    Write-Host "[WARNING] Failed to set permissions: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "[INFO] You can set permissions manually:" -ForegroundColor Yellow
    Write-Host "  icacls '$dataPath' /grant '${sqlSvcAccount}:(OI)(CI)F' /T" -ForegroundColor White
    Write-Host "  icacls '$logPath' /grant '${sqlSvcAccount}:(OI)(CI)F' /T" -ForegroundColor White
    Write-Host "  icacls '$backupPath' /grant '${sqlSvcAccount}:(OI)(CI)F' /T" -ForegroundColor White
    if ($tempDBDrive) {
        Write-Host "  icacls '$tempDBPath' /grant '${sqlSvcAccount}:(OI)(CI)F' /T" -ForegroundColor White
    }
}

# ============================================================================
# STEP 9: Verification
# ============================================================================
Write-Host "`n[STEP 9] Verification" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUCCESS] Shared storage initialized successfully!" -ForegroundColor Green
Write-Host ""

if ($tempDBDrive) {
    Write-Host "[INFO] TempDB Data Disk ($tempDBDrive): (SHARED!)" -ForegroundColor Cyan
    Write-Host "  $tempDBPath" -ForegroundColor White
    Write-Host ""
}

if ($tempDBLogDrive) {
    Write-Host "[INFO] TempDB Log Disk ($tempDBLogDrive): (SHARED!)" -ForegroundColor Cyan
    Write-Host "  $tempDBLogPath" -ForegroundColor White
    Write-Host ""
}

Write-Host "[INFO] Data Disk ($dataDrive):" -ForegroundColor Cyan
Write-Host "  $dataPath" -ForegroundColor White
Write-Host ""
Write-Host "[INFO] Log Disk ($logDrive):" -ForegroundColor Cyan
Write-Host "  $logPath" -ForegroundColor White
Write-Host ""
Write-Host "[INFO] Backup Disk ($backupDrive):" -ForegroundColor Cyan
Write-Host "  $backupPath" -ForegroundColor White
Write-Host ""

if ($witnessDiskNumber) {
    Write-Host "[INFO] Witness Disk (Quorum):" -ForegroundColor Green
    Write-Host "  Disk Number: $witnessDiskNumber" -ForegroundColor White
    Write-Host "  Label: Witness (no drive letter)" -ForegroundColor White
    Write-Host "  Purpose: Cluster quorum witness" -ForegroundColor White
    Write-Host ""
}

if (-not $tempDBDrive) {
    Write-Host "[INFO] TempDB (Local per node):" -ForegroundColor Cyan
    Write-Host "  $tempDBPath (initialized by 02-InitializeLocalDisks.ps1 on each node)" -ForegroundColor White
    Write-Host ""
}

$sqlDiskCount = 3
if ($tempDBDrive) { $sqlDiskCount = 4 }
$diskCountVerify = if ($witnessDiskNumber) { "$($sqlDiskCount + 1) shared disks ($sqlDiskCount for SQL + 1 for Quorum)" } else { "$sqlDiskCount shared disks" }
$driveLetters = if ($tempDBDrive) { "T:, D:, L:, M:" } else { "D:, L:, M:" }

Write-Host "[NEXT STEP] Verify from Node2:" -ForegroundColor Yellow
Write-Host "  1. Log into SQLNODE2" -ForegroundColor White
Write-Host "  2. Run: Get-Disk | Where-Object { `$_.BusType -eq 'iSCSI' }" -ForegroundColor White
Write-Host "  3. Verify $diskCountVerify visible (as physical disks):" -ForegroundColor White
Write-Host "     - iSCSI disks with GPT partition style" -ForegroundColor White
Write-Host ""
Write-Host "[IMPORTANT] Drive letters ($driveLetters) will NOT be visible on Node2 yet!" -ForegroundColor Yellow
Write-Host "  This is NORMAL! Only the node that initialized the disks sees drive letters." -ForegroundColor Cyan
Write-Host "  After adding disks to cluster (06-AddSharedDisks.ps1), only the OWNER node" -ForegroundColor Cyan
Write-Host "  will have drive letters mounted. Failover will move drive letters to the new owner." -ForegroundColor Cyan
Write-Host ""
Write-Host "[VERIFICATION]:" -ForegroundColor Yellow
Write-Host "  Node2 should see:" -ForegroundColor White
Write-Host "    - $sqlDiskCount physical disks (Get-Disk)" -ForegroundColor Green
Write-Host "    - Partitions exist (Get-Partition)" -ForegroundColor Green
Write-Host "    - Volumes exist (Get-Volume)" -ForegroundColor Green
Write-Host "  Node2 should NOT see:" -ForegroundColor White
Write-Host "    - Drive letters $driveLetters (this is normal before cluster ownership)" -ForegroundColor Yellow
Write-Host ""
