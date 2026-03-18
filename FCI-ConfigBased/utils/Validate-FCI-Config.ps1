<#
.SYNOPSIS
    Validates FCI-ConfigBased configuration file.

.DESCRIPTION
    Standalone configuration validator for SQL Server FCI deployments that checks for:
    - Missing required sections and values
    - Invalid IP address formats
    - Duplicate IP addresses
    - SQL Edition compatibility (Enterprise/Standard for FCI)
    - Empty or placeholder passwords
    - Best practice violations
    - Network connectivity (ping tests)
    - CAU configuration (ForcePauseAndDrain)
    - Storage configuration
    - TempDB file count vs CPU count

.PARAMETER ConfigPath
    Optional path to config file. If not specified, uses hierarchical config merge.

.EXAMPLE
    .\Validate-FCI-Config.ps1
    # Validates using hierarchical config merge (config-vmware.ini or config.ini)

.EXAMPLE
    .\Validate-FCI-Config.ps1 -ConfigPath "..\config-vmware.ini"
    # Validates specific config file

.NOTES
    Author: Istvan Safar
    Date: 2026-01-10
    Project: FCI-ConfigBased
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
Write-Host "  FCI Configuration Validator" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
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
# FCI-SPECIFIC VALIDATION
# ============================================================================

$result = @{
    Errors = @()
    Warnings = @()
    Info = @()
    HasErrors = $false
    HasWarnings = $false
}

# Helper: IP address format validation
function Test-IPAddress {
    param([string]$IP)
    if ([string]::IsNullOrWhiteSpace($IP)) { return $false }
    return $IP -match '^(\d{1,3}\.){3}\d{1,3}$'
}

# Helper: Check if value is empty or placeholder
function Test-EmptyOrPlaceholder {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $true }
    $placeholders = @('YourPasswordHere', 'CHANGE_ME', 'TODO', 'PLACEHOLDER', 'EDIT_THIS', 'TODOTODO')
    return $Value -in $placeholders
}

function Test-PasswordForSqlSetup {
    param (
        [string]$Password,
        [string]$Label
    )

    # Characters that cause command-line parsing issues in PowerShell/CMD/Bash
    # Expanded list includes: shell metacharacters, wildcards, comment chars, brackets
    $problematicChars = @('&', '|', '<', '>', '^', '`', '$', '"', "'", '\', '%', '!', '#', '*', '(', ')', '{', '}', '[', ']', ';')
    $found = $problematicChars | Where-Object { $Password.Contains($_) }

    if ($found.Count -gt 0) {
        $result.Warnings += "$Label contains PowerShell/cmd special characters: $($found -join ' ')"
        $result.Warnings += "  * These characters may cause SQL setup.exe command-line parsing issues"
        $result.Warnings += "  * Recommended SAFE characters: a-z A-Z 0-9 _ - . + @"
        $result.Warnings += "  * AVOID these: # * $ & < > ^ % ! ( ) { } [ ] | ; ' `" \ ``"
    }
}


# ============================================================================
# 1. REQUIRED SECTIONS CHECK
# ============================================================================
$requiredSections = @("General", "Network", "Nodes", "Cluster", "FCI", "SQLInstallation", "ServiceAccounts", "Storage", "TempDB", "Performance")
foreach ($section in $requiredSections) {
    if (-not $Config.ContainsKey($section)) {
        $result.Errors += "Missing required section: [$section]"
    }
}

# If missing critical sections, cannot continue validation
if ($result.Errors.Count -gt 0) {
    $result.HasErrors = $true
    Write-Host "[ERRORS] Critical configuration sections missing:" -ForegroundColor Red
    Write-Host ""
    foreach ($err in $result.Errors) {
        Write-Host "  [X] $err" -ForegroundColor Red
    }
    Write-Host ""
    Write-Host "Fix errors before deployment!" -ForegroundColor Red
    exit 1
}

# ============================================================================
# 2. IP ADDRESS FORMAT VALIDATION
# ============================================================================
$ipFields = @(
    @{Section="Nodes"; Key="Node1IP"; Name="Node1 IP"; Required=$true},
    @{Section="Nodes"; Key="Node2IP"; Name="Node2 IP"; Required=$true},
    @{Section="Network"; Key="Gateway"; Name="Gateway"; Required=$true},
    @{Section="Network"; Key="DNS"; Name="DNS Server"; Required=$true},
    @{Section="Cluster"; Key="ClusterIP"; Name="Cluster IP"; Required=$true},
    @{Section="FCI"; Key="FCIIP"; Name="FCI IP"; Required=$true}
)

foreach ($field in $ipFields) {
    if ($Config.ContainsKey($field.Section) -and $Config[$field.Section].ContainsKey($field.Key)) {
        $ip = $Config[$field.Section][$field.Key]
        if (-not (Test-IPAddress $ip)) {
            if ($field.Required) {
                $result.Errors += "$($field.Name) has invalid IP format: '$ip' ([$($field.Section)].$($field.Key))"
            } else {
                $result.Warnings += "$($field.Name) has invalid IP format: '$ip'"
            }
        }
    } else {
        if ($field.Required) {
            $result.Errors += "$($field.Name) is missing in config ([$($field.Section)].$($field.Key))"
        }
    }
}

# ============================================================================
# 3. DUPLICATE IP CHECK
# ============================================================================
$allIPs = @()
foreach ($field in $ipFields) {
    if ($Config.ContainsKey($field.Section) -and $Config[$field.Section].ContainsKey($field.Key)) {
        $ip = $Config[$field.Section][$field.Key]
        if ((Test-IPAddress $ip) -and ($ip -in $allIPs)) {
            $result.Errors += "Duplicate IP address detected: $ip ($($field.Name))"
        }
        if (Test-IPAddress $ip) {
            $allIPs += $ip
        }
    }
}

# ============================================================================
# 4. SUBNET CONSISTENCY CHECK (WARNING, not ERROR)
# ============================================================================
if ($Config.ContainsKey("Nodes")) {
    $node1IP = $Config.Nodes.Node1IP
    $node2IP = $Config.Nodes.Node2IP

    if ((Test-IPAddress $node1IP) -and (Test-IPAddress $node2IP)) {
        $subnet1 = ($node1IP -split '\.')[0..2] -join '.'
        $subnet2 = ($node2IP -split '\.')[0..2] -join '.'

        if ($subnet1 -ne $subnet2) {
            $result.Warnings += "Node1 ($node1IP) and Node2 ($node2IP) are in different subnets"
            $result.Info += "Multi-subnet cluster detected - ensure routing is configured between subnets"
        }
    }
}

# ============================================================================
# 5. SQL EDITION CHECK (FCI supports Enterprise and Standard)
# ============================================================================
if ($Config.ContainsKey("SQLInstallation") -and $Config.SQLInstallation.ContainsKey("SQLEdition")) {
    $edition = $Config.SQLInstallation.SQLEdition
    $validEditions = @("Enterprise", "Standard", "Developer", "Evaluation")
    if ($edition -notin $validEditions) {
        $result.Errors += "SQL Edition must be one of: $($validEditions -join ', ') (found: '$edition')"
    }

    # Developer/Evaluation warning for production
    if ($edition -in @("Developer", "Evaluation")) {
        if ($Config.ContainsKey("Environment") -and $Config.Environment.EnvironmentType -eq "Production") {
            $result.Warnings += "SQL Edition '$edition' is not licensed for production use!"
        }
    }
} else {
    $result.Errors += "SQL Edition not specified in [SQLInstallation].SQLEdition"
}

# ============================================================================
# 6. SERVICE ACCOUNT VALIDATION
# ============================================================================
if ($Config.ContainsKey("ServiceAccounts")) {
    $AccountType = if ($Config.ServiceAccounts.ContainsKey("AccountType")) { $Config.ServiceAccounts.AccountType } else { "Standard" }

    if ($AccountType -eq "gMSA") {
        # gMSA-specific validation
        if (-not $Config.ServiceAccounts.ContainsKey("gMSAName") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.gMSAName)) {
            $result.Errors += "gMSA account name not set: [ServiceAccounts].gMSAName"
        } else {
            # Check if gMSA name contains domain prefix (backslash)
            $gmsaName = $Config.ServiceAccounts.gMSAName
            if ($gmsaName -match '\\') {
                $result.Errors += "gMSAName must NOT include domain prefix (found: '$gmsaName'). Use only the account name (e.g., 'svc-sql-fci01' not 'VINCO\svc-sql-fci01'). The script automatically adds the domain prefix from [General].DomainNetBIOS"
            }
            # Note: gMSA names should NOT have $ at the end in config - the script adds it automatically
            if ($gmsaName -match '\$$') {
                $result.Warnings += "gMSAName should NOT include trailing $ (found: '$gmsaName'). The script automatically adds $ for gMSA accounts. Recommended: Remove the $ from config"
            }
        }
        $result.Info += "Using gMSA (Group Managed Service Account) - automatic password management"

    } elseif ($AccountType -eq "Standard") {
        # Standard account-specific validation
        if (-not $Config.ServiceAccounts.ContainsKey("StandardAccountName") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.StandardAccountName)) {
            $result.Errors += "Standard account name not set: [ServiceAccounts].StandardAccountName"
        } else {
            # Check if account name contains domain prefix (backslash)
            $stdAccountName = $Config.ServiceAccounts.StandardAccountName
            if ($stdAccountName -match '\\') {
                $result.Errors += "StandardAccountName must NOT include domain prefix (found: '$stdAccountName'). Use only the account name (e.g., 'sqladmins' not 'VINCO\sqladmins'). The script automatically adds the domain prefix from [General].DomainNetBIOS"
            }
        }

        if (-not $Config.ServiceAccounts.ContainsKey("StandardAccountPassword") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.StandardAccountPassword)) {
            $result.Errors += "Standard account password not set or is placeholder: [ServiceAccounts].StandardAccountPassword"
        } else {
            Test-PasswordForSqlSetup -Password $Config.ServiceAccounts.StandardAccountPassword -Label "StandardAccountPassword"           
        }

        # Best practice: Password never expires
        if ($Config.ServiceAccounts.ContainsKey("PasswordNeverExpires")) {
            $pneValue = $Config.ServiceAccounts.PasswordNeverExpires
            $pneBool = $null

            if ($pneValue -is [bool]) {
                $pneBool = $pneValue
            }
            elseif ($pneValue -is [string]) {
                $pneBool = [System.Convert]::ToBoolean($pneValue.Trim())
            }
            else {
                throw "Invalid PasswordNeverExpires type: $($pneValue.GetType().Name)"
            }

            if ($pneBool) {
                $result.Info += "PasswordNeverExpires is True - good configuration"
            } else {
                $result.Warnings += "PasswordNeverExpires is False - may cause service disruption on password expiry"
            }
        }
    } else {
        $result.Errors += "Invalid AccountType: '$AccountType' (must be 'gMSA' or 'Standard')"
    }
}

# ============================================================================
# 7. SQL SERVER AUTHENTICATION (SA PASSWORD)
# ============================================================================
if ($Config.ContainsKey("SQLInstallation")) {
    if ($Config.SQLInstallation.ContainsKey("EnableMixedMode")) {
        $mixedModeValue = $Config.SQLInstallation.EnableMixedMode
        $mixedModeBool = if ($mixedModeValue -is [bool]) { $mixedModeValue } elseif ($mixedModeValue -is [string]) { [System.Convert]::ToBoolean($mixedModeValue.Trim()) } else { $false }

        if ($mixedModeBool) {
            if (-not $Config.SQLInstallation.ContainsKey("SAPassword") -or (Test-EmptyOrPlaceholder $Config.SQLInstallation.SAPassword)) {
                $result.Errors += "Mixed Mode enabled but SA password not set or is placeholder: [SQLInstallation].SAPassword"
            } else {
                # Validate SA password does not contain problematic characters
                Test-PasswordForSqlSetup -Password $Config.SQLInstallation.SAPassword -Label "SAPassword"                

                $result.Info += "Mixed Mode enabled - SQL Server Authentication available"
            }
        } else {
            $result.Info += "Mixed Mode disabled - Windows Authentication only"
        }
    }
}

# ============================================================================
# 8. PRODUCT KEY VALIDATION
# ============================================================================
if ($Config.ContainsKey("SQLInstallation")) {
    $edition = $Config.SQLInstallation.SQLEdition
    if ($edition -in @("Enterprise", "Standard")) {
        if (-not $Config.SQLInstallation.ContainsKey("ProductKey") -or (Test-EmptyOrPlaceholder $Config.SQLInstallation.ProductKey)) {
            $result.Errors += "SQL Edition '$edition' requires Product Key: [SQLInstallation].ProductKey"
        }
    }
}

# ============================================================================
# 9. EMPTY REQUIRED VALUES CHECK
# ============================================================================
$requiredValues = @(
    @{Section="General"; Key="DomainName"; Name="Domain Name"},
    @{Section="Nodes"; Key="Node1"; Name="Node1 Name"},
    @{Section="Nodes"; Key="Node2"; Name="Node2 Name"},
    @{Section="Nodes"; Key="PrimaryNode"; Name="Primary Node"},
    @{Section="Cluster"; Key="ClusterName"; Name="Cluster Name"},
    @{Section="FCI"; Key="FCIName"; Name="FCI Name"},
    @{Section="FCI"; Key="InstanceName"; Name="SQL Instance Name"}
)

foreach ($field in $requiredValues) {
    if ($Config.ContainsKey($field.Section) -and $Config[$field.Section].ContainsKey($field.Key)) {
        $value = $Config[$field.Section][$field.Key]
        if (Test-EmptyOrPlaceholder $value) {
            $result.Errors += "$($field.Name) is empty or placeholder: [$($field.Section)].$($field.Key)"
        }
    } else {
        $result.Errors += "$($field.Name) is missing: [$($field.Section)].$($field.Key)"
    }
}

# ============================================================================
# 10. PRIMARY NODE VALIDATION
# ============================================================================
if ($Config.ContainsKey("Nodes")) {
    $primaryNode = $Config.Nodes.PrimaryNode
    $node1 = $Config.Nodes.Node1
    $node2 = $Config.Nodes.Node2

    if ($primaryNode -ne $node1 -and $primaryNode -ne $node2) {
        $result.Errors += "PrimaryNode '$primaryNode' must be either Node1 ('$node1') or Node2 ('$node2')"
    }
}

# ============================================================================
# 11. BEST PRACTICES CHECKS (WARNINGS)
# ============================================================================

# TempDB file count vs CPU count
if ($Config.ContainsKey("TempDB") -and $Config.TempDB.ContainsKey("FileCount") -and
    $Config.ContainsKey("Nodes") -and $Config.Nodes.ContainsKey("CPUCount")) {

    $tempDBFiles = [int]$Config.TempDB.FileCount
    $cpuCount = [int]$Config.Nodes.CPUCount

    if ($tempDBFiles -ne $cpuCount) {
        $result.Warnings += "TempDB FileCount ($tempDBFiles) != CPU Count ($cpuCount) - not optimal for performance"
    } else {
        $result.Info += "TempDB FileCount ($tempDBFiles) matches CPU Count ($cpuCount) - optimal configuration"
    }
}

# Max Server Memory validation
if ($Config.ContainsKey("Performance") -and $Config.Performance.ContainsKey("MaxServerMemoryMB") -and
    $Config.ContainsKey("Nodes") -and $Config.Nodes.ContainsKey("MemoryGB")) {

    $maxMemMB = [int]$Config.Performance.MaxServerMemoryMB
    $totalMemMB = [int]$Config.Nodes.MemoryGB * 1024
    $osReserveMB = $totalMemMB - $maxMemMB

    if ($osReserveMB -lt 4096) {
        $result.Warnings += "Max Server Memory ($maxMemMB MB) leaves only $osReserveMB MB for OS (recommended: at least 4 GB)"
    } elseif ($osReserveMB -gt 16384) {
        $result.Warnings += "Max Server Memory ($maxMemMB MB) leaves $osReserveMB MB for OS (you may be under-utilizing RAM)"
    } else {
        $result.Info += "Max Server Memory ($maxMemMB MB) leaves $osReserveMB MB for OS - good configuration"
    }
}

# Instant File Initialization
if ($Config.ContainsKey("Features") -and $Config.Features.ContainsKey("EnableInstantFileInit")) {
    $ifiValue = $Config.Features.EnableInstantFileInit
    
    $ifiBool = $null

    if ($ifiValue -is [bool]) {
        $ifiBool = $ifiValue
    }
    elseif ($ifiValue -is [string]) {
        $ifiBool = [System.Convert]::ToBoolean($ifiValue.Trim())
    }
    else {
        throw "Invalid EnableInstantFileInit type: $($ifiValue.GetType().Name)"
    }

    if ($ifiBool) {
        $result.Info += "Instant File Initialization is enabled - fast restore/growth operations"
    } else {
        $result.Warnings += "Instant File Initialization is disabled - slower restore/growth operations"
    }
}

# ============================================================================
# 12. CAU CONFIGURATION VALIDATION
# ============================================================================
if ($Config.ContainsKey("CAU")) {
    # ForcePauseAndDrain check (critical for Windows Server 2019/2022)
    if ($Config.CAU.ContainsKey("EnableFirewallRules")) {
        if ($Config.CAU.EnableFirewallRules -ne $true -and $Config.CAU.EnableFirewallRules -ne "True") {
            $result.Warnings += "CAU EnableFirewallRules is not set to True - may cause 'Remote Shutdown' firewall errors"
        }
    }

    # VCO Name length validation
    if ($Config.CAU.ContainsKey("VirtualComputerObjectName") -and -not (Test-EmptyOrPlaceholder $Config.CAU.VirtualComputerObjectName)) {
        $vcoName = $Config.CAU.VirtualComputerObjectName
        if ($vcoName.Length -gt 15) {
            $result.Errors += "CAU VirtualComputerObjectName is too long: '$vcoName' (max 15 characters)"
        }
    }
}

# ============================================================================
# 13. QUORUM CONFIGURATION VALIDATION
# ============================================================================
if ($Config.ContainsKey("Quorum")) {
    $quorumType = $Config.Quorum.QuorumType

    if ($quorumType -eq "CloudWitness") {
        if (-not $Config.Quorum.ContainsKey("CloudWitnessAccountName") -or (Test-EmptyOrPlaceholder $Config.Quorum.CloudWitnessAccountName)) {
            $result.Errors += "QuorumType is CloudWitness but CloudWitnessAccountName is missing or empty"
        }
        if (-not $Config.Quorum.ContainsKey("CloudWitnessKey") -or (Test-EmptyOrPlaceholder $Config.Quorum.CloudWitnessKey)) {
            $result.Errors += "QuorumType is CloudWitness but CloudWitnessKey is missing or empty"
        }
        $result.Info += "Using Cloud Witness (Azure Storage) for quorum - modern best practice"
    } elseif ($quorumType -eq "FileShareWitness") {
        if (-not $Config.Quorum.ContainsKey("FileShareWitnessPath") -or (Test-EmptyOrPlaceholder $Config.Quorum.FileShareWitnessPath)) {
            $result.Errors += "QuorumType is FileShareWitness but FileShareWitnessPath is missing or empty"
        }
    } elseif ($quorumType -eq "NodeAndDiskMajority") {
        $result.Info += "Using Node and Disk Majority quorum (requires witness disk)"
    }
}

# ============================================================================
# 14. NETWORK CONNECTIVITY CHECKS (WARNINGS)
# ============================================================================
if ($Config.ContainsKey("Network")) {
    if ($Config.Network.ContainsKey("Gateway")) {
        $gateway = $Config.Network.Gateway
        if (Test-IPAddress $gateway) {
            if (-not (Test-Connection -ComputerName $gateway -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
                $result.Warnings += "Gateway not pingable: $gateway (may be normal if firewall blocks ICMP)"
            }
        }
    }

    if ($Config.Network.ContainsKey("DNS")) {
        $dns = $Config.Network.DNS
        if (Test-IPAddress $dns) {
            if (-not (Test-Connection -ComputerName $dns -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
                $result.Warnings += "DNS server not pingable: $dns (may be normal if firewall blocks ICMP)"
            }
        }
    }
}

# ============================================================================
# 15. STORAGE CONFIGURATION VALIDATION
# ============================================================================
if ($Config.ContainsKey("Storage")) {
    # Check drive letters are unique
    $driveLetters = @()
    $driveKeys = @("SharedTempDBDrive", "SharedDataDrive", "SharedLogDrive", "SharedBackupDrive")

    foreach ($key in $driveKeys) {
        if ($Config.Storage.ContainsKey($key)) {
            $drive = $Config.Storage[$key]
            if ($drive -in $driveLetters) {
                $result.Errors += "Duplicate drive letter detected: $drive (Storage.$key)"
            }
            $driveLetters += $drive
        }
    }
}

# ============================================================================
# FINALIZE RESULT
# ============================================================================
$result.HasErrors = $result.Errors.Count -gt 0
$result.HasWarnings = $result.Warnings.Count -gt 0

# Display errors
if ($result.HasErrors) {
    Write-Host "[ERRORS] Configuration issues found:" -ForegroundColor Red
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
    Write-Host "[OK] Configuration is VALID!" -ForegroundColor Green
    Write-Host ""
    Write-Host "Ready to deploy!" -ForegroundColor Green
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
        Write-Host "Fix errors before deployment!" -ForegroundColor Red
        exit 1
    }
    else {
        Write-Host "Warnings should be reviewed, but deployment can proceed." -ForegroundColor Yellow
        exit 0
    }
}

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Show configuration summary
Write-Host "Configuration Summary:" -ForegroundColor Cyan
Write-Host ""
Show-ConfigSummary -Config $Config

exit 0
