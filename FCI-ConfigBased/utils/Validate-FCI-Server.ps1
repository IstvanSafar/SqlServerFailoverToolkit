<#
.SYNOPSIS
    Validates physical server configuration for SQL Server FCI deployment.

.DESCRIPTION
    Validates server-level settings on each FCI node:
    - Shared disk availability and configuration
    - SCSI controller types
    - Disk formatting (NTFS, 64KB allocation unit)
    - Windows Server best practices (Power Plan, LPIM, IFI)
    - Cluster configuration (if cluster exists)
    - VMware best practices (where detectable from Windows)

.PARAMETER ConfigPath
    Optional path to config file. If not specified, uses hierarchical config merge.

.EXAMPLE
    .\Validate-FCI-Server.ps1
    # Validates current server using config from config-vmware.ini or config.ini

.EXAMPLE
    .\Validate-FCI-Server.ps1 -ConfigPath "..\config-vmware-Production.ini"
    # Validates using specific config file

.NOTES
    Author: Istvan Safar
    Date: 2026-01-10
    Prerequisites:
    - Run on EACH cluster node
    - Administrator rights required
    - Run AFTER storage is configured (04-InitializeSharedStorage.ps1)
#>

[CmdletBinding()]
param(
    [string]$ConfigPath = $null
)

$ErrorActionPreference = "Stop"

# Import ConfigHelper module
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  FCI Server Configuration Validator" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
Write-Host ""

# Load configuration
try {
    $Config = if ($ConfigPath) {
        Get-Config -ConfigPath $ConfigPath
    } else {
        Get-Config
    }
    Write-Host "[OK] Config file loaded successfully" -ForegroundColor Green
}
catch {
    Write-Host "[ERROR] Failed to load config file" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# VALIDATION RESULTS
# ============================================================================
$result = @{
    Errors = @()
    Warnings = @()
    Info = @()
    HasErrors = $false
    HasWarnings = $false
}

# ============================================================================
# 1. POWER PLAN VALIDATION
# ============================================================================
Write-Host "[1] Power Plan Validation" -ForegroundColor Green
Write-Host "=========================" -ForegroundColor Green
Write-Host ""

try {
    $currentPlan = powercfg /getactivescheme

    if ($currentPlan -match "High performance") {
        Write-Host "[OK] Power Plan: High Performance" -ForegroundColor Green
        $result.Info += "Power Plan correctly set to High Performance"
    } else {
        $planName = if ($currentPlan -match "\(([^)]+)\)") { $matches[1] } else { "Unknown" }
        $result.Warnings += "Power Plan is '$planName' (should be 'High Performance' for SQL Server)"
        Write-Host "[WARNING] Power Plan: $planName (should be High Performance)" -ForegroundColor Yellow
    }
} catch {
    $result.Warnings += "Cannot determine Power Plan: $($_.Exception.Message)"
    Write-Host "[WARNING] Cannot check Power Plan" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# 2. PAGEFILE VALIDATION
# ============================================================================
Write-Host "[2] Pagefile Validation" -ForegroundColor Green
Write-Host "=======================" -ForegroundColor Green
Write-Host ""

try {
    # Check if automatic pagefile management is enabled
    $computerSystem = Get-WmiObject Win32_ComputerSystem
    $autoManaged = $computerSystem.AutomaticManagedPagefile

    if ($autoManaged) {
        # Automatic pagefile management - BEST PRACTICE
        Write-Host "[OK] Pagefile: Automatic (System-managed) - BEST PRACTICE" -ForegroundColor Green
        Write-Host "     Windows automatically manages pagefile size based on system needs" -ForegroundColor Green
        $result.Info += "Pagefile: Automatic (System-managed) - Windows handles this optimally"

    } else {
        # Manual pagefile settings
        $pagefiles = Get-WmiObject Win32_PageFileSetting

        if ($pagefiles) {
            foreach ($pf in $pagefiles) {
                $drive = $pf.Name.Substring(0,2)

                if ($pf.InitialSize -eq 0 -and $pf.MaximumSize -eq 0) {
                    # Manually set to System-managed (0,0)
                    Write-Host "[OK] Pagefile: $drive (System-managed)" -ForegroundColor Green
                    $result.Info += "Pagefile on $drive - System-managed"
                } else {
                    # Custom size - NOT RECOMMENDED
                    $initialGB = [Math]::Round($pf.InitialSize / 1024, 1)
                    $maxGB = [Math]::Round($pf.MaximumSize / 1024, 1)
                    Write-Host "[WARNING] Pagefile: $drive (Custom: $initialGB GB - $maxGB GB)" -ForegroundColor Yellow
                    Write-Host "          Manual pagefile sizing is NOT recommended" -ForegroundColor Yellow
                    Write-Host "          Windows automatic management works best for SQL Server" -ForegroundColor Yellow
                    $result.Warnings += "Pagefile manually configured on $drive (${initialGB}GB-${maxGB}GB) - consider using Automatic"
                }
            }

            Write-Host ""
            Write-Host "  [RECOMMENDATION] Enable automatic pagefile management:" -ForegroundColor Cyan
            Write-Host "    System Properties -> Advanced -> Performance Settings -> Advanced" -ForegroundColor White
            Write-Host "    -> Virtual Memory -> Check 'Automatically manage paging file size'" -ForegroundColor White

        } else {
            # No pagefile configured at all - CRITICAL ERROR
            $result.Errors += "No pagefile configured! SQL Server requires pagefile for memory management"
            Write-Host "[ERROR] No pagefile found!" -ForegroundColor Red
            Write-Host ""
            Write-Host "  SQL Server REQUIRES a pagefile to function properly!" -ForegroundColor Yellow
            Write-Host "  Enable automatic pagefile management immediately:" -ForegroundColor Yellow
            Write-Host "    System Properties -> Advanced -> Performance Settings -> Advanced" -ForegroundColor White
            Write-Host "    -> Virtual Memory -> Check 'Automatically manage paging file size'" -ForegroundColor White
        }
    }

} catch {
    $result.Warnings += "Cannot check pagefile configuration: $($_.Exception.Message)"
    Write-Host "[WARNING] Cannot check pagefile" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# 3. LOCK PAGES IN MEMORY (LPIM) VALIDATION
# ============================================================================
Write-Host "[3] Lock Pages in Memory (LPIM) Validation" -ForegroundColor Green
Write-Host "===========================================" -ForegroundColor Green
Write-Host ""

# Check if LPIM should be enabled from config
$enableLPIM = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "EnableLockPagesInMemory" -Default "False"

if ($enableLPIM -eq "True" -or $enableLPIM -eq "1") {
    Write-Host "[CONFIG] LPIM is ENABLED in config.ini" -ForegroundColor Cyan

    # Check SQL ERRORLOG for LPIM status
    $errorlogPaths = @(
        "C:\Program Files\Microsoft SQL Server\MSSQL*.MSSQLSERVER\MSSQL\Log\ERRORLOG",
        "D:\MSSQL\ERRORLOG",
        "D:\SQLData\ERRORLOG"
    )

    $lpimFound = $false
    foreach ($pattern in $errorlogPaths) {
        $errorlog = Get-ChildItem $pattern -ErrorAction SilentlyContinue | Select-Object -First 1

        if ($errorlog -and (Test-Path $errorlog.FullName)) {
            $lpimStatus = Get-Content $errorlog.FullName | Select-String "locked pages" | Select-Object -Last 1

            if ($lpimStatus) {
                if ($lpimStatus -match 'enabled|allocated') {
                    Write-Host "[OK] LPIM is ENABLED in SQL Server" -ForegroundColor Green
                    $result.Info += "Lock Pages in Memory is active"
                    $lpimFound = $true
                } else {
                    $result.Warnings += "LPIM is configured but not active in SQL Server (check ERRORLOG)"
                    Write-Host "[WARNING] LPIM not active in SQL Server" -ForegroundColor Yellow
                    $lpimFound = $true
                }
                break
            }
        }
    }

    if (-not $lpimFound) {
        $result.Warnings += "Cannot verify LPIM status (SQL Server ERRORLOG not found or not yet started)"
        Write-Host "[WARNING] Cannot verify LPIM (ERRORLOG not accessible)" -ForegroundColor Yellow
    }
} else {
    Write-Host "[INFO] LPIM is DISABLED in config.ini (normal for VMware with memory reservation)" -ForegroundColor Cyan
    $result.Info += "Lock Pages in Memory disabled in config (expected for VMware)"
}

Write-Host ""

# ============================================================================
# 4. INSTANT FILE INITIALIZATION (IFI) VALIDATION
# ============================================================================
Write-Host "[4] Instant File Initialization (IFI) Validation" -ForegroundColor Green
Write-Host "=================================================" -ForegroundColor Green
Write-Host ""

$ifiFound = $false
foreach ($pattern in $errorlogPaths) {
    $errorlog = Get-ChildItem $pattern -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($errorlog -and (Test-Path $errorlog.FullName)) {
        $ifiStatus = Get-Content $errorlog.FullName | Select-String "Database Instant File Initialization" | Select-Object -Last 1

        if ($ifiStatus) {
            if ($ifiStatus -match 'enabled') {
                Write-Host "[OK] IFI is ENABLED in SQL Server" -ForegroundColor Green
                $result.Info += "Instant File Initialization is enabled"
                $ifiFound = $true
            } else {
                $result.Warnings += "IFI is DISABLED (SQL Server startup will be slower)"
                Write-Host "[WARNING] IFI is DISABLED" -ForegroundColor Yellow
                $ifiFound = $true
            }
            break
        }
    }
}

if (-not $ifiFound) {
    $result.Warnings += "Cannot verify IFI status (SQL Server ERRORLOG not found or not yet started)"
    Write-Host "[WARNING] Cannot verify IFI (ERRORLOG not accessible)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# 5. SAN POLICY VALIDATION
# ============================================================================
Write-Host "[5] SAN Policy Validation" -ForegroundColor Green
Write-Host "=========================" -ForegroundColor Green
Write-Host ""

$sanPolicyValue = $null

# Method 1: Try Get-StorageSetting (Windows Server 2012 R2+)
try {
    $sanPolicy = Get-StorageSetting -ErrorAction SilentlyContinue

    if ($sanPolicy -and $sanPolicy.NewDiskPolicy) {
        $sanPolicyValue = $sanPolicy.NewDiskPolicy
    }
} catch {
    # Silent fail, will try diskpart fallback
}

# Method 2: Fallback to diskpart (works on all Windows versions)
if (-not $sanPolicyValue) {
    try {
        $diskpartScript = @"
san
exit
"@
        $diskpartOutput = $diskpartScript | diskpart 2>&1

        # Parse diskpart output
        # Expected output: "SAN Policy : OnlineAll" or "SAN Policy : OfflineShared"
        $sanLine = $diskpartOutput | Where-Object { $_ -match "SAN Policy\s*:\s*(\w+)" }

        if ($sanLine -match "SAN Policy\s*:\s*(\w+)") {
            $sanPolicyValue = $matches[1]
        }
    } catch {
        # Both methods failed
    }
}

# Validate SAN Policy (informational - not enforcing change)
if ($sanPolicyValue) {
    Write-Host "[INFO] Current SAN Policy: $sanPolicyValue" -ForegroundColor Cyan
    Write-Host ""

    if ($sanPolicyValue -eq "OfflineShared") {
        Write-Host "[OK] SAN Policy: OfflineShared (Windows Server default - correct for SQL FCI)" -ForegroundColor Green
        Write-Host "     Shared disks remain offline until cluster service brings them online" -ForegroundColor Green
        Write-Host "     This prevents data corruption from simultaneous node access" -ForegroundColor Green
        $result.Info += "SAN Policy: OfflineShared (Windows Server default, safe for SQL FCI)"

    } elseif ($sanPolicyValue -eq "OnlineAll") {
        Write-Host "[WARNING] SAN Policy: OnlineAll" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  What this means:" -ForegroundColor Yellow
        Write-Host "    - ALL disks (including shared) come online automatically at boot" -ForegroundColor White
        Write-Host "    - If both nodes boot simultaneously, both try to access shared disks" -ForegroundColor White
        Write-Host "    - Microsoft warning: 'Can lead to data corruption if disks are shared'" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [INFO] Windows Server default is OfflineShared for shared storage safety" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  If this was intentionally changed for your environment, document why." -ForegroundColor Yellow
        Write-Host "  If unsure, consider consulting with your infrastructure team." -ForegroundColor Yellow
        Write-Host ""
        $result.Warnings += "SAN Policy is OnlineAll (not Windows Server default; verify intentional)"

    } else {
        Write-Host "[INFO] SAN Policy: $sanPolicyValue (uncommon setting)" -ForegroundColor Cyan
        Write-Host "      Verify this is intentional for your environment" -ForegroundColor Yellow
        $result.Info += "SAN Policy: $sanPolicyValue (uncommon - verify intentional)"
    }

} else {
    $result.Warnings += "Cannot determine SAN Policy (check manually with diskpart)"
    Write-Host "[WARNING] Cannot check SAN Policy" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  MANUAL CHECK:" -ForegroundColor Yellow
    Write-Host "    Run: diskpart" -ForegroundColor White
    Write-Host "    DISKPART> san" -ForegroundColor White
    Write-Host ""
    Write-Host "  Windows Server default: SAN Policy : OfflineShared" -ForegroundColor Green
    Write-Host ""
}

Write-Host ""

# ============================================================================
# 6. DISK CONFIGURATION VALIDATION
# ============================================================================
Write-Host "[6] Disk Configuration Validation" -ForegroundColor Green
Write-Host "==================================" -ForegroundColor Green
Write-Host ""

# Expected drives from config
$expectedDrives = @{
    "SharedTempDBDrive" = @{
        Label = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBLabel" -Default "SQL_TempDB"
        Size = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBSizeGB" -Default 500
    }
    "SharedDataDrive" = @{
        Label = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataLabel" -Default "SQL_Data"
        Size = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataSizeGB" -Default 5120
    }
    "SharedLogDrive" = @{
        Label = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogLabel" -Default "SQL_Log"
        Size = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogSizeGB" -Default 1024
    }
    "SharedBackupDrive" = @{
        Label = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupLabel" -Default "SQL_Backup"
        Size = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedBackupSizeGB" -Default 2048
    }
}

# Check if any expected drives are already formatted (POST-deployment mode)
$formattedDriveCount = 0
foreach ($driveKey in $expectedDrives.Keys) {
    $driveLetter = Get-ConfigValue -Config $Config -Section "Storage" -Key $driveKey -Default $null
    if ($driveLetter) {
        $driveLetter = $driveLetter.TrimEnd(':')
        $volume = Get-Volume -DriveLetter $driveLetter -ErrorAction SilentlyContinue
        if ($volume) { $formattedDriveCount++ }
    }
}

$isPostDeployment = $formattedDriveCount -gt 0

if ($isPostDeployment) {
    # ========================================================================
    # POST-DEPLOYMENT MODE: Validate formatted drives
    # ========================================================================
    Write-Host "[MODE] POST-deployment validation (disks already formatted)" -ForegroundColor Cyan
    Write-Host ""

    foreach ($driveKey in $expectedDrives.Keys) {
        $driveLetter = Get-ConfigValue -Config $Config -Section "Storage" -Key $driveKey -Default $null

        if (-not $driveLetter) { continue }

        $driveLetter = $driveLetter.TrimEnd(':')
        $expectedLabel = $expectedDrives[$driveKey].Label
        $expectedSizeGB = [int]$expectedDrives[$driveKey].Size

        Write-Host "  Checking $driveLetter`: drive..." -ForegroundColor Cyan

        # Check if drive exists
        $volume = Get-Volume -DriveLetter $driveLetter -ErrorAction SilentlyContinue

        if ($volume) {
            # Drive exists - check configuration
            $actualSizeGB = [Math]::Round($volume.Size / 1GB, 1)

            # Label check
            if ($volume.FileSystemLabel -eq $expectedLabel) {
                Write-Host "    [OK] Label: $($volume.FileSystemLabel)" -ForegroundColor Green
            } else {
                $result.Warnings += "$driveLetter`: Label is '$($volume.FileSystemLabel)' (expected: '$expectedLabel')"
                Write-Host "    [WARNING] Label: $($volume.FileSystemLabel) (expected: $expectedLabel)" -ForegroundColor Yellow
            }

            # Size check (allow 10% tolerance)
            $tolerance = $expectedSizeGB * 0.1
            if ($actualSizeGB -ge ($expectedSizeGB - $tolerance) -and $actualSizeGB -le ($expectedSizeGB + $tolerance)) {
                Write-Host "    [OK] Size: $actualSizeGB GB (expected: $expectedSizeGB GB)" -ForegroundColor Green
            } else {
                $result.Warnings += "$driveLetter`: Size is $actualSizeGB GB (expected: ~$expectedSizeGB GB)"
                Write-Host "    [WARNING] Size: $actualSizeGB GB (expected: $expectedSizeGB GB)" -ForegroundColor Yellow
            }

            # File system check
            if ($volume.FileSystem -eq "NTFS") {
                Write-Host "    [OK] File System: NTFS" -ForegroundColor Green
            } else {
                $result.Errors += "$driveLetter`: File system is $($volume.FileSystem) (must be NTFS)"
                Write-Host "    [ERROR] File System: $($volume.FileSystem) (must be NTFS)" -ForegroundColor Red
            }

            # Allocation unit size check (requires WMI)
            try {
                $partition = Get-Partition -DriveLetter $driveLetter -ErrorAction SilentlyContinue
                if ($partition) {
                    $disk = Get-Disk -Number $partition.DiskNumber -ErrorAction SilentlyContinue
                    $volPath = "\\.\$driveLetter`:"
                    $volumeInfo = Get-WmiObject -Query "SELECT * FROM Win32_Volume WHERE DeviceID='$($volPath -replace '\\','\\')'" -ErrorAction SilentlyContinue

                    if ($volumeInfo -and $volumeInfo.BlockSize) {
                        $blockSizeKB = $volumeInfo.BlockSize / 1KB
                        if ($volumeInfo.BlockSize -eq 65536) {
                            Write-Host "    [OK] Allocation Unit Size: 64 KB" -ForegroundColor Green
                        } else {
                            $result.Warnings += "$driveLetter`: Allocation unit is $blockSizeKB KB (should be 64 KB for SQL Server)"
                            Write-Host "    [WARNING] Allocation Unit Size: $blockSizeKB KB (should be 64 KB)" -ForegroundColor Yellow
                        }
                    }
                }
            } catch {
                # Silent fail - allocation unit check is informational
            }

            Write-Host ""

        } else {
            # Drive does not exist
            $result.Errors += "$driveLetter`: drive not found (expected: $expectedLabel, ${expectedSizeGB}GB)"
            Write-Host "    [ERROR] Drive $driveLetter`: not found!" -ForegroundColor Red
            Write-Host ""
        }
    }

} else {
    # ========================================================================
    # PRE-DEPLOYMENT MODE: Validate RAW disks are visible
    # ========================================================================
    Write-Host "[MODE] PRE-deployment validation (checking RAW disks)" -ForegroundColor Cyan
    Write-Host ""

    # Refresh storage cache
    try {
        Update-HostStorageCache -ErrorAction SilentlyContinue
    } catch {
        # Ignore errors on older Windows versions
    }

    # Get all RAW disks (unformatted)
    $rawDisks = Get-Disk | Where-Object {
        $_.PartitionStyle -eq 'RAW' -and $_.Number -ne $null
    }

    if ($rawDisks.Count -eq 0) {
        $result.Errors += "No RAW disks found! Your infrastructure team should add shared VMDK disks in vSphere."
        Write-Host "  [ERROR] No RAW disks detected!" -ForegroundColor Red
        Write-Host ""
        Write-Host "  TROUBLESHOOTING:" -ForegroundColor Yellow
        Write-Host "    1. Check vSphere: Are shared VMDK disks added to BOTH VMs?" -ForegroundColor White
        Write-Host "    2. Check SCSI controller: SCSI 1 should be Physical Bus Sharing" -ForegroundColor White
        Write-Host "    3. Run: Get-Disk | Format-Table Number,FriendlyName,Size,PartitionStyle,BusType" -ForegroundColor White
        Write-Host ""
    } else {
        Write-Host "  [OK] Found $($rawDisks.Count) RAW disk(s)" -ForegroundColor Green
        Write-Host ""

        # List all RAW disks
        Write-Host "  RAW Disks detected:" -ForegroundColor Cyan
        foreach ($disk in $rawDisks) {
            $sizeGB = [Math]::Round($disk.Size / 1GB, 1)
            Write-Host "    Disk $($disk.Number): $sizeGB GB - $($disk.BusType) - $($disk.FriendlyName)" -ForegroundColor White
        }
        Write-Host ""

        # Validate expected disk count (TempDB + Data + Log + Backup = 4, or +1 for witness)
        $quorumType = Get-ConfigValue -Config $Config -Section "Quorum" -Key "QuorumType" -Default "CloudWitness"
        $expectedDiskCount = if ($quorumType -eq "NodeAndDiskMajority") { 5 } else { 4 }

        if ($rawDisks.Count -eq $expectedDiskCount) {
            Write-Host "  [OK] Disk count matches config: $($rawDisks.Count) disks" -ForegroundColor Green
            $result.Info += "RAW disk count: $($rawDisks.Count) (expected: $expectedDiskCount)"
        } elseif ($rawDisks.Count -lt $expectedDiskCount) {
            $result.Warnings += "Found $($rawDisks.Count) RAW disks, expected $expectedDiskCount (check vSphere shared VMDK configuration)"
            Write-Host "  [WARNING] Expected $expectedDiskCount RAW disks, found $($rawDisks.Count)" -ForegroundColor Yellow
        } else {
            $result.Info += "Found $($rawDisks.Count) RAW disks (more than expected $expectedDiskCount - may include extra disks)"
            Write-Host "  [INFO] Found $($rawDisks.Count) RAW disks (expected: $expectedDiskCount)" -ForegroundColor Cyan
        }

        Write-Host ""
        Write-Host "  NEXT STEPS:" -ForegroundColor Yellow
        Write-Host "    1. Run on PRIMARY node only: 04-InitializeSharedStorage.ps1" -ForegroundColor White
        Write-Host "    2. This will format RAW disks with 64KB allocation unit" -ForegroundColor White
        Write-Host "    3. After formatting, re-run this validator to check POST-deployment" -ForegroundColor White
        Write-Host ""
    }
}

# ============================================================================
# 7. CLUSTER VALIDATION (if cluster exists)
# ============================================================================
Write-Host "[7] Cluster Configuration Validation" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green
Write-Host ""

try {
    $cluster = Get-Cluster -ErrorAction SilentlyContinue

    if ($cluster) {
        Write-Host "[OK] Node is part of cluster: $($cluster.Name)" -ForegroundColor Green
        $result.Info += "Cluster: $($cluster.Name)"

        # Check cluster timeouts
        $sameSubnet = $cluster.SameSubnetThreshold
        $crossSubnet = $cluster.CrossSubnetThreshold

        Write-Host "  Same Subnet Threshold: $sameSubnet" -ForegroundColor $(if ($sameSubnet -eq 10) { "Green" } else { "Yellow" })
        Write-Host "  Cross Subnet Threshold: $crossSubnet" -ForegroundColor $(if ($crossSubnet -eq 20) { "Green" } else { "Yellow" })

        if ($sameSubnet -ne 10) {
            $result.Warnings += "Cluster SameSubnetThreshold is $sameSubnet (recommended: 10 for VMware)"
        }

        if ($crossSubnet -ne 20) {
            $result.Warnings += "Cluster CrossSubnetThreshold is $crossSubnet (recommended: 20 for VMware)"
        }

        # Check cluster disks
        Write-Host ""
        Write-Host "  Cluster Shared Disks:" -ForegroundColor Cyan
        $clusterDisks = Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk"

        if ($clusterDisks) {
            foreach ($disk in $clusterDisks) {
                $diskInfo = $disk | Get-ClusterParameter
                $diskLetter = ($diskInfo | Where-Object Name -eq "DriveLetter").Value
                $state = $disk.State

                $stateColor = switch ($state) {
                    "Online" { "Green" }
                    "Offline" { "Yellow" }
                    default { "Red" }
                }

                Write-Host "    $diskLetter`: $($disk.Name) - $state" -ForegroundColor $stateColor

                if ($state -ne "Online") {
                    $result.Warnings += "Cluster disk $diskLetter`: ($($disk.Name)) is $state (should be Online)"
                }
            }
        } else {
            $result.Warnings += "No cluster shared disks found (cluster may not be fully configured)"
            Write-Host "    [WARNING] No cluster shared disks found" -ForegroundColor Yellow
        }

    } else {
        Write-Host "[INFO] Node is not yet part of a cluster" -ForegroundColor Cyan
        $result.Info += "Node not yet clustered (expected during pre-cluster validation)"
    }
} catch {
    Write-Host "[INFO] Cluster validation skipped (cluster not configured)" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# 8. VMWARE BEST PRACTICES (where detectable)
# ============================================================================
Write-Host "[8] VMware Best Practices Validation" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green
Write-Host ""

# Check if running in VMware
try {
    $biosInfo = Get-WmiObject Win32_BIOS -ErrorAction SilentlyContinue
    $computerSystem = Get-WmiObject Win32_ComputerSystem -ErrorAction SilentlyContinue

    $isVMware = ($computerSystem.Manufacturer -like "*VMware*") -or ($biosInfo.Manufacturer -like "*VMware*")

    if ($isVMware) {
        Write-Host "[INFO] Running in VMware environment" -ForegroundColor Cyan
        $result.Info += "VMware virtual machine detected"

        # Check VMware Tools
        $vmwareTools = Get-Service "VMTools" -ErrorAction SilentlyContinue

        if ($vmwareTools) {
            if ($vmwareTools.Status -eq "Running") {
                Write-Host "  [OK] VMware Tools: Running" -ForegroundColor Green
            } else {
                $result.Warnings += "VMware Tools service is not running (should be running)"
                Write-Host "  [WARNING] VMware Tools: $($vmwareTools.Status)" -ForegroundColor Yellow
            }
        } else {
            $result.Warnings += "VMware Tools not found (should be installed for optimal performance)"
            Write-Host "  [WARNING] VMware Tools: Not installed" -ForegroundColor Yellow
        }

        # SCSI Controller check (PVSCSI recommended)
        # Note: This is difficult to detect from Windows guest OS
        # Best checked from vSphere Client or ESXi logs
        Write-Host "  [INFO] SCSI Controller: Check from vSphere Client (should be PVSCSI)" -ForegroundColor Cyan
        $result.Info += "SCSI controller type: Verify PVSCSI in vSphere Client"

    } else {
        Write-Host "[INFO] Not running in VMware (Physical or other hypervisor)" -ForegroundColor Cyan
        $result.Info += "Physical server or non-VMware hypervisor detected"
    }
} catch {
    Write-Host "[WARNING] Cannot detect virtualization platform" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# 9. SQL SERVER INSTALLATION MEDIA VALIDATION
# ============================================================================
Write-Host "[9] SQL Server Installation Media Validation" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""

# Get SQL media paths from config
$sqlMediaPath = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLMediaPath" -Default $null
$targetCU = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "TargetCU" -Default "None"
$cuPath = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "CUPath" -Default $null

if ($sqlMediaPath) {
    Write-Host "  Checking SQL Media Path..." -ForegroundColor Cyan
    Write-Host "  Path: $sqlMediaPath" -ForegroundColor Gray
    Write-Host ""

    # Check if media path exists
    if (Test-Path $sqlMediaPath -ErrorAction SilentlyContinue) {
        Write-Host "    [OK] SQL Media Path is accessible" -ForegroundColor Green

        # Check for setup.exe
        $setupExe = Join-Path $sqlMediaPath "setup.exe"
        if (Test-Path $setupExe -ErrorAction SilentlyContinue) {
            Write-Host "    [OK] setup.exe found" -ForegroundColor Green
            $result.Info += "SQL installation media accessible: $sqlMediaPath"
        } else {
            $result.Errors += "setup.exe not found in SQL Media Path: $sqlMediaPath"
            Write-Host "    [ERROR] setup.exe not found!" -ForegroundColor Red
            Write-Host ""
            Write-Host "    Expected: $setupExe" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "    Verify SQL Server installation media is properly extracted" -ForegroundColor Yellow
        }
    } else {
        $result.Errors += "SQL Media Path not accessible: $sqlMediaPath"
        Write-Host "    [ERROR] SQL Media Path NOT accessible!" -ForegroundColor Red
        Write-Host ""
        Write-Host "    TROUBLESHOOTING:" -ForegroundColor Yellow
        Write-Host "      - UNC Path: Verify network share is accessible from this node" -ForegroundColor White
        Write-Host "      - Local Path: Verify disk is mounted and path exists" -ForegroundColor White
        Write-Host "      - Permissions: Current user must have Read access" -ForegroundColor White
        Write-Host "      - Network: Test with: Test-Path '$sqlMediaPath'" -ForegroundColor White
        Write-Host ""
    }
} else {
    $result.Warnings += "SQL Media Path not configured in config.ini"
    Write-Host "  [WARNING] SQL Media Path not configured" -ForegroundColor Yellow
    Write-Host "            Set [SQLInstallation].SQLMediaPath in config.ini" -ForegroundColor Yellow
}

Write-Host ""

# Check CU path if TargetCU is specified
if ($targetCU -and $targetCU -ne "None" -and $targetCU -ne "0") {
    Write-Host "  Checking Cumulative Update Path..." -ForegroundColor Cyan
    Write-Host "  Target CU: $targetCU" -ForegroundColor Gray

    if ($cuPath) {
        Write-Host "  Path: $cuPath" -ForegroundColor Gray
        Write-Host ""

        if (Test-Path $cuPath -ErrorAction SilentlyContinue) {
            Write-Host "    [OK] CU Path is accessible" -ForegroundColor Green

            # Check for CU files (typically .exe)
            $cuFiles = Get-ChildItem -Path $cuPath -Filter "*.exe" -ErrorAction SilentlyContinue

            if ($cuFiles) {
                Write-Host "    [OK] CU installation files found ($($cuFiles.Count) file(s))" -ForegroundColor Green
                $result.Info += "SQL CU media accessible: $cuPath"
            } else {
                $result.Warnings += "No .exe files found in CU Path: $cuPath"
                Write-Host "    [WARNING] No .exe files found in CU Path" -ForegroundColor Yellow
                Write-Host "              Verify CU installation package is present" -ForegroundColor Yellow
            }
        } else {
            $result.Errors += "CU Path not accessible: $cuPath"
            Write-Host "    [ERROR] CU Path NOT accessible!" -ForegroundColor Red
            Write-Host ""
            Write-Host "    Target CU specified ($targetCU) but path not accessible" -ForegroundColor Yellow
            Write-Host "    Either fix the path or set TargetCU=None to skip CU installation" -ForegroundColor Yellow
            Write-Host ""
        }
    } else {
        $result.Warnings += "TargetCU specified ($targetCU) but CUPath not configured"
        Write-Host "    [WARNING] CU Path not configured but TargetCU=$targetCU" -ForegroundColor Yellow
        Write-Host "              Set [SQLInstallation].CUPath in config.ini" -ForegroundColor Yellow
        Write-Host "              OR set TargetCU=None to skip CU installation" -ForegroundColor Yellow
    }

    Write-Host ""
} else {
    Write-Host "  [INFO] CU installation not configured (TargetCU=$targetCU)" -ForegroundColor Cyan
    $result.Info += "CU installation: Disabled"
    Write-Host ""
}

# ============================================================================
# FINALIZE RESULT
# ============================================================================
$result.HasErrors = $result.Errors.Count -gt 0
$result.HasWarnings = $result.Warnings.Count -gt 0

# Display errors
if ($result.HasErrors) {
    Write-Host "[ERRORS] Server configuration issues found:" -ForegroundColor Red
    Write-Host ""
    foreach ($err in $result.Errors) {
        Write-Host "  [X] $err" -ForegroundColor Red
    }
    Write-Host ""
}

# Display warnings
if ($result.HasWarnings) {
    Write-Host "[WARNINGS] Review recommended:" -ForegroundColor Yellow
    Write-Host ""
    foreach ($warn in $result.Warnings) {
        Write-Host "  [!] $warn" -ForegroundColor Yellow
    }
    Write-Host ""
}

# Display info messages
if ($result.Info.Count -gt 0) {
    Write-Host "[INFO]" -ForegroundColor Cyan
    Write-Host ""
    foreach ($info in $result.Info) {
        Write-Host "  [i] $info" -ForegroundColor Cyan
    }
    Write-Host ""
}

# Summary
Write-Host "==========================================" -ForegroundColor Cyan
if (-not $result.HasErrors -and -not $result.HasWarnings) {
    Write-Host "[OK] Server configuration is VALID!" -ForegroundColor Green
    Write-Host ""
    Write-Host "This node is ready for FCI deployment!" -ForegroundColor Green
}
else {
    $status = ""
    if ($result.HasErrors) { $status += "$($result.Errors.Count) error(s)" }
    if ($result.HasWarnings) {
        if ($status) { $status += ", " }
        $status += "$($result.Warnings.Count) warning(s)"
    }

    Write-Host "VALIDATION: $status found" -ForegroundColor $(if ($result.HasErrors) { "Red" } else { "Yellow" })
    Write-Host ""

    if ($result.HasErrors) {
        Write-Host "Fix errors before FCI deployment!" -ForegroundColor Red
        exit 1
    }
    else {
        Write-Host "Warnings should be reviewed, but deployment can proceed." -ForegroundColor Yellow
        exit 0
    }
}

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[IMPORTANT] Run this script on BOTH cluster nodes!" -ForegroundColor Yellow
Write-Host ""

exit 0
