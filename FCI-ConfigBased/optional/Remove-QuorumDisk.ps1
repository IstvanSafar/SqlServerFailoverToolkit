<#
.SYNOPSIS
    Removes iSCSI quorum witness disk from DC (optional cleanup).

.DESCRIPTION
    This script removes the iSCSI witness disk from the DC if you're
    switching to Cloud Witness and no longer need the disk witness.

    IMPORTANT: Only run this if:
    - Cluster is NOT created yet, OR
    - Cluster is already using Cloud Witness

.PARAMETER Force
    Skip confirmation prompts

.EXAMPLE
    .\Remove-QuorumDisk.ps1
    # Remove witness disk with confirmation

.EXAMPLE
    .\Remove-QuorumDisk.ps1 -Force
    # Remove without confirmation

.NOTES
    Author: István Sáfár
    Date: 2026-01-05
    Run on: Domain Controller (LAB-DC)
    Prerequisites:
    - iSCSI Target Server role installed
    - Witness disk exists (created by DC-PrepareServer.ps1)
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [switch]$Force
)

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Remove iSCSI Quorum Witness Disk" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 0: Safety Check
# ============================================================================
Write-Host "[STEP 0] Safety Check" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Verify running on DC
$computerName = $env:COMPUTERNAME
$config = Get-Config
$dcName = Get-ConfigValue -Config $config -Section "DomainController" -Key "DCName"

if ($computerName -ne $dcName) {
    Write-Host "[ERROR] This script should run on the Domain Controller!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Current computer: $computerName" -ForegroundColor Yellow
    Write-Host "  Expected DC: $dcName" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Please run this script on: $dcName" -ForegroundColor Cyan
    Write-Host ""
    exit 1
}

Write-Host "[OK] Running on DC: $dcName" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Check if Witness Disk Exists
# ============================================================================
Write-Host "`n[STEP 1] Check iSCSI Witness Disk" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check if iSCSI Target Server is installed
$feature = Get-WindowsFeature -Name FS-iSCSITarget-Server -ErrorAction SilentlyContinue

if (-not $feature -or -not $feature.Installed) {
    Write-Host "[INFO] iSCSI Target Server is not installed" -ForegroundColor Yellow
    Write-Host "[INFO] No witness disk to remove" -ForegroundColor Cyan
    Write-Host ""
    exit 0
}

# Import iSCSI module
Import-Module iSCSITarget -ErrorAction SilentlyContinue

# Look for witness disk (common names)
$witnessDiskNames = @("Witness", "Quorum", "witness.vhdx", "Witness.vhdx")
$witnessDisk = $null

foreach ($name in $witnessDiskNames) {
    $disk = Get-IscsiVirtualDisk -Path "*$name*" -ErrorAction SilentlyContinue
    if ($disk) {
        $witnessDisk = $disk
        break
    }
}

if (-not $witnessDisk) {
    Write-Host "[INFO] No witness disk found" -ForegroundColor Yellow
    Write-Host "[INFO] Checking all iSCSI virtual disks..." -ForegroundColor Cyan
    Write-Host ""

    $allDisks = Get-IscsiVirtualDisk -ErrorAction SilentlyContinue
    if ($allDisks) {
        Write-Host "[INFO] Available iSCSI disks:" -ForegroundColor Cyan
        $allDisks | Format-Table Path, SizeBytes, @{Name='SizeGB';Expression={[math]::Round($_.SizeBytes/1GB,2)}} -AutoSize
        Write-Host ""

        Write-Host "[INFO] If one of these is the witness disk, you can manually remove it:" -ForegroundColor Yellow
        Write-Host "  Remove-IscsiVirtualDisk -Path '<disk-path>' -ComputerName localhost" -ForegroundColor Gray
        Write-Host ""
    } else {
        Write-Host "[INFO] No iSCSI virtual disks found" -ForegroundColor Cyan
        Write-Host ""
    }

    exit 0
}

# Found witness disk
Write-Host "[INFO] Witness disk found:" -ForegroundColor Cyan
Write-Host "  Path: $($witnessDisk.Path)" -ForegroundColor White
Write-Host "  Size: $([math]::Round($witnessDisk.SizeBytes/1GB,2)) GB" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 2: Confirm Removal
# ============================================================================
if (-not $Force) {
    Write-Host "[WARNING] This will permanently remove the witness disk!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Disk: $($witnessDisk.Path)" -ForegroundColor White
    Write-Host ""
    Write-Host "[IMPORTANT] Only proceed if:" -ForegroundColor Red
    Write-Host "  - Cluster is NOT created yet, OR" -ForegroundColor White
    Write-Host "  - Cluster is already using Cloud Witness" -ForegroundColor White
    Write-Host ""

    $confirm = Read-Host "Remove witness disk? (Type 'YES' to confirm)"

    if ($confirm -ne 'YES') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        Write-Host ""
        exit 0
    }
}

# ============================================================================
# STEP 3: Remove iSCSI Target (if associated)
# ============================================================================
Write-Host "`n[STEP 3] Remove iSCSI Target Association" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check for iSCSI targets using this disk
$targets = Get-IscsiServerTarget -ErrorAction SilentlyContinue

foreach ($target in $targets) {
    $luns = Get-IscsiServerTargetLun -TargetName $target.TargetName -ErrorAction SilentlyContinue

    foreach ($lun in $luns) {
        if ($lun.Path -eq $witnessDisk.Path) {
            Write-Host "[INFO] Removing LUN from target: $($target.TargetName)" -ForegroundColor Yellow

            try {
                Remove-IscsiServerTargetLun -TargetName $target.TargetName -Path $witnessDisk.Path -ErrorAction Stop
                Write-Host "[OK] LUN removed from target" -ForegroundColor Green
            } catch {
                Write-Host "[WARNING] Failed to remove LUN: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }
}

Write-Host ""

# ============================================================================
# STEP 4: Remove Virtual Disk
# ============================================================================
Write-Host "`n[STEP 4] Remove Virtual Disk" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Removing witness disk: $($witnessDisk.Path)" -ForegroundColor Yellow

try {
    Remove-IscsiVirtualDisk -Path $witnessDisk.Path -ComputerName localhost -ErrorAction Stop
    Write-Host "[OK] Witness disk removed successfully!" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Failed to remove witness disk: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] You may need to manually delete the file:" -ForegroundColor Yellow
    Write-Host "  Remove-Item -Path '$($witnessDisk.Path)' -Force" -ForegroundColor Gray
    Write-Host ""
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 5: Verify Removal
# ============================================================================
Write-Host "`n[STEP 5] Verify Removal" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$checkDisk = Get-IscsiVirtualDisk -Path $witnessDisk.Path -ErrorAction SilentlyContinue

if (-not $checkDisk) {
    Write-Host "[OK] Witness disk successfully removed!" -ForegroundColor Green
} else {
    Write-Host "[WARNING] Disk still exists (may be cached)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Cleanup Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[REMOVED]:" -ForegroundColor Green
Write-Host "  iSCSI witness disk: $($witnessDisk.Path)" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Verify config.ini is set to CloudWitness:" -ForegroundColor White
Write-Host "     QuorumType=CloudWitness" -ForegroundColor Gray
Write-Host "     CloudWitnessAccountName=your-storage-account" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Create cluster (Cloud Witness will be used):" -ForegroundColor White
Write-Host "     .\install\05-CreateCluster.ps1" -ForegroundColor Cyan
Write-Host ""
Write-Host "  3. Verify quorum:" -ForegroundColor White
Write-Host "     Get-ClusterQuorum" -ForegroundColor Cyan
Write-Host ""
