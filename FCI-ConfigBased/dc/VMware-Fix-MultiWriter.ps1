<#
.SYNOPSIS
    Disables Multi-writer flag on all shared disks for SQL FCI VMs.

.DESCRIPTION
    Multi-writer flag should be DISABLED for SQL Server FCI (NTFS).
    Multi-writer is ONLY for cluster-aware file systems (Oracle RAC, VMFS, etc.).

    This script:
    1. Connects to vCenter/ESXi
    2. Finds FCI VMs (SQLNODE01, SQLNODE02)
    3. Checks Multi-writer status on all disks
    4. Disables Multi-writer on shared disks
    5. Verifies changes

.NOTES
    Author: István Sáfár
    Date: 2026-01-14
    Prerequisites:
    - VMware PowerCLI installed
    - vCenter/ESXi credentials
    - BOTH VMs MUST BE POWERED OFF!

    CRITICAL: This is a MANDATORY FIX for SQL FCI!
#>

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Red
Write-Host "  FIX Multi-writer Flag for SQL FCI" -ForegroundColor Red
Write-Host "============================================================" -ForegroundColor Red
Write-Host ""

Write-Host "[CRITICAL] Multi-writer flag MUST be DISABLED for SQL FCI!" -ForegroundColor Red
Write-Host ""
Write-Host "[WHY?]" -ForegroundColor Yellow
Write-Host "  - NTFS is NOT cluster-aware" -ForegroundColor White
Write-Host "  - Multi-writer allows BOTH VMs to write simultaneously" -ForegroundColor White
Write-Host "  - This causes FILE SYSTEM CORRUPTION with NTFS!" -ForegroundColor Red
Write-Host ""
Write-Host "[SOLUTION]" -ForegroundColor Yellow
Write-Host "  - Disable Multi-writer on ALL shared disks" -ForegroundColor White
Write-Host "  - Windows Failover Cluster uses SCSI-3 Reservations instead" -ForegroundColor White
Write-Host "  - This provides exclusive access (safe for NTFS)" -ForegroundColor Green
Write-Host ""

# Check PowerCLI
if (-not (Get-Module -ListAvailable -Name VMware.PowerCLI)) {
    Write-Host "[ERROR] VMware PowerCLI not installed!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] Install with:" -ForegroundColor Cyan
    Write-Host "  Install-Module -Name VMware.PowerCLI -Scope CurrentUser" -ForegroundColor White
    exit 1
}

Import-Module VMware.PowerCLI -ErrorAction Stop
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false | Out-Null

# Connect to vCenter/ESXi
Write-Host "[STEP 1] Connect to vCenter/ESXi" -ForegroundColor Green
Write-Host ""

$vCenterServer = Read-Host "Enter vCenter/ESXi hostname or IP"

try {
    Connect-VIServer -Server $vCenterServer -ErrorAction Stop | Out-Null
    Write-Host "[OK] Connected to $vCenterServer" -ForegroundColor Green
    Write-Host ""
} catch {
    Write-Host "[ERROR] Failed to connect: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# Get VMs
Write-Host "[STEP 2] Find FCI VMs" -ForegroundColor Green
Write-Host ""

$vm1 = Get-VM -Name "SQLNODE01" -ErrorAction SilentlyContinue
$vm2 = Get-VM -Name "SQLNODE02" -ErrorAction SilentlyContinue

if (-not $vm1 -or -not $vm2) {
    Write-Host "[WARNING] VMs not found with exact names!" -ForegroundColor Yellow
    Write-Host "[INFO] Available VMs:" -ForegroundColor Cyan
    Get-VM | Select-Object Name, PowerState | Format-Table -AutoSize
    Write-Host ""

    $vm1Name = Read-Host "Enter Node1 VM name"
    $vm2Name = Read-Host "Enter Node2 VM name"

    $vm1 = Get-VM -Name $vm1Name -ErrorAction Stop
    $vm2 = Get-VM -Name $vm2Name -ErrorAction Stop
}

Write-Host "[OK] Found VMs:" -ForegroundColor Green
Write-Host "  Node1: $($vm1.Name) ($($vm1.PowerState))" -ForegroundColor White
Write-Host "  Node2: $($vm2.Name) ($($vm2.PowerState))" -ForegroundColor White
Write-Host ""

# Check power state
if ($vm1.PowerState -ne "PoweredOff" -or $vm2.PowerState -ne "PoweredOff") {
    Write-Host "[ERROR] BOTH VMs must be POWERED OFF to modify disk settings!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION REQUIRED]:" -ForegroundColor Yellow
    Write-Host "  1. Shut down both VMs:" -ForegroundColor White
    Write-Host "     Stop-Computer -Force  # on each node" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  2. OR in vSphere Client:" -ForegroundColor White
    Write-Host "     Right-click VM → Power → Shut Down Guest OS" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  3. Re-run this script after VMs are powered off" -ForegroundColor White
    Write-Host ""

    $forceShutdown = Read-Host "Shut down VMs now? (Type 'YES' to power off VMs)"
    if ($forceShutdown -eq 'YES') {
        Write-Host ""
        Write-Host "[INFO] Shutting down VMs..." -ForegroundColor Cyan
        Stop-VM -VM $vm1 -Confirm:$false -ErrorAction SilentlyContinue
        Stop-VM -VM $vm2 -Confirm:$false -ErrorAction SilentlyContinue

        Write-Host "[INFO] Waiting for VMs to power off..." -ForegroundColor Cyan
        Start-Sleep -Seconds 10

        $vm1 = Get-VM -Name $vm1.Name
        $vm2 = Get-VM -Name $vm2.Name

        if ($vm1.PowerState -ne "PoweredOff" -or $vm2.PowerState -ne "PoweredOff") {
            Write-Host "[ERROR] VMs still running! Manual intervention required." -ForegroundColor Red
            Disconnect-VIServer -Server $vCenterServer -Confirm:$false
            exit 1
        }

        Write-Host "[OK] VMs powered off" -ForegroundColor Green
        Write-Host ""
    } else {
        Write-Host "[INFO] Operation cancelled - power off VMs manually and re-run" -ForegroundColor Yellow
        Disconnect-VIServer -Server $vCenterServer -Confirm:$false
        exit 0
    }
}

# Check and fix Multi-writer
Write-Host "[STEP 3] Check Multi-writer Status" -ForegroundColor Green
Write-Host ""

$multiWriterDisks = @()

foreach ($vm in @($vm1, $vm2)) {
    Write-Host "VM: $($vm.Name)" -ForegroundColor Cyan
    Write-Host "-----------------------------------------------------------" -ForegroundColor Gray

    $disks = $vm | Get-HardDisk

    foreach ($disk in $disks) {
        $sharing = $disk.ExtensionData.Backing.Sharing
        $diskSizeGB = [Math]::Round($disk.CapacityGB, 2)
        $fileName = $disk.FileName

        # Determine if this is a shared disk (not C: OS disk)
        # OS disk is typically the first disk (~100GB)
        $isSharedDisk = $diskSizeGB -gt 150  # Shared disks are larger

        if ($sharing -eq "sharingMultiWriter") {
            Write-Host "  $($disk.Name) ($diskSizeGB GB): Multi-writer ENABLED" -ForegroundColor Red

            if ($isSharedDisk) {
                $multiWriterDisks += [PSCustomObject]@{
                    VM = $vm
                    Disk = $disk
                    Size = $diskSizeGB
                }
            }
        } else {
            Write-Host "  $($disk.Name) ($diskSizeGB GB): Multi-writer disabled" -ForegroundColor Green
        }
    }

    Write-Host ""
}

if ($multiWriterDisks.Count -eq 0) {
    Write-Host "[OK] No shared disks have Multi-writer enabled!" -ForegroundColor Green
    Write-Host "[INFO] Configuration is already correct for SQL FCI" -ForegroundColor Cyan
    Write-Host ""
    Disconnect-VIServer -Server $vCenterServer -Confirm:$false
    exit 0
}

# Disable Multi-writer
Write-Host "[STEP 4] Disable Multi-writer on Shared Disks" -ForegroundColor Green
Write-Host ""

Write-Host "[WARNING] Found $($multiWriterDisks.Count) disk(s) with Multi-writer enabled:" -ForegroundColor Yellow
$multiWriterDisks | ForEach-Object {
    Write-Host "  $($_.VM.Name) - $($_.Disk.Name) ($($_.Size) GB)" -ForegroundColor Yellow
}
Write-Host ""

$confirm = Read-Host "Disable Multi-writer on these disks? (Type 'YES' to proceed)"
if ($confirm -ne 'YES') {
    Write-Host "[INFO] Operation cancelled - no changes made" -ForegroundColor Yellow
    Disconnect-VIServer -Server $vCenterServer -Confirm:$false
    exit 0
}

Write-Host ""
Write-Host "[INFO] Disabling Multi-writer..." -ForegroundColor Cyan
Write-Host ""

$fixedCount = 0

foreach ($item in $multiWriterDisks) {
    $vm = $item.VM
    $disk = $item.Disk

    Write-Host "  Processing: $($vm.Name) - $($disk.Name)..." -ForegroundColor Cyan

    try {
        # Get disk spec
        $spec = New-Object VMware.Vim.VirtualMachineConfigSpec
        $diskSpec = New-Object VMware.Vim.VirtualDeviceConfigSpec
        $diskSpec.Operation = "edit"
        $diskSpec.Device = $disk.ExtensionData

        # Disable Multi-writer
        $diskSpec.Device.Backing.Sharing = "sharingNone"

        $spec.DeviceChange += $diskSpec

        # Apply change
        $vm.ExtensionData.ReconfigVM($spec)

        Write-Host "    [OK] Multi-writer disabled" -ForegroundColor Green
        $fixedCount++

    } catch {
        Write-Host "    [ERROR] Failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}

Write-Host ""

# Verify
Write-Host "[STEP 5] Verify Changes" -ForegroundColor Green
Write-Host ""

foreach ($vm in @($vm1, $vm2)) {
    # Refresh VM info
    $vm = Get-VM -Name $vm.Name

    Write-Host "VM: $($vm.Name)" -ForegroundColor Cyan

    $disks = $vm | Get-HardDisk

    foreach ($disk in $disks) {
        $sharing = $disk.ExtensionData.Backing.Sharing
        $diskSizeGB = [Math]::Round($disk.CapacityGB, 2)

        if ($sharing -eq "sharingMultiWriter") {
            Write-Host "  $($disk.Name) ($diskSizeGB GB): Multi-writer ENABLED" -ForegroundColor Red
        } else {
            Write-Host "  $($disk.Name) ($diskSizeGB GB): Multi-writer disabled" -ForegroundColor Green
        }
    }

    Write-Host ""
}

# Summary
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Fix Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "  Disks fixed: $fixedCount" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Power on VMs:" -ForegroundColor White
Write-Host "     Start-VM -VM $($vm1.Name)" -ForegroundColor Cyan
Write-Host "     Start-VM -VM $($vm2.Name)" -ForegroundColor Cyan
Write-Host ""
Write-Host "  2. Verify SCSI Bus Sharing (should still be Physical):" -ForegroundColor White
Write-Host "     .\VMware-Check-SCSI-Sharing.ps1" -ForegroundColor Cyan
Write-Host ""
Write-Host "  3. Now it's SAFE to proceed with disk testing:" -ForegroundColor White
Write-Host "     .\install\TEST-SingleDisk-Simple.ps1" -ForegroundColor Cyan
Write-Host ""

Disconnect-VIServer -Server $vCenterServer -Confirm:$false
