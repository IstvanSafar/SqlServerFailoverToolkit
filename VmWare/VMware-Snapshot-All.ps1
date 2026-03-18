<#
.SYNOPSIS
    VMware Workstation batch snapshot utility for SQL FCI LAB environments

.DESCRIPTION
    Creates/lists/reverts/deletes snapshots for SQL FCI lab VMs.

    INTERACTIVE MODE (default): Asks which LAB configuration to snapshot.
    This prevents duplicate snapshots when both LAB configurations exist.

    Both LABs use SAME Windows hostnames/IPs, so only ONE LAB runs at a time.
    The script helps you select the correct LAB for snapshots.

.PARAMETER Action
    Snapshot action: Create, List, Revert, Delete (default: Create)

.PARAMETER SnapshotName
    Snapshot name (default: Snapshot-yyyy-MM-dd-HHmm)

.PARAMETER IncludeMemory
    Include VM memory state in snapshot (slower but preserves running state)

.PARAMETER ConfigProfile
    Select specific LAB configuration: default (File Share Witness) or diskwitness (Disk Witness)
    When specified, processes all VMs in that LAB (even if not running)

.PARAMETER AllVMs
    Process ALL VMs regardless of running state (both LAB configurations)

.EXAMPLE
    .\VMware-Snapshot-All.ps1
    Interactive mode - prompts you to select which LAB to snapshot (RECOMMENDED)

.EXAMPLE
    .\VMware-Snapshot-All.ps1 -ConfigProfile default
    Creates snapshot of LAB 1 VMs (File Share Witness): LAB-DC, SQLNODE1, SQLNODE2

.EXAMPLE
    .\VMware-Snapshot-All.ps1 -ConfigProfile diskwitness
    Creates snapshot of LAB 2 VMs (Disk Witness): LAB-DC-DiskWitness, SQLNODE1-DiskWitness, SQLNODE2-DiskWitness

.EXAMPLE
    .\VMware-Snapshot-All.ps1 -AllVMs
    Creates snapshot of ALL VMs (3 + 3 = 6 total if both LABs exist)

.EXAMPLE
    .\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Snapshot-2025-12-25-1400"
    Reverts RUNNING VMs to specified snapshot

.NOTES
    LAB 1 and LAB 2 are completely separate environments:
    - LAB 1: LAB-DC, SQLNODE1, SQLNODE2 (3 VMs)
    - LAB 2: LAB-DC-DiskWitness, SQLNODE1-DiskWitness, SQLNODE2-DiskWitness (3 VMs)

    The SQL nodes use SAME Windows hostnames (SQLNODE01/B) and IPs in both LABs,
    so only ONE LAB should run at a time. Interactive mode helps you select
    the correct LAB for snapshots.
#>

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Create","List","Revert","Delete")]
    [string]$Action = "Create",

    [Parameter(Mandatory=$false)]
    [string]$SnapshotName = "",

    [Parameter(Mandatory=$false)]
    [switch]$IncludeMemory = $false,

    [Parameter(Mandatory=$false)]
    [ValidateSet("default","diskwitness")]
    [string]$ConfigProfile = "",

    [Parameter(Mandatory=$false)]
    [switch]$AllVMs = $false
)

$ErrorActionPreference = "Stop"

# ==================== CONFIGURATION ====================

# VMware Workstation installation path
$VMwareInstallPath = "C:\Program Files (x86)\VMware\VMware Workstation"
if (-not (Test-Path $VMwareInstallPath)) {
    $VMwareInstallPath = "C:\Program Files\VMware\VMware Workstation"
}
$vmrun = "$VMwareInstallPath\vmrun.exe"

# VM paths (adjust to your setup)
$VMPath = "C:\VMware-Lab"

# All possible VMs (both LAB configurations)
$VMFolderSuffix = if ($ConfigProfile -eq "diskwitness") { "-DiskWitness" } else { "" }

$AllPossibleVMs = @(
    @{Name="LAB-DC"; Path="$VMPath\LAB-DC\LAB-DC.vmx"; LAB="default"},
    @{Name="SQLNODE1"; Path="$VMPath\SQLNODE1\SQLNODE1.vmx"; LAB="default"},
    @{Name="SQLNODE2"; Path="$VMPath\SQLNODE2\SQLNODE2.vmx"; LAB="default"},
    @{Name="LAB-DC-DiskWitness"; Path="$VMPath\LAB-DC-DiskWitness\LAB-DC-DiskWitness.vmx"; LAB="diskwitness"},
    @{Name="SQLNODE1-DiskWitness"; Path="$VMPath\SQLNODE1-DiskWitness\SQLNODE1-DiskWitness.vmx"; LAB="diskwitness"},
    @{Name="SQLNODE2-DiskWitness"; Path="$VMPath\SQLNODE2-DiskWitness\SQLNODE2-DiskWitness.vmx"; LAB="diskwitness"}
)

# Default snapshot name (timestamp-based)
if ([string]::IsNullOrEmpty($SnapshotName)) {
    $SnapshotName = "Snapshot-$(Get-Date -Format 'yyyy-MM-dd-HHmm')"
}

# ==================== VM SELECTION LOGIC ====================

# Determine which VMs to process
if ($AllVMs) {
    # Mode 1: ALL VMs
    $VMs = $AllPossibleVMs | Where-Object { Test-Path $_.Path }
    $mode = "ALL VMs (both LAB configurations)"
}
elseif (![string]::IsNullOrEmpty($ConfigProfile)) {
    # Mode 2: Specific LAB profile (non-interactive)
    $VMs = $AllPossibleVMs | Where-Object {
        ($_.LAB -eq $ConfigProfile -or $_.LAB -eq "Both") -and (Test-Path $_.Path)
    }
    $mode = "LAB: $ConfigProfile"
}
else {
    # Mode 3: INTERACTIVE - Ask user which LAB to snapshot
    Write-Host ""
    Write-Host "=== VMware Workstation Batch Snapshot Utility ===" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Multiple LAB configurations detected. Which one do you want to snapshot?" -ForegroundColor Yellow
    Write-Host ""

    # Check which LABs exist
    $lab1Exists = (Test-Path "$VMPath\SQLNODE1\SQLNODE1.vmx")
    $lab2Exists = (Test-Path "$VMPath\SQLNODE1-DiskWitness\SQLNODE1-DiskWitness.vmx")

    $options = @()
    $menuIndex = 1

    if ($lab1Exists) {
        Write-Host "  [$menuIndex] LAB 1 - File Share Witness (3 VMs)" -ForegroundColor White
        Write-Host "      VMs: LAB-DC, SQLNODE1, SQLNODE2" -ForegroundColor Gray
        Write-Host "      (Windows: LAB-DC, SQLNODE01, SQLNODE02)" -ForegroundColor DarkGray
        Write-Host ""
        $options += @{Index=$menuIndex; Profile="default"; Name="LAB 1 (File Share Witness)"}
        $menuIndex++
    }

    if ($lab2Exists) {
        Write-Host "  [$menuIndex] LAB 2 - Disk Witness (3 VMs)" -ForegroundColor White
        Write-Host "      VMs: LAB-DC-DiskWitness, SQLNODE1-DiskWitness, SQLNODE2-DiskWitness" -ForegroundColor Gray
        Write-Host "      (Windows: LAB-DC, SQLNODE01, SQLNODE02)" -ForegroundColor DarkGray
        Write-Host ""
        $options += @{Index=$menuIndex; Profile="diskwitness"; Name="LAB 2 (Disk Witness)"}
        $menuIndex++
    }

    $allIndex = $menuIndex
    Write-Host "  [$allIndex] BOTH LABs (all VMs - not recommended)" -ForegroundColor Yellow
    Write-Host ""

    if ($options.Count -eq 0) {
        Write-Host "ERROR: No LAB configurations found in $VMPath" -ForegroundColor Red
        exit 1
    }

    # Prompt user
    $validChoices = 1..$allIndex
    do {
        $choice = Read-Host "Select option [1-$allIndex]"
        if ($choice -match '^\d+$' -and [int]$choice -in $validChoices) {
            $choiceNum = [int]$choice
            break
        }
        Write-Host "Invalid choice. Please enter a number between 1 and $allIndex." -ForegroundColor Red
    } while ($true)

    if ($choiceNum -eq $allIndex) {
        # Both LABs selected
        $VMs = $AllPossibleVMs | Where-Object { Test-Path $_.Path }
        $mode = "BOTH LABs (user choice)"
    }
    else {
        # Specific LAB selected
        $selectedOption = $options | Where-Object { $_.Index -eq $choiceNum }
        $selectedProfile = $selectedOption.Profile
        $VMs = $AllPossibleVMs | Where-Object {
            ($_.LAB -eq $selectedProfile -or $_.LAB -eq "Both") -and (Test-Path $_.Path)
        }
        $mode = "$($selectedOption.Name) (user choice)"
    }
}

# ==================== VALIDATION ====================

Write-Host ""
Write-Host "=== VMware Workstation Batch Snapshot Utility ===" -ForegroundColor Cyan
Write-Host ""

# Check vmrun.exe
if (-not (Test-Path $vmrun)) {
    Write-Host "ERROR: vmrun.exe not found at: $vmrun" -ForegroundColor Red
    Write-Host "Please update VMwareInstallPath in this script." -ForegroundColor Yellow
    exit 1
}

Write-Host "VMware vmrun: $vmrun" -ForegroundColor Green
Write-Host "Mode: $mode" -ForegroundColor Cyan
Write-Host ""

# Check if any VMs selected
if ($VMs.Count -eq 0) {
    Write-Host "WARNING: No VMs selected!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Possible reasons:" -ForegroundColor Yellow
    Write-Host "  - No VMs are currently running (default mode)" -ForegroundColor Gray
    Write-Host "  - Selected LAB profile VMs don't exist" -ForegroundColor Gray
    Write-Host ""
    Write-Host "Try:" -ForegroundColor Cyan
    Write-Host "  .\VMware-Snapshot-All.ps1 -AllVMs          # Process all VMs" -ForegroundColor Gray
    Write-Host "  .\VMware-Snapshot-All.ps1 -ConfigProfile default" -ForegroundColor Gray
    Write-Host "  .\VMware-Snapshot-All.ps1 -ConfigProfile diskwitness" -ForegroundColor Gray
    exit 0
}

Write-Host "VMs to process: $($VMs.Count)" -ForegroundColor Cyan
$VMs | ForEach-Object { Write-Host "  - $($_.Name)" -ForegroundColor White }
Write-Host ""

# ==================== FUNCTIONS ====================

function Invoke-VMRun {
    param(
        [string]$Arguments
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $vmrun
    $psi.Arguments = $Arguments
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    $process.Start() | Out-Null

    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()

    return @{
        ExitCode = $process.ExitCode
        Output = $stdout
        Error = $stderr
    }
}

function Create-VMSnapshot {
    param(
        [string]$VMXPath,
        [string]$SnapshotName,
        [bool]$IncludeMemory
    )

    $memoryFlag = if ($IncludeMemory) { "" } else { "-quiesce" }
    $result = Invoke-VMRun "snapshot `"$VMXPath`" `"$SnapshotName`" $memoryFlag"

    return $result.ExitCode -eq 0
}

function List-VMSnapshots {
    param(
        [string]$VMXPath
    )

    $result = Invoke-VMRun "listSnapshots `"$VMXPath`""

    if ($result.ExitCode -eq 0) {
        return $result.Output
    } else {
        return "No snapshots found"
    }
}

function Revert-VMSnapshot {
    param(
        [string]$VMXPath,
        [string]$SnapshotName
    )

    $result = Invoke-VMRun "revertToSnapshot `"$VMXPath`" `"$SnapshotName`""

    return $result.ExitCode -eq 0
}

function Delete-VMSnapshot {
    param(
        [string]$VMXPath,
        [string]$SnapshotName
    )

    $result = Invoke-VMRun "deleteSnapshot `"$VMXPath`" `"$SnapshotName`""

    return $result.ExitCode -eq 0
}

# ==================== MAIN LOGIC ====================

switch ($Action) {
    "Create" {
        Write-Host "=== Creating Snapshots ===" -ForegroundColor Cyan
        Write-Host "Snapshot Name: $SnapshotName" -ForegroundColor White
        Write-Host "Include Memory: $IncludeMemory" -ForegroundColor White
        Write-Host ""

        $jobs = @()

        # Start all snapshots in parallel (background jobs)
        foreach ($vm in $VMs) {
            Write-Host "Starting: $($vm.Name)..." -ForegroundColor Yellow

            $job = Start-Job -ScriptBlock {
                param($vmrun, $vmxPath, $snapshotName, $includeMemory)

                $memoryFlag = if ($includeMemory) { "" } else { "-quiesce" }

                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $vmrun
                $psi.Arguments = "snapshot `"$vmxPath`" `"$snapshotName`" $memoryFlag"
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true

                $process = New-Object System.Diagnostics.Process
                $process.StartInfo = $psi
                $process.Start() | Out-Null
                $process.WaitForExit()

                return @{
                    ExitCode = $process.ExitCode
                    VMName = (Split-Path $vmxPath -Leaf) -replace '\.vmx$',''
                }
            } -ArgumentList $vmrun, $vm.Path, $SnapshotName, $IncludeMemory

            $jobs += @{Job=$job; VMName=$vm.Name}
        }

        Write-Host ""
        Write-Host "All snapshots started in parallel. Waiting for completion..." -ForegroundColor Cyan
        Write-Host "This may take several minutes depending on VM size." -ForegroundColor Yellow
        Write-Host ""

        # Wait for all jobs to complete
        $results = @()
        foreach ($jobInfo in $jobs) {
            Write-Host "Waiting for: $($jobInfo.VMName)..." -ForegroundColor Yellow -NoNewline

            $jobResult = Receive-Job -Job $jobInfo.Job -Wait
            Remove-Job -Job $jobInfo.Job

            if ($jobResult.ExitCode -eq 0) {
                Write-Host " SUCCESS" -ForegroundColor Green
                $results += [PSCustomObject]@{VM=$jobInfo.VMName; Status="Success"}
            } else {
                Write-Host " FAILED" -ForegroundColor Red
                $results += [PSCustomObject]@{VM=$jobInfo.VMName; Status="Failed"}
            }
        }

        Write-Host ""
        Write-Host "=== Summary ===" -ForegroundColor Cyan
        $results | Format-Table -AutoSize

        $successCount = ($results | Where-Object {$_.Status -eq "Success"}).Count
        Write-Host "Snapshots created: $successCount / $($VMs.Count)" -ForegroundColor $(if($successCount -eq $VMs.Count){"Green"}else{"Yellow"})
    }

    "List" {
        Write-Host "=== Listing Snapshots ===" -ForegroundColor Cyan
        Write-Host ""

        foreach ($vm in $VMs) {
            Write-Host "$($vm.Name):" -ForegroundColor Yellow
            $snapshots = List-VMSnapshots -VMXPath $vm.Path
            Write-Host $snapshots -ForegroundColor White
            Write-Host ""
        }
    }

    "Revert" {
        if ([string]::IsNullOrEmpty($SnapshotName)) {
            Write-Host "ERROR: -SnapshotName required for Revert action!" -ForegroundColor Red
            exit 1
        }

        Write-Host "=== Reverting to Snapshot ===" -ForegroundColor Cyan
        Write-Host "Snapshot Name: $SnapshotName" -ForegroundColor White
        Write-Host ""
        Write-Host "WARNING: This will revert all VMs to snapshot '$SnapshotName'!" -ForegroundColor Yellow
        $confirm = Read-Host "Are you sure? (Y/N)"

        if ($confirm -ne "Y" -and $confirm -ne "y") {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }

        $results = @()

        foreach ($vm in $VMs) {
            Write-Host "Reverting: $($vm.Name)..." -ForegroundColor Yellow -NoNewline

            $success = Revert-VMSnapshot -VMXPath $vm.Path -SnapshotName $SnapshotName

            if ($success) {
                Write-Host " SUCCESS" -ForegroundColor Green
                $results += [PSCustomObject]@{VM=$vm.Name; Status="Success"}
            } else {
                Write-Host " FAILED" -ForegroundColor Red
                $results += [PSCustomObject]@{VM=$vm.Name; Status="Failed"}
            }
        }

        Write-Host ""
        Write-Host "=== Summary ===" -ForegroundColor Cyan
        $results | Format-Table -AutoSize
    }

    "Delete" {
        if ([string]::IsNullOrEmpty($SnapshotName)) {
            Write-Host "ERROR: -SnapshotName required for Delete action!" -ForegroundColor Red
            exit 1
        }

        Write-Host "=== Deleting Snapshot ===" -ForegroundColor Cyan
        Write-Host "Snapshot Name: $SnapshotName" -ForegroundColor White
        Write-Host ""
        Write-Host "WARNING: This will delete snapshot '$SnapshotName' from all VMs!" -ForegroundColor Yellow
        $confirm = Read-Host "Are you sure? (Y/N)"

        if ($confirm -ne "Y" -and $confirm -ne "y") {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }

        $results = @()

        foreach ($vm in $VMs) {
            Write-Host "Deleting from: $($vm.Name)..." -ForegroundColor Yellow -NoNewline

            $success = Delete-VMSnapshot -VMXPath $vm.Path -SnapshotName $SnapshotName

            if ($success) {
                Write-Host " SUCCESS" -ForegroundColor Green
                $results += [PSCustomObject]@{VM=$vm.Name; Status="Success"}
            } else {
                Write-Host " FAILED" -ForegroundColor Red
                $results += [PSCustomObject]@{VM=$vm.Name; Status="Failed"}
            }
        }

        Write-Host ""
        Write-Host "=== Summary ===" -ForegroundColor Cyan
        $results | Format-Table -AutoSize
    }
}

Write-Host ""
Write-Host "Script complete!" -ForegroundColor Green
Write-Host ""
