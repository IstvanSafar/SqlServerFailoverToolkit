# ============================================================================
# Cluster Disk Information Query
# ============================================================================
# Shows all cluster disks with drive letters, sizes, and roles
# ============================================================================

Write-Host ""
Write-Host "=== CLUSTER DISK INFORMATION ===" -ForegroundColor Cyan
Write-Host ""

# Get Quorum configuration
Write-Host "[QUORUM CONFIGURATION]" -ForegroundColor Yellow
Write-Host ""
$quorum = Get-ClusterQuorum
Write-Host "  Quorum Type:     $($quorum.QuorumType)" -ForegroundColor White
Write-Host "  Quorum Resource: $($quorum.QuorumResource.Name)" -ForegroundColor $(if($quorum.QuorumResource){"Green"}else{"Gray"})
Write-Host ""

# Get all cluster Physical Disks
Write-Host "[CLUSTER DISKS]" -ForegroundColor Yellow
Write-Host ""

$clusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

if ($clusterDisks) {
    $diskInfo = @()

    foreach ($disk in $clusterDisks) {
        # Get partition info (drive letter and size)
        $partitionInfo = Get-ClusterParameter -InputObject $disk -Name DiskIdGuid -ErrorAction SilentlyContinue

        if ($partitionInfo) {
            $diskGuid = $partitionInfo.Value
            $volume = Get-Volume | Where-Object { $_.Path -like "*$diskGuid*" } | Select-Object -First 1

            if (-not $volume) {
                # Alternative method: Get disk by resource name
                $diskNumber = (Get-ClusterResource $disk.Name | Get-ClusterParameter DiskNumber -ErrorAction SilentlyContinue).Value
                if ($diskNumber -ne $null) {
                    $partition = Get-Partition -DiskNumber $diskNumber -ErrorAction SilentlyContinue |
                                 Where-Object { $_.DriveLetter } |
                                 Select-Object -First 1
                    if ($partition) {
                        $volume = Get-Volume -DriveLetter $partition.DriveLetter -ErrorAction SilentlyContinue
                    }
                }
            }

            $driveLetter = if ($volume) { "$($volume.DriveLetter):" } else { "N/A" }
            $sizeGB = if ($volume) { [Math]::Round($volume.Size / 1GB, 1) } else { "N/A" }
            $label = if ($volume) { $volume.FileSystemLabel } else { "N/A" }
        } else {
            $driveLetter = "N/A"
            $sizeGB = "N/A"
            $label = "N/A"
        }

        # Check if this is the quorum disk
        $isQuorum = ($disk.Name -eq $quorum.QuorumResource.Name)

        $diskInfo += [PSCustomObject]@{
            Name = $disk.Name
            State = $disk.State
            OwnerNode = $disk.OwnerNode
            DriveLetter = $driveLetter
            Label = $label
            SizeGB = $sizeGB
            IsQuorum = if($isQuorum){"YES"}else{""}
        }
    }

    # Display table
    $diskInfo | Format-Table Name, DriveLetter, Label, SizeGB, State, OwnerNode, IsQuorum -AutoSize

    Write-Host ""
    Write-Host "[DISK ROLES - Based on Drive Letters & Labels]" -ForegroundColor Yellow
    Write-Host ""

    foreach ($disk in $diskInfo) {
        $role = "Unknown"

        if ($disk.IsQuorum -eq "YES") {
            $role = "Quorum Witness"
        } elseif ($disk.Label -like "*Data*" -or $disk.DriveLetter -eq "D:") {
            $role = "SQL Data"
        } elseif ($disk.Label -like "*Log*" -or $disk.DriveLetter -eq "L:") {
            $role = "SQL Log"
        } elseif ($disk.Label -like "*Backup*" -or $disk.DriveLetter -eq "M:") {
            $role = "SQL Backup"
        } elseif ($disk.Label -like "*TempDB*" -or $disk.Label -like "*Temp*" -or $disk.DriveLetter -eq "E:") {
            $role = "SQL TempDB (shared)"
        }

        $roleColor = switch ($role) {
            "Quorum Witness" { "Yellow" }
            "SQL Data" { "Green" }
            "SQL Log" { "Cyan" }
            "SQL Backup" { "Magenta" }
            "SQL TempDB (shared)" { "Blue" }
            default { "Gray" }
        }

        Write-Host "  $($disk.Name) ($($disk.DriveLetter))" -NoNewline -ForegroundColor White
        Write-Host " → $role" -ForegroundColor $roleColor
    }

} else {
    Write-Host "[WARNING] No cluster disks found!" -ForegroundColor Yellow
    Write-Host "[INFO] Run 06-AddSharedDisks.ps1 to add shared storage to cluster" -ForegroundColor Cyan
}

Write-Host ""
Write-Host "[SQL FCI USABLE DISKS - Excluding Quorum]" -ForegroundColor Yellow
Write-Host ""

$sqlDisks = $clusterDisks | Where-Object { $_.Name -ne $quorum.QuorumResource.Name }

if ($sqlDisks) {
    Write-Host "SQL Server FCI can use these disks:" -ForegroundColor Green
    $sqlDisks | ForEach-Object {
        $diskDetail = $diskInfo | Where-Object { $_.Name -eq $_.Name }
        Write-Host "  - $($_.Name) ($($diskDetail.DriveLetter)) [$($diskDetail.Label)]" -ForegroundColor White
    }
} else {
    Write-Host "[WARNING] No SQL-usable disks found (all disks are quorum?)" -ForegroundColor Yellow
}

Write-Host ""
