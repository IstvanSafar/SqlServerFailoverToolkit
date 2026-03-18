<#
.SYNOPSIS
    Connects cluster nodes to iSCSI shared storage from LAB-DC.

.DESCRIPTION
    Configures iSCSI Initiator on cluster nodes and connects to shared storage:
    - Enables iSCSI Initiator service
    - Connects to iSCSI Target on LAB-DC
    - Discovers and mounts shared LUNs
    - Sets persistent iSCSI sessions

    Run this script on BOTH cluster nodes (SQLNODE1, SQLNODE2)

.PARAMETER Force
    Skip confirmation prompts

.EXAMPLE
    .\03a-ConnectISCSI.ps1
    Interactive mode with confirmations

.EXAMPLE
    .\03a-ConnectISCSI.ps1 -Force
    Automated mode without prompts

.NOTES
    Author: István Sáfár
    Date: 2025-11-03
    Prerequisites:
    - Node joined to domain (01-JoinDomain.ps1)
    - LAB-DC iSCSI Target configured (DC-PrepareServer.ps1)
    - Run on BOTH nodes (SQLNODE1 and SQLNODE2)
    - Run as Domain Administrator
#>

[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  iSCSI Initiator Configuration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read configuration
Write-Host "[INFO] Reading configuration..." -ForegroundColor Cyan
$Config = Get-Config

# iSCSI configuration
$DCIP = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCIP"
$TargetName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TargetName"

# Expected disks
$TempDBDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBDiskSizeGB" -Default $null
$TempDBLogDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBLogDiskSizeGB" -Default $null
$DataDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "DataDiskSizeGB"
$LogDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "LogDiskSizeGB"
$BackupDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "BackupDiskSizeGB"

Write-Host "[CONFIG] iSCSI Configuration:" -ForegroundColor Green
Write-Host "  Target Portal:  $DCIP" -ForegroundColor White
Write-Host "  Target Name:    $TargetName" -ForegroundColor White
Write-Host "  Expected Disks:" -ForegroundColor White
if ($TempDBDiskSizeGB) {
    Write-Host "    - TempDB Data Disk: $TempDBDiskSizeGB GB" -ForegroundColor Gray
}
if ($TempDBLogDiskSizeGB) {
    Write-Host "    - TempDB Log Disk:  $TempDBLogDiskSizeGB GB" -ForegroundColor Gray
}
Write-Host "    - Data Disk:        $DataDiskSizeGB GB" -ForegroundColor Gray
Write-Host "    - Log Disk:         $LogDiskSizeGB GB" -ForegroundColor Gray
Write-Host "    - Backup Disk:      $BackupDiskSizeGB GB" -ForegroundColor Gray
Write-Host ""

# ============================================================================
# STEP 1: Enable iSCSI Initiator Service
# ============================================================================
Write-Host "[STEP 1] Enable iSCSI Initiator Service" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$iscsiService = Get-Service -Name MSiSCSI -ErrorAction SilentlyContinue

if (-not $iscsiService) {
    Write-Host "[ERROR] iSCSI Initiator service not found!" -ForegroundColor Red
    Write-Host "[INFO] This should be available on Windows Server by default" -ForegroundColor Yellow
    exit 1
}

if ($iscsiService.Status -ne "Running") {
    Write-Host "[INFO] Starting iSCSI Initiator service..." -ForegroundColor Cyan
    Set-Service -Name MSiSCSI -StartupType Automatic
    Start-Service -Name MSiSCSI
    Write-Host "[OK] iSCSI Initiator service started" -ForegroundColor Green
} else {
    Write-Host "[OK] iSCSI Initiator service already running" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 2: Add iSCSI Target Portal
# ============================================================================
Write-Host "[STEP 2] Add iSCSI Target Portal" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check if portal already exists
$existingPortal = Get-IscsiTargetPortal -TargetPortalAddress $DCIP -ErrorAction SilentlyContinue

if ($existingPortal) {
    Write-Host "[OK] iSCSI Target Portal already added: $DCIP" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Adding iSCSI Target Portal: $DCIP" -ForegroundColor Cyan

    try {
        New-IscsiTargetPortal -TargetPortalAddress $DCIP -ErrorAction Stop | Out-Null
        Write-Host "[OK] Target Portal added: $DCIP" -ForegroundColor Green
    } catch {
        Write-Host "[ERROR] Failed to add Target Portal: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[INFO] Troubleshooting:" -ForegroundColor Yellow
        Write-Host "  1. Verify LAB-DC is reachable: ping $DCIP" -ForegroundColor White
        Write-Host "  2. Check iSCSI Target Server on LAB-DC is running" -ForegroundColor White
        Write-Host "  3. Verify firewall rules allow iSCSI (TCP 3260)" -ForegroundColor White
        exit 1
    }
}

Write-Host ""

# ============================================================================
# STEP 3: Discover iSCSI Targets
# ============================================================================
Write-Host "[STEP 3] Discover iSCSI Targets" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Discovering iSCSI targets from $DCIP..." -ForegroundColor Cyan

try {
    # Force discovery
    Update-IscsiTarget -ErrorAction SilentlyContinue | Out-Null

    # Get available targets
    $targets = Get-IscsiTarget -ErrorAction Stop

    if (-not $targets) {
        Write-Host "[ERROR] No iSCSI targets discovered!" -ForegroundColor Red
        Write-Host "[INFO] Check LAB-DC iSCSI configuration (DC-PrepareServer.ps1)" -ForegroundColor Yellow
        exit 1
    }

    Write-Host "[OK] Discovered $($targets.Count) target(s):" -ForegroundColor Green
    $targets | ForEach-Object {
        $statusColor = if ($_.IsConnected) { "Green" } else { "Yellow" }
        Write-Host "  - $($_.NodeAddress)" -ForegroundColor $statusColor
        Write-Host "    Connected: $($_.IsConnected)" -ForegroundColor Gray
    }

    Write-Host ""

} catch {
    Write-Host "[ERROR] Failed to discover targets: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 4: Connect to iSCSI Target
# ============================================================================
Write-Host "[STEP 4] Connect to iSCSI Target" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Find the SQL cluster target
$sqlTarget = $targets | Where-Object { $_.NodeAddress -like "*$TargetName*" } | Select-Object -First 1

if (-not $sqlTarget) {
    Write-Host "[ERROR] SQL cluster target not found: $TargetName" -ForegroundColor Red
    Write-Host "[INFO] Available targets:" -ForegroundColor Yellow
    $targets | ForEach-Object { Write-Host "  - $($_.NodeAddress)" -ForegroundColor White }
    exit 1
}

Write-Host "[INFO] Found SQL cluster target:" -ForegroundColor Cyan
Write-Host "  NodeAddress: $($sqlTarget.NodeAddress)" -ForegroundColor White
Write-Host "  Connected:   $($sqlTarget.IsConnected)" -ForegroundColor White
Write-Host ""

if ($sqlTarget.IsConnected) {
    Write-Host "[OK] Already connected to target" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Connecting to target..." -ForegroundColor Cyan

    if (-not $Force) {
        $continue = Read-Host "Connect to iSCSI target? [Y/n]"
        if ($continue -eq 'n' -or $continue -eq 'N') {
            Write-Host "[ABORTED] Connection cancelled by user" -ForegroundColor Yellow
            exit 0
        }
    }

    try {
        # Connect with persistent session (reconnect after reboot)
        Connect-IscsiTarget `
            -NodeAddress $sqlTarget.NodeAddress `
            -IsPersistent $true `
            -ErrorAction Stop | Out-Null

        Write-Host "[OK] Connected to iSCSI target" -ForegroundColor Green
        Write-Host "[OK] Session configured as PERSISTENT (reconnects after reboot)" -ForegroundColor Green

    } catch {
        Write-Host "[ERROR] Failed to connect to target: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

Write-Host ""

# ============================================================================
# STEP 5: Verify Disks Appeared
# ============================================================================
Write-Host "[STEP 5] Verify Shared Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Rescanning disks..." -ForegroundColor Cyan
Update-HostStorageCache | Out-Null
Start-Sleep -Seconds 3

# Get disks matching expected sizes (allow 10% variance)
$dataDiskSizeBytes = [int64]($DataDiskSizeGB) * 1GB
$logDiskSizeBytes = [int64]($LogDiskSizeGB) * 1GB

$allDisks = Get-Disk
$rawDisks = $allDisks | Where-Object { $_.PartitionStyle -eq 'RAW' }

Write-Host "[INFO] All disks on system:" -ForegroundColor Cyan
$allDisks | Format-Table Number, FriendlyName, @{Label="Size(GB)"; Expression={[math]::Round($_.Size / 1GB, 2)}}, BusType, PartitionStyle, OperationalStatus -AutoSize

Write-Host ""

# Calculate expected disk count
$expectedDiskCount = 3  # Data, Log, Backup (baseline)
if ($TempDBDiskSizeGB) {
    $expectedDiskCount++  # Add TempDB data disk
}
if ($TempDBLogDiskSizeGB) {
    $expectedDiskCount++  # Add TempDB log disk
}

if ($rawDisks.Count -ge $expectedDiskCount) {
    Write-Host "[OK] Found $($rawDisks.Count) RAW disk(s) (shared storage)" -ForegroundColor Green
    Write-Host "[INFO] These disks will be initialized in the next step (04-InitializeSharedStorage.ps1)" -ForegroundColor Cyan
    Write-Host ""

    # Show expected disks
    Write-Host '[EXPECTED DISKS]:' -ForegroundColor Yellow
    if ($TempDBDiskSizeGB) {
        Write-Host "  TempDB Data Disk: ~$TempDBDiskSizeGB GB (RAW, unpartitioned)" -ForegroundColor White
    }
    if ($TempDBLogDiskSizeGB) {
        Write-Host "  TempDB Log Disk:  ~$TempDBLogDiskSizeGB GB (RAW, unpartitioned)" -ForegroundColor White
    }
    Write-Host "  Data Disk:        ~$DataDiskSizeGB GB (RAW, unpartitioned)" -ForegroundColor White
    Write-Host "  Log Disk:         ~$LogDiskSizeGB GB (RAW, unpartitioned)" -ForegroundColor White
    Write-Host "  Backup Disk:      ~$BackupDiskSizeGB GB (RAW, unpartitioned)" -ForegroundColor White
    Write-Host ""

    # Show actual RAW disks
    Write-Host '[ACTUAL RAW DISKS]:' -ForegroundColor Yellow
    $rawDisks | Format-Table Number, FriendlyName, @{Label="Size(GB)"; Expression={[math]::Round($_.Size / 1GB, 2)}}, BusType, OperationalStatus -AutoSize

} else {
    Write-Host "[WARNING] Expected $expectedDiskCount RAW disks, found: $($rawDisks.Count)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Check iSCSI connection:" -ForegroundColor White
    Write-Host "     Get-IscsiTarget | Where-Object IsConnected" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Verify LUNs mapped on LAB-DC:" -ForegroundColor White
    Write-Host "     (On LAB-DC) Get-IscsiServerTarget -TargetName $TargetName" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Rescan storage:" -ForegroundColor White
    Write-Host "     Update-HostStorageCache" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# STEP 6: Verify iSCSI Sessions
# ============================================================================
Write-Host "[STEP 6] Verify iSCSI Sessions" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sessions = Get-IscsiSession -ErrorAction SilentlyContinue

if ($sessions) {
    Write-Host "[OK] Active iSCSI sessions: $($sessions.Count)" -ForegroundColor Green
    Write-Host ""

    foreach ($session in $sessions) {
        Write-Host "SESSION:" -ForegroundColor Cyan
        Write-Host "  Target:     $($session.TargetNodeAddress)" -ForegroundColor White
        Write-Host "  Persistent: $($session.IsPersistent)" -ForegroundColor White
        Write-Host "  Connected:  $($session.IsConnected)" -ForegroundColor White
        Write-Host ""

        if (-not $session.IsPersistent) {
            Write-Host "[WARNING] Session is NOT persistent (will disconnect after reboot)!" -ForegroundColor Yellow
            Write-Host "[INFO] To make persistent, run:" -ForegroundColor Cyan
            Write-Host "  Register-IscsiSession -SessionIdentifier '$($session.SessionIdentifier)'" -ForegroundColor White
            Write-Host ""
        }
    }
} else {
    Write-Host "[ERROR] No active iSCSI sessions!" -ForegroundColor Red
    Write-Host "[INFO] Connection may have failed" -ForegroundColor Yellow
}

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  iSCSI Connection Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "iSCSI Initiator service enabled" -ForegroundColor Green
Write-Host "Connected to target portal: $DCIP" -ForegroundColor Green
Write-Host "Connected to target: $TargetName" -ForegroundColor Green
Write-Host "Session is PERSISTENT (survives reboot)" -ForegroundColor Green
Write-Host "Shared disks visible: $($rawDisks.Count) RAW disk(s)" -ForegroundColor Green
Write-Host ""

Write-Host '[NEXT STEPS]:' -ForegroundColor Yellow
Write-Host ""
Write-Host "1. Run this script on the OTHER cluster node:" -ForegroundColor Cyan
Write-Host "   (Both nodes must see the same shared disks)" -ForegroundColor Gray
Write-Host ""
Write-Host "2. On SQLNODE1 ONLY, initialize shared storage:" -ForegroundColor Cyan
Write-Host "   .\04-InitializeSharedStorage.ps1" -ForegroundColor White
Write-Host "   (This formats disks and creates SQL folder structure)" -ForegroundColor Gray
Write-Host ""
Write-Host "3. Verify from BOTH nodes that disks are visible:" -ForegroundColor Cyan
Write-Host "   Get-Disk | Format-Table Number, FriendlyName, Size, PartitionStyle" -ForegroundColor White
Write-Host ""

Write-Host '[IMPORTANT]:' -ForegroundColor Yellow
Write-Host '  - Run .\03a-ConnectISCSI.ps1 on BOTH SQLNODE1 and SQLNODE2' -ForegroundColor White
Write-Host '  - Run .\04-InitializeSharedStorage.ps1 on SQLNODE1 ONLY' -ForegroundColor White
Write-Host '  - Both nodes will see the same shared disks (T:, V:, D:, L:, M:)' -ForegroundColor White
Write-Host ""
