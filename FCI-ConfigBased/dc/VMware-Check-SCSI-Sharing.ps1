<#
.SYNOPSIS
    Checks VMware SCSI Bus Sharing configuration for FCI VMs.

.DESCRIPTION
    Verifies that shared disks have proper SCSI Bus Sharing enabled.
    This is CRITICAL for safe shared disk operations.

.NOTES
    Author: István Sáfár
    Date: 2026-01-14
    Prerequisites:
    - VMware PowerCLI installed
    - vCenter/ESXi credentials

    IMPORTANT: SCSI Bus Sharing must be "Virtual" or "Physical" for shared disks!
#>

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  VMware SCSI Bus Sharing Configuration Check" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Check if PowerCLI is installed
if (-not (Get-Module -ListAvailable -Name VMware.PowerCLI)) {
    Write-Host "[ERROR] VMware PowerCLI not installed!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] Install with:" -ForegroundColor Cyan
    Write-Host "  Install-Module -Name VMware.PowerCLI -Scope CurrentUser" -ForegroundColor White
    Write-Host ""
    exit 1
}

Import-Module VMware.PowerCLI -ErrorAction Stop

# Disable certificate warnings (lab environment)
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false | Out-Null

Write-Host "[INFO] Connecting to vCenter/ESXi..." -ForegroundColor Cyan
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

# Get FCI VMs
Write-Host "[INFO] Searching for FCI VMs (SQLNODE01, SQLNODE02)..." -ForegroundColor Cyan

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

# Check SCSI controllers
Write-Host "`n[CHECK] SCSI Controller Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

foreach ($vm in @($vm1, $vm2)) {
    Write-Host "VM: $($vm.Name)" -ForegroundColor Cyan
    Write-Host "-----------------------------------------------------------" -ForegroundColor Gray

    # Get SCSI controllers
    $scsiControllers = $vm | Get-ScsiController

    foreach ($controller in $scsiControllers) {
        $busSharingMode = $controller.BusSharingMode

        # Color based on sharing mode
        $color = switch ($busSharingMode) {
            "NoSharing" { "Red" }
            "VirtualSharing" { "Green" }
            "PhysicalSharing" { "Green" }
            default { "Yellow" }
        }

        Write-Host "  $($controller.Name):" -NoNewline -ForegroundColor White
        Write-Host " $busSharingMode" -ForegroundColor $color

        # Get disks on this controller
        $disks = $vm | Get-HardDisk | Where-Object {
            $_.ExtensionData.ControllerKey -eq $controller.ExtensionData.Key
        }

        foreach ($disk in $disks) {
            $diskSizeGB = [Math]::Round($disk.CapacityGB, 2)
            $scsiId = "$($controller.ExtensionData.BusNumber):$($disk.ExtensionData.UnitNumber)"

            Write-Host "    SCSI $scsiId - $($disk.Name) ($diskSizeGB GB)" -ForegroundColor Gray
        }
    }

    Write-Host ""
}

# Summary and recommendations
Write-Host "`n[SUMMARY] SCSI Bus Sharing Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$allControllers = @($vm1, $vm2) | ForEach-Object { Get-ScsiController -VM $_ }
$noSharing = $allControllers | Where-Object { $_.BusSharingMode -eq "NoSharing" }

if ($noSharing) {
    Write-Host "[CRITICAL] Found SCSI controllers with NO SHARING!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Affected controllers:" -ForegroundColor Yellow
    $noSharing | ForEach-Object {
        Write-Host "  VM: $($_.Parent.Name) - $($_.Name)" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "[ACTION REQUIRED] Enable SCSI Bus Sharing:" -ForegroundColor Red
    Write-Host "  1. Shut down BOTH VMs" -ForegroundColor White
    Write-Host "  2. Edit Settings → SCSI Controller → SCSI Bus Sharing" -ForegroundColor White
    Write-Host "  3. Set to: Virtual (same ESXi host) or Physical (different hosts)" -ForegroundColor White
    Write-Host "  4. Apply changes to BOTH VMs" -ForegroundColor White
    Write-Host ""
    Write-Host "[WARNING] WITHOUT SCSI Bus Sharing:" -ForegroundColor Yellow
    Write-Host "  - No SCSI reservation protection!" -ForegroundColor Red
    Write-Host "  - BOTH VMs can write to shared disk simultaneously!" -ForegroundColor Red
    Write-Host "  - HIGH RISK OF DATA CORRUPTION!" -ForegroundColor Red
    Write-Host ""
} else {
    Write-Host "[OK] All SCSI controllers have Bus Sharing enabled!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Bus Sharing Modes in use:" -ForegroundColor Cyan
    $allControllers | Group-Object BusSharingMode | ForEach-Object {
        Write-Host "  $($_.Name): $($_.Count) controller(s)" -ForegroundColor White
    }
    Write-Host ""
    Write-Host "[SAFE] SCSI-3 Reservation protection is ACTIVE!" -ForegroundColor Green
    Write-Host "  - Only one VM can write to shared disk at a time" -ForegroundColor Green
    Write-Host "  - Data corruption risk: MINIMAL" -ForegroundColor Green
    Write-Host ""
}

# Check multi-writer flag (dangerous!)
Write-Host "`n[CHECK] Multi-Writer Flag (Advanced)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

foreach ($vm in @($vm1, $vm2)) {
    Write-Host "VM: $($vm.Name)" -ForegroundColor Cyan

    $disks = $vm | Get-HardDisk
    foreach ($disk in $disks) {
        $multiWriter = $disk.ExtensionData.Backing.Sharing

        if ($multiWriter -eq "sharingMultiWriter") {
            Write-Host "  $($disk.Name): Multi-Writer ENABLED" -ForegroundColor Red
            Write-Host "    [WARNING] This is DANGEROUS for NTFS!" -ForegroundColor Yellow
        } else {
            Write-Host "  $($disk.Name): Multi-Writer disabled (safe)" -ForegroundColor Green
        }
    }
    Write-Host ""
}

Disconnect-VIServer -Server $vCenterServer -Confirm:$false

Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Check Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
