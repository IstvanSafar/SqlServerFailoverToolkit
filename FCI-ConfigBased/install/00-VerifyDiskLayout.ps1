<#
.SYNOPSIS
    Verify disk layout before FCI deployment.

.DESCRIPTION
    Queries all disks and compares with expected configuration.
    This script helps identify disk enumeration issues before running initialization scripts.

    Expected disk layout (Production - actual VMware enumeration):
    - Disk 0: C: (OS) - 100 GB - Local (both nodes) - GPT (already initialized)
    - Disk 1: D: (Data) - 5 TB - Shared (SCSI 1:0) - RAW
    - Disk 2: L: (Log) - 1 TB - Shared (SCSI 2:0) - RAW
    - Disk 3: M: (Backup) - 2 TB - Shared (SCSI 2:1) - RAW
    - Disk 4: T: (TempDB Data) - 500 GB - Shared (SCSI 3:0) - RAW
    - Disk 5: V: (TempDB Log) - 50 GB - Shared (SCSI 3:1) - RAW

.NOTES
    Author: István Sáfár
    Date: 2025-12-09
    Prerequisites:
    - Windows Server installed
    - VMware Infrastructure Team has added all disks (local + shared VMDK)
    - VM is powered on

    Run this BEFORE 02-InitializeLocalDisks.ps1 to verify disk configuration!
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

# Change to script directory so ConfigHelper finds config.ini correctly
# ConfigHelper uses Get-Location (not $PSScriptRoot), so we need to Set-Location
$OriginalLocation = Get-Location
Set-Location $ScriptDir

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL FCI - Disk Layout Verification" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config

# Restore original location
Set-Location $OriginalLocation

$TempDBSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBSizeGB" -Default "200"
$TempDBLogSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBLogSizeGB" -Default "50"
$DataSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataSizeGB" -Default "3072"
$LogSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogSizeGB" -Default "750"
$BackupSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupSizeGB" -Default "2048"

Write-Host "[INFO] Expected disk configuration (from config.ini):" -ForegroundColor Cyan
Write-Host "  TempDB Data (shared):  ~$TempDBSizeGB GB" -ForegroundColor White
Write-Host "  TempDB Log (shared):   ~$TempDBLogSizeGB GB" -ForegroundColor White
Write-Host "  Data (shared):         ~$DataSizeGB GB" -ForegroundColor White
Write-Host "  Log (shared):          ~$LogSizeGB GB" -ForegroundColor White
Write-Host "  Backup (shared):       ~$BackupSizeGB GB" -ForegroundColor White
Write-Host ""

# ============================================================================
# Query all disks
# ============================================================================
Write-Host "[STEP 1] Querying all disks..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$AllDisks = Get-Disk | Sort-Object Number

if ($AllDisks.Count -eq 0) {
    Write-Host "[ERROR] No disks found!" -ForegroundColor Red
    exit 1
}

Write-Host "[INFO] Found $($AllDisks.Count) disk(s):" -ForegroundColor Cyan
Write-Host ""

# Display disk information
$DiskInfo = @()

foreach ($Disk in $AllDisks) {
    $SizeGB = [Math]::Round($Disk.Size / 1GB, 2)
    $PartStyle = $Disk.PartitionStyle

    # Try to get SCSI location (VMware/Hyper-V)
    $ScsiLocation = "N/A"
    try {
        $PhysicalDisk = Get-PhysicalDisk | Where-Object { $_.DeviceId -eq $Disk.Number }
        if ($PhysicalDisk) {
            $ScsiLocation = "$($PhysicalDisk.BusType)"
        }
    } catch {
        # SCSI location not available (older Windows or different storage)
    }

    # Determine likely purpose based on size and partition style
    $Purpose = "Unknown"
    $Status = "?"

    if ($PartStyle -eq "GPT" -and $SizeGB -ge 100 -and $SizeGB -le 150) {
        $Purpose = "OS (C:)"
        $Status = "OK"
    } elseif ($PartStyle -eq "RAW") {
        # RAW disk - identify by size
        $TempDBMin = $TempDBSizeGB * 0.8
        $TempDBMax = $TempDBSizeGB * 1.2
        $TempDBLogMin = $TempDBLogSizeGB * 0.8
        $TempDBLogMax = $TempDBLogSizeGB * 1.2
        $DataMin = $DataSizeGB * 0.8
        $DataMax = $DataSizeGB * 1.2
        $LogMin = $LogSizeGB * 0.8
        $LogMax = $LogSizeGB * 1.2
        $BackupMin = $BackupSizeGB * 0.8
        $BackupMax = $BackupSizeGB * 1.2

        if ($SizeGB -ge $TempDBMin -and $SizeGB -le $TempDBMax) {
            $Purpose = "TempDB Data (T:) - Shared (SCSI 3:0)"
            $Status = "OK"
        } elseif ($SizeGB -ge $TempDBLogMin -and $SizeGB -le $TempDBLogMax) {
            $Purpose = "TempDB Log (V:) - Shared (SCSI 3:1)"
            $Status = "OK"
        } elseif ($SizeGB -ge $DataMin -and $SizeGB -le $DataMax) {
            $Purpose = "Data (D:) - Shared (SCSI 1:0)"
            $Status = "OK"
        } elseif ($SizeGB -ge $LogMin -and $SizeGB -le $LogMax) {
            $Purpose = "Log (L:) - Shared (SCSI 2:0)"
            $Status = "OK"
        } elseif ($SizeGB -ge $BackupMin -and $SizeGB -le $BackupMax) {
            $Purpose = "Backup (M:) - Shared (SCSI 2:1)"
            $Status = "OK"
        } else {
            $Purpose = "Unknown RAW disk"
            $Status = "WARNING"
        }
    }

    $DiskInfo += [PSCustomObject]@{
        Number = $Disk.Number
        SizeGB = $SizeGB
        PartitionStyle = $PartStyle
        Purpose = $Purpose
        Status = $Status
        OperationalStatus = $Disk.OperationalStatus
    }
}

# Display table
$DiskInfo | Format-Table -AutoSize Number,
    @{Label="Size (GB)"; Expression={$_.SizeGB}; Alignment="Right"},
    PartitionStyle,
    Purpose,
    @{Label="Status"; Expression={
        switch ($_.Status) {
            "OK" { $color = "Green"; break }
            "WARNING" { $color = "Yellow"; break }
            default { $color = "Gray"; break }
        }
        $host.UI.RawUI.ForegroundColor = $color
        $_.Status
        $host.UI.RawUI.ForegroundColor = "White"
        $_.Status
    }},
    OperationalStatus

Write-Host ""

# ============================================================================
# Validation
# ============================================================================
Write-Host "[STEP 2] Validating disk configuration..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$ValidationPassed = $true
$RAWDisks = $DiskInfo | Where-Object { $_.PartitionStyle -eq "RAW" }

# Check 1: At least 5 RAW disks (T:, V:, D:, L:, M:)
if ($RAWDisks.Count -lt 5) {
    Write-Host "[ERROR] Expected 5 RAW disks (TempDB Data, TempDB Log, Data, Log, Backup), found $($RAWDisks.Count)!" -ForegroundColor Red
    Write-Host "        VMware Infrastructure Team may not have added all disks yet." -ForegroundColor Yellow
    $ValidationPassed = $false
} else {
    Write-Host "[OK] Found $($RAWDisks.Count) RAW disk(s)" -ForegroundColor Green
}

# Check 2: Verify all 5 disk types are present (by size)
$TempDBDisk = $RAWDisks | Where-Object { $_.SizeGB -ge ($TempDBSizeGB * 0.8) -and $_.SizeGB -le ($TempDBSizeGB * 1.2) }
$TempDBLogDisk = $RAWDisks | Where-Object { $_.SizeGB -ge ($TempDBLogSizeGB * 0.8) -and $_.SizeGB -le ($TempDBLogSizeGB * 1.2) }
$DataDisk = $RAWDisks | Where-Object { $_.SizeGB -ge ($DataSizeGB * 0.8) -and $_.SizeGB -le ($DataSizeGB * 1.2) }
$LogDisk = $RAWDisks | Where-Object { $_.SizeGB -ge ($LogSizeGB * 0.8) -and $_.SizeGB -le ($LogSizeGB * 1.2) }
$BackupDisk = $RAWDisks | Where-Object { $_.SizeGB -ge ($BackupSizeGB * 0.8) -and $_.SizeGB -le ($BackupSizeGB * 1.2) }

if ($TempDBDisk) {
    Write-Host "[OK] TempDB data disk found (Disk $($TempDBDisk.Number), $([Math]::Round($TempDBDisk.SizeGB, 0)) GB)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] TempDB data disk not found (expected ~$TempDBSizeGB GB)" -ForegroundColor Red
    $ValidationPassed = $false
}

if ($TempDBLogDisk) {
    Write-Host "[OK] TempDB log disk found (Disk $($TempDBLogDisk.Number), $([Math]::Round($TempDBLogDisk.SizeGB, 0)) GB)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] TempDB log disk not found (expected ~$TempDBLogSizeGB GB)" -ForegroundColor Red
    $ValidationPassed = $false
}

if ($DataDisk) {
    Write-Host "[OK] Data disk found (Disk $($DataDisk.Number), $([Math]::Round($DataDisk.SizeGB, 0)) GB)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Data disk not found (expected ~$DataSizeGB GB)" -ForegroundColor Red
    $ValidationPassed = $false
}

if ($LogDisk) {
    Write-Host "[OK] Log disk found (Disk $($LogDisk.Number), $([Math]::Round($LogDisk.SizeGB, 0)) GB)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Log disk not found (expected ~$LogSizeGB GB)" -ForegroundColor Red
    $ValidationPassed = $false
}

if ($BackupDisk) {
    Write-Host "[OK] Backup disk found (Disk $($BackupDisk.Number), $([Math]::Round($BackupDisk.SizeGB, 0)) GB)" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Backup disk not found (expected ~$BackupSizeGB GB)" -ForegroundColor Red
    $ValidationPassed = $false
}

Write-Host ""

# ============================================================================
# Recommendations
# ============================================================================
Write-Host "[STEP 3] Recommendations" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if ($ValidationPassed) {
    Write-Host "[SUCCESS] Disk layout looks correct!" -ForegroundColor Green
    Write-Host ""
    Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
    Write-Host "  1. Run on BOTH nodes: .\03-InstallFailoverClustering.ps1" -ForegroundColor White
    Write-Host "     (Installs Failover Clustering feature)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Run on PRIMARY node ONLY: .\04-InitializeSharedStorage.ps1" -ForegroundColor White
    Write-Host "     (Initializes T:, V:, D:, L:, M: shared disks)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Run on PRIMARY node ONLY: .\05-CreateWindowsCluster.ps1" -ForegroundColor White
    Write-Host "     (Creates Windows Failover Cluster)" -ForegroundColor Gray
    Write-Host ""
    exit 0
} else {
    Write-Host "[WARNING] Disk layout needs attention!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[POSSIBLE ISSUES]:" -ForegroundColor Yellow
    Write-Host "  1. VMware Infrastructure Team has not added all disks yet" -ForegroundColor White
    Write-Host "     → Wait for VM configuration to complete" -ForegroundColor Gray
    Write-Host "     → Expected: 5 RAW shared disks (TempDB Data, TempDB Log, Data, Log, Backup)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Disk enumeration order is different than expected" -ForegroundColor White
    Write-Host "     → Verify SCSI controller/LUN assignment with VMware team" -ForegroundColor Gray
    Write-Host "     → Actual order: Data (SCSI 1:0), Log (SCSI 2:0), Backup (SCSI 2:1), TempDB Data (SCSI 3:0), TempDB Log (SCSI 3:1)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Disk sizes don't match expected values" -ForegroundColor White
    Write-Host "     → Update config.ini [Storage] section with actual sizes:" -ForegroundColor Gray
    Write-Host "       [Storage]" -ForegroundColor Gray
    Write-Host "       SharedTempDBSizeGB=500" -ForegroundColor Gray
    Write-Host "       SharedTempDBLogSizeGB=50" -ForegroundColor Gray
    Write-Host "       SharedDataSizeGB=5120" -ForegroundColor Gray
    Write-Host "       SharedLogSizeGB=1024" -ForegroundColor Gray
    Write-Host "       SharedBackupSizeGB=2048" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[ACTION REQUIRED]:" -ForegroundColor Yellow
    Write-Host "  - Review disk configuration with VMware Infrastructure Team" -ForegroundColor White
    Write-Host "  - OR update config.ini to match actual disk layout" -ForegroundColor White
    Write-Host "  - Re-run this script to verify" -ForegroundColor White
    Write-Host ""
    exit 1
}
