$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

Write-Host "=== LOCAL DISK INITIALIZATION (FCI TempDB) ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Your infrastructure team should have already added the local VMDK disk for TempDB" -ForegroundColor Yellow
Write-Host "This script initializes T: drive for SQL TempDB (local, per-node, SSD recommended)" -ForegroundColor Yellow
Write-Host ""
Write-Host "FCI Storage Architecture:" -ForegroundColor Cyan
Write-Host "  [LOCAL DISKS - per-node, not shared]" -ForegroundColor Gray
Write-Host "    C: OS (SCSI 0:0)" -ForegroundColor Gray
Write-Host "    T: TempDB (SCSI 0:1) <- INITIALIZING THIS" -ForegroundColor Green
Write-Host ""
Write-Host "  [SHARED DISKS - cluster storage, initialized separately]" -ForegroundColor Gray
Write-Host "    D: SQL Data + Backup (shared)" -ForegroundColor Gray
Write-Host "    L: SQL Log (shared)" -ForegroundColor Gray
Write-Host ""
Write-Host "  NOTE: LAB uses iSCSI, PRODUCTION uses VMware shared VMDK (SCSI 1)" -ForegroundColor Yellow
Write-Host ""

$confirm = Read-Host "Continue with T: drive initialization? (Type 'YES' to confirm)"

if ($confirm -ne "YES") {
    Write-Host "Script cancelled. Exiting..." -ForegroundColor Yellow
    exit 0
}

Write-Host ""

# Get TempDB drive letter from config
$TempDBDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "LocalTempDBDrive" -Default "T"
$TempDBDriveLetter = $TempDBDrive.TrimEnd(':')

Write-Host "Initializing $TempDBDrive drive for TempDB..." -ForegroundColor Cyan
Write-Host ""

# Refresh disk cache (ensures Windows detects all disks properly)
Write-Host "[INFO] Refreshing disk cache..." -ForegroundColor Cyan
try {
    Update-HostStorageCache -ErrorAction SilentlyContinue
} catch {
    # Ignore errors on older Windows versions
}
Start-Sleep -Seconds 2

# ============================================================================
# INFORMATIONAL: Check SAN Policy (DO NOT MODIFY by default!)
# ============================================================================
# Windows Server 2008+ Default: OfflineShared
# - This is the CORRECT setting for SQL FCI with shared storage
# - Prevents data corruption when multiple nodes access shared disks
# - Cluster service coordinates disk online/offline states
#
# We DO NOT automatically change this setting!
# Only report current status and provide guidance if needed.
# ============================================================================
Write-Host "[INFO] Checking SAN Policy..." -ForegroundColor Cyan
Write-Host ""

$sanPolicyValue = $null

# Method 1: Try Get-StorageSetting (Windows Server 2012 R2+)
try {
    $sanPolicySetting = Get-StorageSetting -ErrorAction SilentlyContinue

    if ($sanPolicySetting -and $sanPolicySetting.NewDiskPolicy) {
        $sanPolicyValue = $sanPolicySetting.NewDiskPolicy
    }
} catch {
    # Silent fail, will try diskpart fallback
}

# Method 2: Fallback to diskpart (all Windows versions)
if (-not $sanPolicyValue) {
    try {
        $diskpartScript = @"
san
exit
"@
        $diskpartOutput = $diskpartScript | diskpart 2>&1

        # Parse diskpart output
        $sanLine = $diskpartOutput | Where-Object { $_ -match "SAN Policy\s*:\s*(\w+)" }

        if ($sanLine -match "SAN Policy\s*:\s*(\w+)") {
            $sanPolicyValue = $matches[1]
        }
    } catch {
        # Both methods failed
    }
}

# Report SAN Policy status
if ($sanPolicyValue) {
    Write-Host "[INFO] Current SAN Policy: $sanPolicyValue" -ForegroundColor Cyan
    Write-Host ""

    if ($sanPolicyValue -eq "OfflineShared") {
        Write-Host "[OK] SAN Policy is OfflineShared (Windows Server default - correct for SQL FCI)" -ForegroundColor Green
        Write-Host ""
        Write-Host "  What OfflineShared does:" -ForegroundColor Cyan
        Write-Host "    - LOCAL disks (C:, T:) → Automatically online after reboot" -ForegroundColor White
        Write-Host "    - SHARED disks (D:, L:, M:) → Remain offline until cluster service brings them online" -ForegroundColor White
        Write-Host "    - Prevents data corruption from simultaneous access by multiple nodes" -ForegroundColor White
        Write-Host ""
        Write-Host "  This is the CORRECT configuration for production SQL FCI. No action needed!" -ForegroundColor Green

    } elseif ($sanPolicyValue -eq "OnlineAll") {
        Write-Host "[WARNING] SAN Policy is OnlineAll" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  What OnlineAll does:" -ForegroundColor Cyan
        Write-Host "    - ALL disks (local + shared) → Automatically online after reboot" -ForegroundColor White
        Write-Host ""
        Write-Host "  [RISK FOR SQL FCI]:" -ForegroundColor Yellow
        Write-Host "    - If both nodes boot simultaneously, both will try to access shared disks" -ForegroundColor Yellow
        Write-Host "    - Can cause SCSI-3 Persistent Reservation conflicts" -ForegroundColor Yellow
        Write-Host "    - Microsoft warning: 'Can lead to data corruption if disks are shared'" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [RECOMMENDED ACTION]:" -ForegroundColor Yellow
        Write-Host "    Windows Server default is OfflineShared for a reason!" -ForegroundColor White
        Write-Host "    Consider changing back to OfflineShared:" -ForegroundColor White
        Write-Host ""
        Write-Host "      diskpart" -ForegroundColor Gray
        Write-Host "      DISKPART> san policy=OfflineShared" -ForegroundColor Gray
        Write-Host "      DISKPART> exit" -ForegroundColor Gray
        Write-Host ""
        Write-Host "    ** Test in LAB environment first if unsure! **" -ForegroundColor Yellow

    } else {
        Write-Host "[INFO] SAN Policy is $sanPolicyValue" -ForegroundColor Cyan
        Write-Host "      Uncommon setting for SQL FCI - verify this is intentional" -ForegroundColor Yellow
    }

} else {
    Write-Host "[WARNING] Cannot determine SAN Policy" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Manual check:" -ForegroundColor Cyan
    Write-Host "    diskpart" -ForegroundColor Gray
    Write-Host "    DISKPART> san" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  Expected (Windows Server default): SAN Policy : OfflineShared" -ForegroundColor Green
}

Write-Host ""

# Find RAW disks (added by infrastructure team but not yet initialized)
# CRITICAL: Filter out disks without Number (VMware detection bug)
$Disks = Get-Disk | Where-Object {
    $_.PartitionStyle -eq 'RAW' -and $_.Number -ne $null
}

if ($Disks.Count -eq 0) {
    Write-Host "[INFO] No RAW disks found - assuming infrastructure team already initialized them" -ForegroundColor Yellow
    Write-Host "[INFO] Checking if $TempDBDrive drive exists..." -ForegroundColor Yellow

    if (Test-Path "$TempDBDrive\") {
        Write-Host "[OK] $TempDBDrive drive already exists, skipping initialization" -ForegroundColor Green
        exit 0
    } else {
        Write-Error "$TempDBDrive drive not found and no RAW disks available!"
        exit 1
    }
}

Write-Host "[INFO] Found $($Disks.Count) RAW disk(s)" -ForegroundColor Cyan

# Show all RAW disks for debugging
Write-Host ""
Write-Host "RAW Disks detected:" -ForegroundColor Yellow
$Disks | ForEach-Object {
    Write-Host "  Disk $($_.Number): $([Math]::Round($_.Size/1GB, 1))GB - $($_.BusType) - $($_.FriendlyName)" -ForegroundColor Gray
}
Write-Host ""

# Initialize ONLY the TempDB drive
$TempDBSize = Get-ConfigValue -Config $Config -Section "Storage" -Key "LocalTempDBSize" -Default "50GB"
$DiskConfig = @(
    @{
        Letter = $TempDBDriveLetter
        Label = "SQL_TempDB"
        Size = $TempDBSize
    }
)

$AllocationUnitSize = Get-ConfigValue -Config $Config -Section "Storage" -Key "AllocationUnitSize" -Default "65536"

# Initialize ONLY the TempDB disk (LOCAL per-node)
# STRATEGY: Select smallest RAW disk (TempDB is typically 50GB, shared disks are larger)
# If multiple disks same size, prefer SCSI/SAS over iSCSI
$sortedDisks = @($Disks | Sort-Object Size, Number)

if ($sortedDisks.Count -eq 0) {
    Write-Error "Failed to sort RAW disks!"
    exit 1
}

$targetDisk = $sortedDisks[0]
$DiskCfg = $DiskConfig[0]  # TempDB drive

Write-Host "[INFO] Selected Disk $($targetDisk.Number) for TempDB" -ForegroundColor Cyan
Write-Host "  Size: $([Math]::Round($targetDisk.Size/1GB, 1))GB" -ForegroundColor Gray
Write-Host "  BusType: $($targetDisk.BusType)" -ForegroundColor Gray
Write-Host "  FriendlyName: $($targetDisk.FriendlyName)" -ForegroundColor Gray
Write-Host ""

Write-Host "Initializing Disk $($targetDisk.Number) as $($DiskCfg.Letter): ($($DiskCfg.Label))"
Write-Host "  Size: $($DiskCfg.Size)"
Write-Host "  Allocation Unit: $AllocationUnitSize bytes (64k)"
Write-Host ""

Initialize-Disk -Number $targetDisk.Number -PartitionStyle GPT

New-Partition -DiskNumber $targetDisk.Number -UseMaximumSize -DriveLetter $DiskCfg.Letter |
    Format-Volume -FileSystem NTFS -AllocationUnitSize $AllocationUnitSize -NewFileSystemLabel $DiskCfg.Label -Confirm:$false

Write-Host ""
Write-Host "[SUCCESS] $TempDBDrive drive (TempDB) initialized successfully!" -ForegroundColor Green
Write-Host ""

# ============================================================================
# Create TempDB directory and set permissions
# ============================================================================
Write-Host "[INFO] Creating TempDB directory structure..." -ForegroundColor Cyan

$TempDBPath = "${TempDBDrive}:\SQLTempDB"

try {
    # Create TempDB directory
    New-Item -Path $TempDBPath -ItemType Directory -Force | Out-Null
    Write-Host "[OK] Created: $TempDBPath" -ForegroundColor Green

    # Set permissions for SQL service account
    $DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"
    $AccountType = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "AccountType" -Default "Standard"

    if ($AccountType -eq "gMSA") {
        $gMSAName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSAName"
        $sqlSvcAccount = "$DomainNetBIOS\$gMSAName$"
    } else {
        $StandardAccountName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountName"
        $sqlSvcAccount = "$DomainNetBIOS\$StandardAccountName"
    }

    Write-Host "[INFO] Setting permissions for $sqlSvcAccount..." -ForegroundColor Cyan

    # Grant Full Control to SQL service account
    $acl = Get-Acl $TempDBPath
    $permission = $sqlSvcAccount, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow"
    $accessRule = New-Object System.Security.AccessControl.FileSystemAccessRule $permission
    $acl.SetAccessRule($accessRule)
    Set-Acl $TempDBPath $acl

    Write-Host "[OK] Permissions set for $sqlSvcAccount (Full Control)" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Failed to create TempDB directory or set permissions: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[INFO] You can create it manually later:" -ForegroundColor Yellow
    Write-Host "  New-Item -Path '$TempDBPath' -ItemType Directory -Force" -ForegroundColor White
    Write-Host "  icacls '$TempDBPath' /grant '${sqlSvcAccount}:(OI)(CI)F' /T" -ForegroundColor White
}
# ============================================================================
# Configure Power Plan (High Performance for SQL Server)
# ============================================================================
Write-Host ""
Write-Host "[INFO] Configuring Windows Power Plan..." -ForegroundColor Cyan

$PowerPlan = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "PowerPlan" -Default "High Performance"

try {
    # Get current power plan
    $CurrentPlan = powercfg /getactivescheme

    # Get High Performance plan GUID
    $HighPerfPlan = powercfg /list | Select-String "High performance" | Select-String -Pattern "\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"

    if ($HighPerfPlan) {
        $PlanGUID = $HighPerfPlan.Matches.Value
        powercfg /setactive $PlanGUID
        Write-Host "[OK] Power Plan set to: High Performance" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] High Performance plan not found, keeping current plan" -ForegroundColor Yellow
    }
} catch {
    Write-Host "[WARNING] Failed to set power plan: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ============================================================================
# Configure Pagefile
# ============================================================================
# CRITICAL: DO NOT modify pagefile settings via script!
#
# ISSUE FOUND IN LAB (2025-12-20):
# - Script set pagefile to 0 (disabled)
# - SQL Server startup failed with "Failed to commit page exclusion bitmap" errors
# - SQL entered restart loop, could not come online
# - Took 2 hours to diagnose!
#
# ROOT CAUSE:
# - SQL Server requires pagefile for memory management
# - Without pagefile, Windows cannot commit virtual memory
# - SQL startup fails during TempDB initialization
#
# SOLUTION:
# - Leave Windows default pagefile settings (System-managed or automatic)
# - Let your infrastructure team configure pagefile if needed
# - NEVER disable pagefile on SQL Server nodes!
#
# This entire section is COMMENTED OUT to preserve Windows defaults.
# ============================================================================
Write-Host ""
Write-Host "[INFO] Pagefile configuration SKIPPED (using Windows defaults)" -ForegroundColor Cyan
Write-Host "       IMPORTANT: Pagefile must remain enabled for SQL Server!" -ForegroundColor Yellow
Write-Host "       If you need to adjust pagefile, do it MANUALLY in System Properties." -ForegroundColor Yellow

<# COMMENTED OUT - DO NOT MODIFY PAGEFILE VIA SCRIPT!

$PageFileDrive = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "PageFileDrive" -Default "C"
$PageFileType = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "PageFileType" -Default "Custom"
$PageFileInitialSizeMB = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "PageFileInitialSizeMB" -Default "16384"
$PageFileMaximumSizeMB = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "PageFileMaximumSizeMB" -Default "32768"

try {
    # Disable automatic managed pagefile
    $ComputerSystem = Get-WmiObject Win32_ComputerSystem -EnableAllPrivileges
    if ($ComputerSystem.AutomaticManagedPagefile) {
        $ComputerSystem.AutomaticManagedPagefile = $False
        $ComputerSystem.Put() | Out-Null
        Write-Host "[INFO] Disabled automatic managed pagefile" -ForegroundColor Cyan
    }

    # Remove ALL existing pagefiles (C:, T:, or any other drive)
    $ExistingPageFiles = Get-WmiObject -Query "SELECT * FROM Win32_PageFileSetting"
    if ($ExistingPageFiles) {
        foreach ($PageFile in $ExistingPageFiles) {
            $PageFile.Delete() | Out-Null
            Write-Host "[INFO] Removed existing pagefile: $($PageFile.Name)" -ForegroundColor Cyan
        }
    }

    # Create pagefile on specified drive
    $PageFileSettingClass = Get-WmiObject -Class Win32_PageFileSetting -List

    if ($PageFileType -eq "SystemManaged") {
        # System-managed: InitialSize=0, MaximumSize=0
        $PageFileSettingClass.Create("${PageFileDrive}:\pagefile.sys", 0, 0) | Out-Null
        Write-Host "[OK] Pagefile created on ${PageFileDrive}: (System-managed)" -ForegroundColor Green
        Write-Host "     Windows will automatically size pagefile based on system needs (typically 1.5x RAM)" -ForegroundColor Gray
    } elseif ($PageFileType -eq "Custom") {
        # Custom size with Initial and Maximum
        $InitialSizeMB = [int]$PageFileInitialSizeMB
        $MaximumSizeMB = [int]$PageFileMaximumSizeMB
        $PageFileSettingClass.Create("${PageFileDrive}:\pagefile.sys", $InitialSizeMB, $MaximumSizeMB) | Out-Null
        $InitialSizeGB = [Math]::Round($InitialSizeMB / 1024, 1)
        $MaximumSizeGB = [Math]::Round($MaximumSizeMB / 1024, 1)
        Write-Host "[OK] Pagefile created on ${PageFileDrive}: (Custom size)" -ForegroundColor Green
        Write-Host "     Initial: $InitialSizeGB GB ($InitialSizeMB MB)" -ForegroundColor Gray
        Write-Host "     Maximum: $MaximumSizeGB GB ($MaximumSizeMB MB)" -ForegroundColor Gray
        Write-Host "     Benefits: Fixed base for crash dumps + growth capability if needed" -ForegroundColor Gray
    } elseif ($PageFileType -eq "None") {
        # No pagefile (not recommended!)
        Write-Host "[WARNING] Pagefile disabled (Type=None)" -ForegroundColor Yellow
        Write-Host "[WARNING] Crash dumps will NOT work without a pagefile!" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "[INFO] Pagefile configuration summary:" -ForegroundColor Cyan
    Write-Host "  Location: ${PageFileDrive}:\pagefile.sys" -ForegroundColor White
    Write-Host "  Type: $PageFileType" -ForegroundColor White

    if ($PageFileType -eq "Custom") {
        Write-Host "  Initial Size: $([Math]::Round($PageFileInitialSizeMB / 1024, 1)) GB" -ForegroundColor White
        Write-Host "  Maximum Size: $([Math]::Round($PageFileMaximumSizeMB / 1024, 1)) GB" -ForegroundColor White
    }

    if ($PageFileDrive -eq "C") {
        Write-Host ""
        Write-Host "[INFO] Pagefile on C: drive - avoids I/O contention with TempDB on T:" -ForegroundColor Green
    } elseif ($PageFileDrive -eq "T") {
        Write-Host ""
        Write-Host "[WARNING] Pagefile on T: drive may cause I/O contention with TempDB!" -ForegroundColor Yellow
        Write-Host "[INFO] Consider using C: drive instead (recommended for production)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "[IMPORTANT] Reboot required for pagefile changes to take effect!" -ForegroundColor Yellow

} catch {
    Write-Host "[WARNING] Failed to configure pagefile: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "[INFO] You can configure manually after reboot:" -ForegroundColor Yellow
    Write-Host "  1. System Properties → Advanced → Performance Settings → Advanced → Virtual Memory" -ForegroundColor White
    Write-Host "  2. Uncheck 'Automatically manage paging file size'" -ForegroundColor White
    Write-Host "  3. Remove pagefile from all drives" -ForegroundColor White
    Write-Host "  4. ${PageFileDrive}: drive → Custom size:" -ForegroundColor White
    Write-Host "     - Initial size (MB): $PageFileInitialSizeMB" -ForegroundColor White
    Write-Host "     - Maximum size (MB): $PageFileMaximumSizeMB" -ForegroundColor White
    Write-Host "  5. Set → OK → Reboot" -ForegroundColor White
}

#>

Write-Host ""
Write-Host "[INFO] Storage layout:" -ForegroundColor Cyan
Write-Host "  C: - Operating System + Pagefile (${PageFileDrive}:\pagefile.sys)" -ForegroundColor Gray
Write-Host "  $TempDBDrive - TempDB (LOCAL per-node, SQL will use this)" -ForegroundColor Green
Write-Host ""
Write-Host "  D: - SQL Data (SHARED, initialized later by 04-InitializeSharedStorage.ps1)" -ForegroundColor Yellow
Write-Host "  L: - SQL Log (SHARED, initialized later by 04-InitializeSharedStorage.ps1)" -ForegroundColor Yellow
Write-Host "  M: - SQL Backup (SHARED, initialized later by 04-InitializeSharedStorage.ps1)" -ForegroundColor Yellow
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Run on BOTH nodes: 03-InstallFailoverClustering.ps1" -ForegroundColor White
Write-Host "  2. Run on BOTH nodes: 03a-ConnectISCSI.ps1 (LAB) or add shared VMDK (PRODUCTION)" -ForegroundColor White
Write-Host "  3. Run on Node1 ONLY: 04-InitializeSharedStorage.ps1" -ForegroundColor White
Write-Host "  4. Continue with 05-CreateCluster.ps1..." -ForegroundColor White
Write-Host ""
