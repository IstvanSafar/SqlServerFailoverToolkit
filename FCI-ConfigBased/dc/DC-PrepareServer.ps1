<#
.SYNOPSIS
    Prepares LAB-DC server with AD DS, DNS, and iSCSI Target Server.

.DESCRIPTION
    This script configures the LAB-DC server with all necessary roles and services:
    - Active Directory Domain Services (AD DS)
    - DNS Server
    - Domain creation (lab.local)
    - iSCSI Target Server
    - iSCSI Virtual Disks (TempDB.vhdx, TempDBLog.vhdx, Data.vhdx, Log.vhdx, Backup.vhdx)
    - iSCSI Target configuration for SQL cluster nodes

    This script is IDEMPOTENT - can be run multiple times safely.
    It checks what is already configured and only performs missing steps.

.PARAMETER SkipReboot
    Skip automatic reboot after domain promotion (useful for testing)

.EXAMPLE
    .\DC-PrepareServer.ps1
    Full setup with automatic reboot after domain promotion

.EXAMPLE
    .\DC-PrepareServer.ps1 -SkipReboot
    Setup without automatic reboot (manual reboot required)

.NOTES
    Author: István Sáfár
    Date: 2025-11-02
    Prerequisites:
    - Run on LAB-DC server
    - Administrator privileges
    - Network configured (static IP)
    - config.ini must be configured
#>

[CmdletBinding()]
param(
    [switch]$SkipReboot
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  LAB-DC Server Preparation" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "This script will configure:" -ForegroundColor Yellow
Write-Host "  1. Active Directory Domain Services (AD DS)" -ForegroundColor White
Write-Host "  2. DNS Server" -ForegroundColor White
Write-Host "  3. Domain creation (lab.local)" -ForegroundColor White
Write-Host "  4. iSCSI Target Server" -ForegroundColor White
Write-Host "  5. iSCSI Virtual Disks for SQL cluster" -ForegroundColor White
Write-Host ""

# Read configuration
Write-Host "[INFO] Reading configuration..." -ForegroundColor Cyan
$Config = Get-Config

# Extract values from config
$DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"
$DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"
$DCIP = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCIP"
$DSRMPassword = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DSRMPassword"

# iSCSI configuration
$iSCSIPath = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "VirtualDiskPath"
$TempDBDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBDiskName"
$TempDBDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBDiskSizeGB"
$TempDBLogDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBLogDiskName"
$TempDBLogDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TempDBLogDiskSizeGB"
$DataDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "DataDiskName"
$DataDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "DataDiskSizeGB"
$LogDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "LogDiskName"
$LogDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "LogDiskSizeGB"
$BackupDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "BackupDiskName"
$BackupDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "BackupDiskSizeGB"
$TargetName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "TargetName"

# Node IPs (initiators)
$Node1IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1IP"
$Node2IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2IP"

# Quorum configuration (determines if witness disk is needed)
$QuorumType = Get-ConfigValue -Config $Config -Section "Quorum" -Key "QuorumType"

# OPTIONAL: Witness Disk (only if QuorumType=NodeAndDiskMajority)
$WitnessDiskName = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "WitnessDiskName" -Default "Witness.vhdx"
$WitnessDiskSizeGB = Get-ConfigValue -Config $Config -Section "iSCSI" -Key "WitnessDiskSizeGB" -Default 1

Write-Host "[CONFIG] Domain: $DomainName (NetBIOS: $DomainNetBIOS)" -ForegroundColor Green
Write-Host "[CONFIG] DC Name: $DCName (IP: $DCIP)" -ForegroundColor Green
Write-Host "[CONFIG] iSCSI Path: $iSCSIPath" -ForegroundColor Green
Write-Host "[CONFIG] iSCSI Target: $TargetName" -ForegroundColor Green
Write-Host "[CONFIG] TempDB Data Disk: $TempDBDiskName ($TempDBDiskSizeGB GB)" -ForegroundColor Green
Write-Host "[CONFIG] TempDB Log Disk: $TempDBLogDiskName ($TempDBLogDiskSizeGB GB)" -ForegroundColor Green
Write-Host "[CONFIG] Data Disk: $DataDiskName ($DataDiskSizeGB GB)" -ForegroundColor Green
Write-Host "[CONFIG] Log Disk: $LogDiskName ($LogDiskSizeGB GB)" -ForegroundColor Green
Write-Host "[CONFIG] Backup Disk: $BackupDiskName ($BackupDiskSizeGB GB)" -ForegroundColor Green

# Show witness disk info only if disk witness is configured
if ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "[CONFIG] Witness Disk: $WitnessDiskName ($WitnessDiskSizeGB GB) - ENABLED" -ForegroundColor Green
} else {
    Write-Host "[CONFIG] Witness Disk: NOT CONFIGURED (QuorumType=$QuorumType)" -ForegroundColor Yellow
}

Write-Host "[CONFIG] Initiators: $Node1IP, $Node2IP" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 0: Check and rename computer (if needed)
# ============================================================================
Write-Host "`n[STEP 0] Checking computer name..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$CurrentComputerName = $env:COMPUTERNAME

if ($CurrentComputerName -ne $DCName) {
    Write-Host "[INFO] Current computer name: $CurrentComputerName" -ForegroundColor Cyan
    Write-Host "[INFO] Target computer name: $DCName" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[WARNING] Computer name needs to be changed!" -ForegroundColor Yellow
    Write-Host "[WARNING] This will require a reboot!" -ForegroundColor Yellow
    Write-Host ""

    if (-not $SkipReboot) {
        $continue = Read-Host "Rename computer to $DCName? [Y/n]"
        if ($continue -eq 'n' -or $continue -eq 'N') {
            Write-Host "[ERROR] Computer must be renamed to $DCName before continuing" -ForegroundColor Red
            exit 1
        }
    }

    Write-Host "[INFO] Renaming computer to: $DCName" -ForegroundColor Cyan
    Rename-Computer -NewName $DCName -Force

    Write-Host "[OK] Computer renamed to: $DCName" -ForegroundColor Green
    Write-Host ""

    if (-not $SkipReboot) {
        Write-Host "[INFO] Reboot required! Rebooting in 10 seconds..." -ForegroundColor Yellow
        Write-Host "[INFO] After reboot, run this script again to continue setup" -ForegroundColor Cyan
        Write-Host ""
        Start-Sleep -Seconds 10
        Restart-Computer -Force
        exit 0
    } else {
        Write-Host "[WARNING] Reboot required! Reboot manually and re-run this script." -ForegroundColor Yellow
        Write-Host ""
        exit 0
    }
} else {
    Write-Host "[OK] Computer name is correct: $CurrentComputerName" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 0a: Check and configure static IP (if needed)
# ============================================================================
Write-Host "[STEP 0a] Checking network configuration..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Get network configuration from config.ini
$Gateway = Get-ConfigValue -Config $Config -Section "Network" -Key "Gateway"
$SubnetMask = Get-ConfigValue -Config $Config -Section "Network" -Key "SubnetMask"

# Convert subnet mask to prefix length
$PrefixLength = switch ($SubnetMask) {
    "255.255.240.0" { 20 }
    "255.255.255.0" { 24 }
    "255.255.0.0" { 16 }
    "255.0.0.0" { 8 }
    default { 24 }
}

# Get active network adapter
$Adapter = Get-NetAdapter | Where-Object Status -eq "Up" | Select-Object -First 1

if (-not $Adapter) {
    Write-Host "[ERROR] No active network adapter found!" -ForegroundColor Red
    exit 1
}

Write-Host "[INFO] Network Adapter: $($Adapter.Name)" -ForegroundColor Cyan

# Get current IP configuration
$CurrentIP = (Get-NetIPAddress -InterfaceAlias $Adapter.Name -AddressFamily IPv4 |
    Where-Object {$_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*"}).IPAddress

$CurrentGateway = (Get-NetIPConfiguration -InterfaceAlias $Adapter.Name).IPv4DefaultGateway.NextHop

Write-Host "[INFO] Current IP: $CurrentIP" -ForegroundColor Cyan
Write-Host "[INFO] Current Gateway: $CurrentGateway" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Target IP: $DCIP" -ForegroundColor Yellow
Write-Host "[INFO] Target Gateway: $Gateway" -ForegroundColor Yellow
Write-Host ""

# Check if IP needs to be reconfigured
if ($CurrentIP -ne $DCIP -or $CurrentGateway -ne $Gateway) {
    Write-Host "[WARNING] Network configuration needs to be updated!" -ForegroundColor Yellow
    Write-Host ""

    $continue = Read-Host "Configure static IP ($DCIP)? [Y/n]"
    if ($continue -eq 'n' -or $continue -eq 'N') {
        Write-Host "[ERROR] Static IP must be configured before continuing" -ForegroundColor Red
        exit 1
    }

    Write-Host "[INFO] Configuring static IP..." -ForegroundColor Cyan

    # Remove old IP configuration
    Remove-NetIPAddress -InterfaceAlias $Adapter.Name -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetRoute -InterfaceAlias $Adapter.Name -Confirm:$false -ErrorAction SilentlyContinue

    # Set static IP
    New-NetIPAddress -InterfaceAlias $Adapter.Name -IPAddress $DCIP -PrefixLength $PrefixLength -DefaultGateway $Gateway | Out-Null

    # Set DNS (use external DNS before domain promotion)
    Set-DnsClientServerAddress -InterfaceAlias $Adapter.Name -ServerAddresses "1.1.1.1","8.8.8.8"

    Write-Host "[OK] Static IP configured: $DCIP" -ForegroundColor Green
    Write-Host "[OK] Gateway configured: $Gateway" -ForegroundColor Green
    Write-Host "[OK] DNS configured: 1.1.1.1, 8.8.8.8 (external)" -ForegroundColor Green
    Write-Host ""

    # Verify connectivity
    Write-Host "[INFO] Testing network connectivity..." -ForegroundColor Cyan
    #$pingTest = Test-Connection -ComputerName $Gateway -Count 2 -Quiet

    #if ($pingTest) {
    #    Write-Host "[OK] Gateway is reachable" -ForegroundColor Green
    #} else {
    #    Write-Host "[WARNING] Gateway not reachable (may be normal in some networks)" -ForegroundColor Yellow
    #}

} else {
    Write-Host "[OK] Network configuration is correct" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 1: Install AD DS and DNS Server roles
# ============================================================================
Write-Host "[STEP 1] Installing AD DS and DNS Server roles..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$ADFeature = Get-WindowsFeature -Name AD-Domain-Services
$DNSFeature = Get-WindowsFeature -Name DNS

if ($ADFeature.Installed) {
    Write-Host "[OK] AD DS role already installed" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Installing AD DS role..." -ForegroundColor Cyan
    Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools | Out-Null
    Write-Host "[OK] AD DS role installed" -ForegroundColor Green
}

if ($DNSFeature.Installed) {
    Write-Host "[OK] DNS Server role already installed" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Installing DNS Server role..." -ForegroundColor Cyan
    Install-WindowsFeature -Name DNS -IncludeManagementTools | Out-Null
    Write-Host "[OK] DNS Server role installed" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 2: Promote to Domain Controller (if not already)
# ============================================================================
Write-Host "[STEP 2] Checking Domain Controller status..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $domain = Get-ADDomain -ErrorAction Stop
    Write-Host "[OK] Domain Controller already configured" -ForegroundColor Yellow
    Write-Host "[INFO] Domain: $($domain.Name)" -ForegroundColor Cyan
    Write-Host "[INFO] NetBIOS: $($domain.NetBIOSName)" -ForegroundColor Cyan
    Write-Host "[INFO] Forest: $($domain.Forest)" -ForegroundColor Cyan
    Write-Host ""

    # Check and update DNS to point to self (127.0.0.1) after domain promotion
    $Adapter = Get-NetAdapter | Where-Object Status -eq "Up" | Select-Object -First 1
    $CurrentDNS = (Get-DnsClientServerAddress -InterfaceAlias $Adapter.Name -AddressFamily IPv4).ServerAddresses

    if ($CurrentDNS -notcontains "127.0.0.1") {
        Write-Host "[INFO] Updating DNS to point to self (127.0.0.1)..." -ForegroundColor Cyan
        Set-DnsClientServerAddress -InterfaceAlias $Adapter.Name -ServerAddresses "127.0.0.1"
        Write-Host "[OK] DNS configured: 127.0.0.1 (self)" -ForegroundColor Green
        Write-Host ""
    }

} catch {
    Write-Host "[INFO] Domain not configured yet, promoting to Domain Controller..." -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[WARNING] This will take 5-10 minutes and require a reboot!" -ForegroundColor Yellow
    Write-Host ""

    if (-not $SkipReboot) {
        $continue = Read-Host "Continue with domain promotion? [Y/n]"
        if ($continue -eq 'n' -or $continue -eq 'N') {
            Write-Host "[ABORTED] Domain promotion cancelled by user" -ForegroundColor Yellow
            exit 0
        }
    }

    Write-Host "[INFO] Creating new forest: $DomainName" -ForegroundColor Cyan
    Write-Host "[INFO] NetBIOS name: $DomainNetBIOS" -ForegroundColor Cyan
    Write-Host ""

    # Convert DSRM password to SecureString
    $SecureDSRMPassword = ConvertTo-SecureString $DSRMPassword -AsPlainText -Force

    # Promote to Domain Controller
    try {
        Install-ADDSForest `
            -DomainName $DomainName `
            -DomainNetbiosName $DomainNetBIOS `
            -SafeModeAdministratorPassword $SecureDSRMPassword `
            -InstallDns `
            -Force `
            -NoRebootOnCompletion:$SkipReboot `
            -WarningAction SilentlyContinue

        Write-Host ""
        Write-Host "[OK] Domain Controller promotion completed!" -ForegroundColor Green
        Write-Host ""

        if (-not $SkipReboot) {
            Write-Host "[INFO] Server will reboot in 10 seconds..." -ForegroundColor Yellow
            Write-Host "[INFO] After reboot, run this script again to configure iSCSI" -ForegroundColor Cyan
            Write-Host ""
            Start-Sleep -Seconds 10
            Restart-Computer -Force
            exit 0
        } else {
            Write-Host "[WARNING] Reboot required! Reboot manually and re-run this script." -ForegroundColor Yellow
            Write-Host ""
            exit 0
        }
    } catch {
        Write-Host "[ERROR] Domain Controller promotion failed!" -ForegroundColor Red
        Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# ============================================================================
# STEP 3: Install iSCSI Target Server role
# ============================================================================
Write-Host "[STEP 3] Installing iSCSI Target Server role..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$iSCSIFeature = Get-WindowsFeature -Name FS-iSCSITarget-Server

if ($iSCSIFeature.Installed) {
    Write-Host "[OK] iSCSI Target Server role already installed" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Installing iSCSI Target Server role..." -ForegroundColor Cyan
    Install-WindowsFeature -Name FS-iSCSITarget-Server -IncludeManagementTools | Out-Null
    Write-Host "[OK] iSCSI Target Server role installed" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 4: Create iSCSI Virtual Disk directory
# ============================================================================
Write-Host "[STEP 4] Creating iSCSI Virtual Disk directory..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (Test-Path $iSCSIPath) {
    Write-Host "[OK] Directory already exists: $iSCSIPath" -ForegroundColor Yellow
} else {
    Write-Host "[INFO] Creating directory: $iSCSIPath" -ForegroundColor Cyan
    New-Item -Path $iSCSIPath -ItemType Directory -Force | Out-Null
    Write-Host "[OK] Directory created: $iSCSIPath" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 5: Create iSCSI Virtual Disks
# ============================================================================
Write-Host "[STEP 5] Creating iSCSI Virtual Disks..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$TempDBDiskPath = Join-Path $iSCSIPath $TempDBDiskName
$TempDBLogDiskPath = Join-Path $iSCSIPath $TempDBLogDiskName
$DataDiskPath = Join-Path $iSCSIPath $DataDiskName
$LogDiskPath = Join-Path $iSCSIPath $LogDiskName
$BackupDiskPath = Join-Path $iSCSIPath $BackupDiskName

# TempDB Data Disk
try {
    $existingTempDBDisk = Get-IscsiVirtualDisk -Path $TempDBDiskPath -ErrorAction Stop
    Write-Host "[OK] TempDB data disk already exists: $TempDBDiskPath" -ForegroundColor Yellow
    Write-Host "     Size: $([math]::Round($existingTempDBDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating TempDB data disk: $TempDBDiskPath ($TempDBDiskSizeGB GB)" -ForegroundColor Cyan
    New-IscsiVirtualDisk -Path $TempDBDiskPath -Size ([Int64]$TempDBDiskSizeGB * 1GB) | Out-Null
    Write-Host "[OK] TempDB data disk created: $TempDBDiskPath" -ForegroundColor Green
}

# TempDB Log Disk
try {
    $existingTempDBLogDisk = Get-IscsiVirtualDisk -Path $TempDBLogDiskPath -ErrorAction Stop
    Write-Host "[OK] TempDB log disk already exists: $TempDBLogDiskPath" -ForegroundColor Yellow
    Write-Host "     Size: $([math]::Round($existingTempDBLogDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating TempDB log disk: $TempDBLogDiskPath ($TempDBLogDiskSizeGB GB)" -ForegroundColor Cyan
    New-IscsiVirtualDisk -Path $TempDBLogDiskPath -Size ([Int64]$TempDBLogDiskSizeGB * 1GB) | Out-Null
    Write-Host "[OK] TempDB log disk created: $TempDBLogDiskPath" -ForegroundColor Green
}

# Data Disk
try {
    $existingDataDisk = Get-IscsiVirtualDisk -Path $DataDiskPath -ErrorAction Stop
    Write-Host "[OK] Data disk already exists: $DataDiskPath" -ForegroundColor Yellow
    Write-Host "     Size: $([math]::Round($existingDataDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating Data disk: $DataDiskPath ($DataDiskSizeGB GB)" -ForegroundColor Cyan
    New-IscsiVirtualDisk -Path $DataDiskPath -Size ([Int64]$DataDiskSizeGB * 1GB) | Out-Null
    Write-Host "[OK] Data disk created: $DataDiskPath" -ForegroundColor Green
}

# Log Disk
try {
    $existingLogDisk = Get-IscsiVirtualDisk -Path $LogDiskPath -ErrorAction Stop
    Write-Host "[OK] Log disk already exists: $LogDiskPath" -ForegroundColor Yellow
    Write-Host "     Size: $([math]::Round($existingLogDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating Log disk: $LogDiskPath ($LogDiskSizeGB GB)" -ForegroundColor Cyan
    New-IscsiVirtualDisk -Path $LogDiskPath -Size ([Int64]$LogDiskSizeGB * 1GB) | Out-Null
    Write-Host "[OK] Log disk created: $LogDiskPath" -ForegroundColor Green
}

# Backup Disk
try {
    $existingBackupDisk = Get-IscsiVirtualDisk -Path $BackupDiskPath -ErrorAction Stop
    Write-Host "[OK] Backup disk already exists: $BackupDiskPath" -ForegroundColor Yellow
    Write-Host "     Size: $([math]::Round($existingBackupDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating Backup disk: $BackupDiskPath ($BackupDiskSizeGB GB)" -ForegroundColor Cyan
    New-IscsiVirtualDisk -Path $BackupDiskPath -Size ([Int64]$BackupDiskSizeGB * 1GB) | Out-Null
    Write-Host "[OK] Backup disk created: $BackupDiskPath" -ForegroundColor Green
}

# Witness Disk (OPTIONAL - only if QuorumType=NodeAndDiskMajority)
if ($QuorumType -eq "NodeAndDiskMajority") {
    $WitnessDiskPath = Join-Path $iSCSIPath $WitnessDiskName

    try {
        $existingWitnessDisk = Get-IscsiVirtualDisk -Path $WitnessDiskPath -ErrorAction Stop
        Write-Host "[OK] Witness disk already exists: $WitnessDiskPath" -ForegroundColor Yellow
        Write-Host "     Size: $([math]::Round($existingWitnessDisk.Size/1GB, 1)) GB" -ForegroundColor Cyan
    } catch {
        Write-Host "[INFO] Creating Witness disk: $WitnessDiskPath ($WitnessDiskSizeGB GB)" -ForegroundColor Cyan
        Write-Host "       (Quorum witness for cluster)" -ForegroundColor Cyan
        New-IscsiVirtualDisk -Path $WitnessDiskPath -Size ([Int64]$WitnessDiskSizeGB * 1GB) | Out-Null
        Write-Host "[OK] Witness disk created: $WitnessDiskPath" -ForegroundColor Green
    }
} else {
    Write-Host "[INFO] Witness disk creation SKIPPED (QuorumType=$QuorumType)" -ForegroundColor Yellow
    Write-Host "       To enable: Set QuorumType=NodeAndDiskMajority in config.ini" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# STEP 6: Create iSCSI Server Target
# ============================================================================
Write-Host "[STEP 6] Creating iSCSI Server Target..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    Write-Host "[OK] iSCSI Target already exists: $TargetName" -ForegroundColor Yellow
    Write-Host "     Initiators: $($existingTarget.InitiatorIds -join ', ')" -ForegroundColor Cyan
} catch {
    Write-Host "[INFO] Creating iSCSI Target: $TargetName" -ForegroundColor Cyan
    Write-Host "[INFO] Allowed initiators: $Node1IP, $Node2IP" -ForegroundColor Cyan

    $InitiatorIds = @(
        "IPAddress:$Node1IP",
        "IPAddress:$Node2IP"
    )

    New-IscsiServerTarget -TargetName $TargetName -InitiatorIds $InitiatorIds | Out-Null
    Write-Host "[OK] iSCSI Target created: $TargetName" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 7: Add Virtual Disks to Target (LUN Mapping)
# ============================================================================
# LUN Order (alphabetical by drive letter: D, L, M, T):
#   LUN 0: Data.vhdx    (D:)
#   LUN 1: Log.vhdx     (L:)
#   LUN 2: Backup.vhdx  (M:)
#   LUN 3: TempDB.vhdx  (T:)
#   LUN 4: Witness.vhdx (no drive letter)
# ============================================================================
Write-Host "[STEP 7] Mapping Virtual Disks to Target (LUN mapping)..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check if Data disk is already mapped
$dataMapped = $false
try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $DataDiskPath }) {
        $dataMapped = $true
        Write-Host "[OK] Data disk already mapped to target" -ForegroundColor Yellow
    }
} catch {
    # Target doesn't exist, will be created
}

if (-not $dataMapped) {
    Write-Host "[INFO] Mapping Data disk to target (LUN 0)..." -ForegroundColor Cyan
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $DataDiskPath | Out-Null
    Write-Host "[OK] Data disk mapped to LUN 0 (D: drive)" -ForegroundColor Green
}

# Check if Log disk is already mapped
$logMapped = $false
try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $LogDiskPath }) {
        $logMapped = $true
        Write-Host "[OK] Log disk already mapped to target" -ForegroundColor Yellow
    }
} catch {
    # Target doesn't exist, will be created
}

if (-not $logMapped) {
    Write-Host "[INFO] Mapping Log disk to target (LUN 1)..." -ForegroundColor Cyan
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $LogDiskPath | Out-Null
    Write-Host "[OK] Log disk mapped to LUN 1 (L: drive)" -ForegroundColor Green
}

# Check if Backup disk is already mapped
$backupMapped = $false
try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $BackupDiskPath }) {
        $backupMapped = $true
        Write-Host "[OK] Backup disk already mapped to target" -ForegroundColor Yellow
    }
} catch {
    # Target doesn't exist, will be created
}

if (-not $backupMapped) {
    Write-Host "[INFO] Mapping Backup disk to target (LUN 2)..." -ForegroundColor Cyan
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $BackupDiskPath | Out-Null
    Write-Host "[OK] Backup disk mapped to LUN 2 (M: drive)" -ForegroundColor Green
}

# Check if TempDB disk is already mapped
$tempDBMapped = $false
try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $TempDBDiskPath }) {
        $tempDBMapped = $true
        Write-Host "[OK] TempDB disk already mapped to target" -ForegroundColor Yellow
    }
} catch {
    # Target doesn't exist, will be created
}

if (-not $tempDBMapped) {
    Write-Host "[INFO] Mapping TempDB data disk to target (LUN 3)..." -ForegroundColor Cyan
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $TempDBDiskPath | Out-Null
    Write-Host "[OK] TempDB data disk mapped to LUN 3 (T: drive)" -ForegroundColor Green
}

# TempDB Log Disk mapping (LUN 4)
$tempDBLogMapped = $false
try {
    $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
    if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $TempDBLogDiskPath }) {
        $tempDBLogMapped = $true
        Write-Host "[OK] TempDB log disk already mapped to target" -ForegroundColor Yellow
    }
} catch {
    # Target doesn't exist, will be created
}

if (-not $tempDBLogMapped) {
    Write-Host "[INFO] Mapping TempDB log disk to target (LUN 4)..." -ForegroundColor Cyan
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $TempDBLogDiskPath | Out-Null
    Write-Host "[OK] TempDB log disk mapped to LUN 4 (V: drive)" -ForegroundColor Green
}

# OPTIONAL: Witness Disk mapping (only if QuorumType=NodeAndDiskMajority)
if ($QuorumType -eq "NodeAndDiskMajority") {
    $WitnessDiskPath = Join-Path $iSCSIPath $WitnessDiskName

    $witnessMapped = $false
    try {
        $existingTarget = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
        if ($existingTarget.LunMappings | Where-Object { $_.Path -eq $WitnessDiskPath }) {
            $witnessMapped = $true
            Write-Host "[OK] Witness disk already mapped to target" -ForegroundColor Yellow
        }
    } catch {
        # Target doesn't exist, will be created
    }

    if (-not $witnessMapped) {
        Write-Host "[INFO] Mapping Witness disk to target (LUN 5)..." -ForegroundColor Cyan
        Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $WitnessDiskPath | Out-Null
        Write-Host "[OK] Witness disk mapped to LUN 5 (Quorum witness)" -ForegroundColor Green
    }
} else {
    Write-Host "[INFO] Witness disk mapping SKIPPED (QuorumType=$QuorumType)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 8: Verification and Summary
# ============================================================================
Write-Host "[STEP 8] Verification and Summary..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Get final configuration
$finalTarget = Get-IscsiServerTarget -TargetName $TargetName
$finalDataDisk = Get-IscsiVirtualDisk -Path $DataDiskPath
$finalLogDisk = Get-IscsiVirtualDisk -Path $LogDiskPath
$finalBackupDisk = Get-IscsiVirtualDisk -Path $BackupDiskPath
$finalTempDBDisk = Get-IscsiVirtualDisk -Path $TempDBDiskPath
$finalTempDBLogDisk = Get-IscsiVirtualDisk -Path $TempDBLogDiskPath

Write-Host "[SUMMARY] LAB-DC Configuration:" -ForegroundColor Cyan
Write-Host ""

try {
    $domain = Get-ADDomain
    Write-Host "DOMAIN:" -ForegroundColor Yellow
    Write-Host "  Name:     $($domain.Name)" -ForegroundColor White
    Write-Host "  NetBIOS:  $($domain.NetBIOSName)" -ForegroundColor White
    Write-Host "  Forest:   $($domain.Forest)" -ForegroundColor White
    Write-Host ""
} catch {
    Write-Host "DOMAIN:" -ForegroundColor Yellow
    Write-Host "  [NOT CONFIGURED] Reboot required after domain promotion" -ForegroundColor Red
    Write-Host ""
}

Write-Host "iSCSI TARGET:" -ForegroundColor Yellow
Write-Host "  Name:       $($finalTarget.TargetName)" -ForegroundColor White
Write-Host "  Initiators: $($finalTarget.InitiatorIds -join ', ')" -ForegroundColor White
Write-Host ""

Write-Host "VIRTUAL DISKS (alphabetical order - D, L, M, T, V):" -ForegroundColor Yellow
Write-Host "  Data: $DataDiskPath" -ForegroundColor White
Write-Host "        Size: $([math]::Round($finalDataDisk.Size/1GB, 1)) GB (LUN 0 → D: drive)" -ForegroundColor White
Write-Host ""
Write-Host "  Log:  $LogDiskPath" -ForegroundColor White
Write-Host "        Size: $([math]::Round($finalLogDisk.Size/1GB, 1)) GB (LUN 1 → L: drive)" -ForegroundColor White
Write-Host ""
Write-Host "  Backup: $BackupDiskPath" -ForegroundColor White
Write-Host "        Size: $([math]::Round($finalBackupDisk.Size/1GB, 1)) GB (LUN 2 → M: drive)" -ForegroundColor White
Write-Host ""
Write-Host "  TempDB Data: $TempDBDiskPath" -ForegroundColor White
Write-Host "        Size: $([math]::Round($finalTempDBDisk.Size/1GB, 1)) GB (LUN 3 → T: drive)" -ForegroundColor White
Write-Host ""
Write-Host "  TempDB Log: $TempDBLogDiskPath" -ForegroundColor White
Write-Host "        Size: $([math]::Round($finalTempDBLogDisk.Size/1GB, 1)) GB (LUN 4 → V: drive)" -ForegroundColor White
Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  LAB-DC Server Preparation Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "Option 1 - Automated (recommended):" -ForegroundColor Cyan
Write-Host "  cd \\$DCName\FCIDeployment" -ForegroundColor White
Write-Host "  .\Run-NextStep.ps1" -ForegroundColor White
Write-Host "  [Shows next step automatically]" -ForegroundColor Gray
Write-Host ""
Write-Host "Option 2 - Manual:" -ForegroundColor Cyan
Write-Host "  1. Create AD accounts: .\dc\01-CreateADAccounts.ps1" -ForegroundColor White
Write-Host "  2. Prepare SQL media: .\dc\02-PrepareSQLMedia.ps1" -ForegroundColor White
Write-Host "  3. Create witness share: .\dc\03-CreateWitnessShare.ps1" -ForegroundColor White
Write-Host "  4. Configure nodes (SQLNODE1, SQLNODE2)" -ForegroundColor White
Write-Host ""
