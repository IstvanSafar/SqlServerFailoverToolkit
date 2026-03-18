<#
.SYNOPSIS
    Resets shared disks to RAW state (removes all partitions).

.DESCRIPTION
    This script clears all partitions from shared disks and sets them to RAW state.
    Use this when you need to re-run 04-InitializeSharedStorage.ps1 after a failed initialization.

    WARNING: This will DELETE ALL DATA on the selected disks!

.NOTES
    Author: István Sáfár
    Date: 2026-01-12
    Prerequisites:
    - Run as Administrator
    - Shared disks are accessible (iSCSI connected)
    - NO SQL Server running on these disks

    DANGER: This script will ERASE ALL DATA on selected disks!
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Red
Write-Host "  RESET SHARED DISKS TO RAW STATE" -ForegroundColor Red
Write-Host "============================================================" -ForegroundColor Red
Write-Host ""

Write-Host "[WARNING] This script will DELETE ALL DATA on shared disks!" -ForegroundColor Yellow
Write-Host "[WARNING] Use this ONLY if you need to re-run 04-InitializeSharedStorage.ps1" -ForegroundColor Yellow
Write-Host ""

# Read config
$Config = Get-Config

# Get expected disk sizes
$TempDBSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBSizeGB" -Default $null
$TempDBLogSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBLogSizeGB" -Default $null
$DataSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataSizeGB"
$LogSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogSizeGB"
$BackupSizeGB = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupSizeGB"

Write-Host "[INFO] Expected shared disk sizes (from config.ini):" -ForegroundColor Cyan
if ($TempDBSizeGB) {
    Write-Host "  TempDB Data: ~$TempDBSizeGB GB" -ForegroundColor White
}
if ($TempDBLogSizeGB) {
    Write-Host "  TempDB Log:  ~$TempDBLogSizeGB GB" -ForegroundColor White
}
Write-Host "  Data:        ~$DataSizeGB GB" -ForegroundColor White
Write-Host "  Log:         ~$LogSizeGB GB" -ForegroundColor White
Write-Host "  Backup:      ~$BackupSizeGB GB" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Show All Disks
# ============================================================================
Write-Host "[STEP 1] Current Disk Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$allDisks = Get-Disk | Sort-Object Number

Write-Host "[INFO] All disks on system:" -ForegroundColor Cyan
Write-Host ""

$diskList = @()
foreach ($disk in $allDisks) {
    $sizeGB = [Math]::Round($disk.Size / 1GB, 2)

    # Determine likely purpose
    $purpose = "Unknown"
    if ($disk.PartitionStyle -eq 'GPT' -and $sizeGB -ge 50 -and $sizeGB -le 150) {
        $purpose = "OS (C:) - DO NOT TOUCH!"
    } elseif ($disk.PartitionStyle -eq 'GPT') {
        # Try to get drive letter
        $partition = Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter }
        if ($partition) {
            $purpose = "Drive $($partition.DriveLetter): (Shared Storage)"
        } else {
            $purpose = "Shared Storage (no drive letter)"
        }
    } elseif ($disk.PartitionStyle -eq 'RAW') {
        $purpose = "RAW (not initialized)"
    }

    $diskList += [PSCustomObject]@{
        Number = $disk.Number
        'Size(GB)' = $sizeGB
        PartitionStyle = $disk.PartitionStyle
        Purpose = $purpose
        OperationalStatus = $disk.OperationalStatus
    }
}

$diskList | Format-Table -AutoSize

Write-Host ""

# ============================================================================
# STEP 2: Select Disks to Reset
# ============================================================================
Write-Host "[STEP 2] Select Disks to Reset to RAW" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[WARNING] Do NOT select Disk 0 (OS disk)!" -ForegroundColor Red
Write-Host ""

# Get non-OS disks (GPT disks that are NOT boot/system)
$sharedDisks = $allDisks | Where-Object {
    $_.Number -ne 0 -and
    $_.PartitionStyle -eq 'GPT' -and
    -not $_.IsBoot -and
    -not $_.IsSystem
}

if ($sharedDisks.Count -eq 0) {
    Write-Host "[INFO] No shared disks found to reset!" -ForegroundColor Yellow
    Write-Host "[INFO] All disks are either RAW or OS disks" -ForegroundColor Yellow
    exit 0
}

Write-Host "[INFO] Found $($sharedDisks.Count) shared disk(s) that can be reset:" -ForegroundColor Cyan
Write-Host ""

$sharedDisks | Format-Table Number,
    @{Label="Size(GB)"; Expression={[Math]::Round($_.Size / 1GB, 2)}},
    PartitionStyle,
    @{Label="Drive Letters"; Expression={
        $diskNum = $_.Number
        $letters = (Get-Partition -DiskNumber $diskNum -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter } |
            Select-Object -ExpandProperty DriveLetter) -join ', '
        if ($letters) { $letters } else { "(none)" }
    }},
    FriendlyName -AutoSize

Write-Host ""
Write-Host "[QUESTION] Do you want to reset ALL these disks to RAW?" -ForegroundColor Yellow
Write-Host ""
Write-Host "  This will:" -ForegroundColor White
Write-Host "  - Delete ALL partitions" -ForegroundColor Red
Write-Host "  - Erase ALL data" -ForegroundColor Red
Write-Host "  - Set partition style to RAW" -ForegroundColor Red
Write-Host "  - Remove drive letters (T:, V:, D:, L:, M:)" -ForegroundColor Red
Write-Host ""

$confirm1 = Read-Host "Type 'YES' to continue (anything else cancels)"
if ($confirm1 -ne 'YES') {
    Write-Host "[INFO] Operation cancelled - no changes made" -ForegroundColor Green
    exit 0
}

Write-Host ""
Write-Host "[FINAL WARNING] This is your LAST CHANCE to abort!" -ForegroundColor Red
Write-Host ""
$confirm2 = Read-Host "Type 'DELETE ALL DATA' to proceed"
if ($confirm2 -ne 'DELETE ALL DATA') {
    Write-Host "[INFO] Operation cancelled - no changes made" -ForegroundColor Green
    exit 0
}

Write-Host ""

# ============================================================================
# STEP 3: Reset Disks to RAW
# ============================================================================
Write-Host "[STEP 3] Resetting Disks to RAW" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$resetCount = 0

foreach ($disk in $sharedDisks) {
    Write-Host "[INFO] Resetting Disk $($disk.Number) to RAW..." -ForegroundColor Cyan
    Write-Host "  Size: $([Math]::Round($disk.Size / 1GB, 2)) GB" -ForegroundColor Gray
    Write-Host "  Current: $($disk.PartitionStyle)" -ForegroundColor Gray
    Write-Host "  Status: $($disk.OperationalStatus)" -ForegroundColor Gray

    try {
        # Bring disk online if offline
        if ($disk.IsOffline) {
            Write-Host "  [INFO] Bringing disk online..." -ForegroundColor Cyan
            Set-Disk -Number $disk.Number -IsOffline $false -ErrorAction Stop
            Write-Host "  [OK] Disk is now online" -ForegroundColor Green
        }

        # Clear the disk (removes all partitions, sets to RAW)
        Write-Host "  [INFO] Clearing all partitions..." -ForegroundColor Cyan
        Clear-Disk -Number $disk.Number -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop

        Write-Host "[OK] Disk $($disk.Number) reset to RAW" -ForegroundColor Green
        $resetCount++

    } catch {
        Write-Host "[ERROR] Failed to reset Disk $($disk.Number): $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[INFO] This disk may be in use by cluster or another process" -ForegroundColor Yellow
    }

    Write-Host ""
}

# ============================================================================
# STEP 4: Verify
# ============================================================================
Write-Host "[STEP 4] Verification" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Current disk state:" -ForegroundColor Cyan
Write-Host ""

$finalDisks = Get-Disk | Sort-Object Number
$finalDisks | Format-Table Number,
    @{Label="Size(GB)"; Expression={[Math]::Round($_.Size / 1GB, 2)}},
    PartitionStyle,
    OperationalStatus -AutoSize

$rawDisks = $finalDisks | Where-Object { $_.PartitionStyle -eq 'RAW' }

Write-Host ""
if ($rawDisks.Count -gt 0) {
    Write-Host "[OK] Found $($rawDisks.Count) RAW disk(s)" -ForegroundColor Green
} else {
    Write-Host "[WARNING] No RAW disks found!" -ForegroundColor Yellow
}

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Reset Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "  Disks reset to RAW: $resetCount" -ForegroundColor White
Write-Host "  RAW disks available: $($rawDisks.Count)" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Verify disk count matches expected (should be 3-5 RAW disks):" -ForegroundColor White
Write-Host "     Get-Disk | Where-Object { `$_.PartitionStyle -eq 'RAW' }" -ForegroundColor Cyan
Write-Host ""
Write-Host "  2. Re-initialize shared storage:" -ForegroundColor White
Write-Host "     .\04-InitializeSharedStorage.ps1" -ForegroundColor Cyan
Write-Host ""
Write-Host "  3. Add disks to cluster:" -ForegroundColor White
Write-Host "     .\06-AddSharedDisks.ps1" -ForegroundColor Cyan
Write-Host ""
