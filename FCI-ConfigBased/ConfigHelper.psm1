function Get-ConfigPath {
    <#
    .SYNOPSIS
    Auto-detects config file path with hierarchical fallback logic.

    .DESCRIPTION
    Priority order:
    1. Explicit ConfigPath parameter (if provided and exists)
    2. Local config.ini in script directory (e.g., migration\config.ini)
    3. Root config.ini in parent directory (e.g., ..\config.ini)

    .PARAMETER ConfigPath
    Explicit config file path (optional)

    .EXAMPLE
    $configPath = Get-ConfigPath
    # Auto-detects: .\config.ini or ..\config.ini

    .EXAMPLE
    $configPath = Get-ConfigPath -ConfigPath "F:\Custom\my-config.ini"
    # Uses explicit path
    #>
    param(
        [string]$ConfigPath = $null
    )

    # Priority 1: Explicit config path provided
    if ($ConfigPath -and (Test-Path $ConfigPath)) {
        Write-Host "[CONFIG] Using explicit config: $ConfigPath" -ForegroundColor Magenta
        return (Resolve-Path $ConfigPath).Path
    }

    # Priority 2: Local config.ini in current directory
    # Use Get-Location to respect Set-Location changes
    # IMPORTANT: Check if we're in a FileSystem location, not SQLSERVER:\ or other providers
    $currentLocation = Get-Location
    if ($currentLocation.Provider.Name -ne "FileSystem") {
        $scriptDir = $PSScriptRoot
    } else {
        $scriptDir = $currentLocation.Path
    }
    $localConfig = Join-Path $scriptDir "config.ini"
    if (Test-Path $localConfig) {
        Write-Host "[CONFIG] Using local config: $localConfig" -ForegroundColor Green
        return (Resolve-Path $localConfig).Path
    }

    # Priority 3: Root config.ini in parent directory
    $rootConfig = Join-Path $scriptDir "..\config.ini"
    if (Test-Path $rootConfig) {
        Write-Host "[CONFIG] Using root config: $rootConfig" -ForegroundColor Yellow
        return (Resolve-Path $rootConfig).Path
    }

    # Not found anywhere
    throw "Config file not found! Searched: explicit path, .\config.ini, ..\config.ini"
}

function Read-IniFile {
    <#
    .SYNOPSIS
    Internal helper to parse a single INI file.
    #>
    param([string]$Path)

    $config = @{}
    $currentSection = $null

    Get-Content $Path | ForEach-Object {
        $line = $_.Trim()

        # Skip comments and empty lines
        if ($line -match '^\s*#' -or $line -match '^\s*$') {
            return
        }

        if ($line -match '^\[(.+)\]$') {
            $currentSection = $matches[1]
            if (-not $config.ContainsKey($currentSection)) {
                $config[$currentSection] = @{}
            }
        }
        elseif ($line -match '^([^=]+)=(.*)$' -and $currentSection) {
            $key = $matches[1].Trim()
            $value = $matches[2].Trim()

            # Type conversion
            if ($value -eq 'True') { $value = $true }
            elseif ($value -eq 'False') { $value = $false }

            $config[$currentSection][$key] = $value
        }
    }

    return $config
}

function Merge-Config {
    <#
    .SYNOPSIS
    Merges two config hashtables (local overrides root).
    #>
    param(
        [hashtable]$Root,
        [hashtable]$Local
    )

    $merged = @{}

    # Copy all root sections
    foreach ($section in $Root.Keys) {
        $merged[$section] = @{}
        foreach ($key in $Root[$section].Keys) {
            $merged[$section][$key] = $Root[$section][$key]
        }
    }

    # Override with local values
    foreach ($section in $Local.Keys) {
        if (-not $merged.ContainsKey($section)) {
            $merged[$section] = @{}
        }
        foreach ($key in $Local[$section].Keys) {
            $merged[$section][$key] = $Local[$section][$key]
        }
    }

    return $merged
}

function Get-Config {
    <#
    .SYNOPSIS
    Reads and merges INI config files hierarchically.

    .DESCRIPTION
    TRUE HIERARCHICAL CONFIG:
    1. Reads ROOT config (if exists): ..\config.ini
    2. Reads LOCAL config (if exists): .\config.ini
    3. MERGES them: Local values OVERRIDE root values
    4. Returns merged config

    This allows:
    - Common values in ROOT config (domain, network, SQL settings)
    - Specific overrides in LOCAL config (deployment/migration-specific)

    .PARAMETER ConfigPath
    Optional explicit config path. If provided, reads ONLY that file (no merge).

    .EXAMPLE
    $config = Get-Config
    # Merges ..\config.ini + .\config.ini

    .EXAMPLE
    $config = Get-Config -ConfigPath "F:\Custom\my-config.ini"
    # Uses only explicit config (no merge)
    #>
    param(
        [string]$ConfigPath = $null
    )

    # If explicit path provided, read ONLY that file (no merge)
    if ($ConfigPath) {
        if (-not (Test-Path $ConfigPath)) {
            throw "Config file not found: $ConfigPath"
        }
        Write-Host "[CONFIG] Using explicit config: $ConfigPath" -ForegroundColor Magenta
        return Read-IniFile -Path $ConfigPath
    }

    # Hierarchical mode: detect local and root configs
    # Use Get-Location (current directory) for hierarchical detection
    # This allows scripts to Set-Location to specific subfolder (install/, migration/)
    # IMPORTANT: Check if we're in a FileSystem location, not SQLSERVER:\ or other providers
    $currentLocation = Get-Location
    if ($currentLocation.Provider.Name -ne "FileSystem") {
        # Not in FileSystem (e.g., SQLSERVER:\), use module directory instead
        $scriptDir = $PSScriptRoot
        Write-Host "[CONFIG] Non-FileSystem location detected, using module path: $scriptDir" -ForegroundColor Yellow
    } else {
        $scriptDir = $currentLocation.Path
    }
    $localConfig = Join-Path $scriptDir "config.ini"
    $rootConfig = Join-Path $scriptDir "..\config.ini"

    $localExists = Test-Path $localConfig
    $rootExists = Test-Path $rootConfig

    # Case 1: Both exist -> MERGE (local overrides root)
    if ($localExists -and $rootExists) {
        Write-Host "[CONFIG] Hierarchical merge:" -ForegroundColor Cyan
        Write-Host "  ROOT:  $rootConfig" -ForegroundColor Yellow
        Write-Host "  LOCAL: $localConfig" -ForegroundColor Green

        $rootCfg = Read-IniFile -Path $rootConfig
        $localCfg = Read-IniFile -Path $localConfig
        $merged = Merge-Config -Root $rootCfg -Local $localCfg

        Write-Host "  [OK] Merged config ready (local overrides root)" -ForegroundColor Green
        return $merged
    }

    # Case 2: Only local exists
    if ($localExists) {
        Write-Host "[CONFIG] Using local config: $localConfig" -ForegroundColor Green
        return Read-IniFile -Path $localConfig
    }

    # Case 3: Only root exists
    if ($rootExists) {
        Write-Host "[CONFIG] Using root config: $rootConfig" -ForegroundColor Yellow
        return Read-IniFile -Path $rootConfig
    }

    # Case 4: Neither exists -> error
    throw "Config file not found! Searched: $localConfig, $rootConfig"
}

function Get-ConfigValue {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,
        
        [Parameter(Mandatory)]
        [string]$Section,
        
        [Parameter(Mandatory)]
        [string]$Key,
        
        [string]$Default = $null
    )
    
    if ($Config.ContainsKey($Section) -and $Config[$Section].ContainsKey($Key)) {
        return $Config[$Section][$Key]
    }
    
    if ($null -ne $Default) {
        return $Default
    }
    
    throw "Config value not found: [$Section].$Key"
}

function Show-ConfigSummary {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    
    Write-Host "=== Configuration Summary ===" -ForegroundColor Cyan
    Write-Host ""
    
    foreach ($section in $Config.Keys | Sort-Object) {
        Write-Host "[$section]" -ForegroundColor Yellow
        foreach ($key in $Config[$section].Keys | Sort-Object) {
            $value = $Config[$section][$key]
            if ($key -like "*Password*") {
                $value = "********"
            }
            Write-Host "  $key = $value"
        }
        Write-Host ""
    }
}

function Test-Config {
    <#
    .SYNOPSIS
    Validates configuration file for errors, warnings, and informational messages.

    .DESCRIPTION
    Performs comprehensive validation on config hashtable:
    - ERRORS: Must be fixed (invalid formats, missing required values, incompatibilities)
    - WARNINGS: Should be reviewed (best practice violations, suspicious values)
    - INFO: Informational messages (multi-subnet detected, etc.)

    No caching - validates fresh every time for accuracy.

    .PARAMETER Config
    Configuration hashtable from Get-Config.

    .EXAMPLE
    $config = Get-Config
    $result = Test-Config -Config $config
    if ($result.HasErrors) { ... }

    .OUTPUTS
    Hashtable with:
    - Errors: Array of error messages
    - Warnings: Array of warning messages
    - Info: Array of info messages
    - HasErrors: Boolean
    - HasWarnings: Boolean
    #>
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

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
        return $IP -match '^(\d{1,3}\.){3}\d{1,3}$'
    }

    # Helper: Check if value is empty or placeholder
    function Test-EmptyOrPlaceholder {
        param([string]$Value)
        $placeholders = @('YourPasswordHere', 'CHANGE_ME', 'TODO', 'PLACEHOLDER', 'EDIT_THIS', '')
        return $Value -in $placeholders -or [string]::IsNullOrWhiteSpace($Value)
    }

    # ========================================================================
    # 1. AUTO-DETECT ENVIRONMENT TYPE (FCI vs AG)
    # ========================================================================
    $isFCI = $Config.ContainsKey("FCI")
    $isAG = $Config.ContainsKey("AvailabilityGroup")

    if ($isFCI -and $isAG) {
        $result.Errors += "Configuration contains both [FCI] and [AvailabilityGroup] sections - ambiguous environment type"
        $result.HasErrors = $true
        return $result
    }

    if (-not $isFCI -and -not $isAG) {
        $result.Errors += "Cannot determine environment type - missing both [FCI] and [AvailabilityGroup] sections"
        $result.HasErrors = $true
        return $result
    }

    $result.Info += if ($isFCI) { "Detected environment: SQL Server FCI (Failover Cluster Instance)" } else { "Detected environment: SQL Server Always On AG (Availability Group)" }

    # ========================================================================
    # 2. REQUIRED SECTIONS CHECK (environment-specific)
    # ========================================================================
    $requiredSections = @("General", "Network", "Cluster", "SQLInstallation", "ServiceAccounts")

    if ($isFCI) {
        $requiredSections += @("Nodes", "FCI", "Storage", "TempDB", "Performance")
    } else {
        $requiredSections += @("SQLNodes", "AvailabilityGroup")
    }

    foreach ($section in $requiredSections) {
        if (-not $Config.ContainsKey($section)) {
            $result.Errors += "Missing required section: [$section]"
        }
    }

    # If missing critical sections, cannot continue validation
    if ($result.Errors.Count -gt 0) {
        $result.HasErrors = $true
        return $result
    }

    # ========================================================================
    # 3. IP ADDRESS FORMAT VALIDATION (environment-specific)
    # ========================================================================
    $ipFields = @(
        @{Section="Network"; Key="Gateway"; Name="Gateway"},
        @{Section="Network"; Key="DNS"; Name="DNS Server"},
        @{Section="Cluster"; Key="ClusterIP"; Name="Cluster IP"}
    )

    if ($isFCI) {
        $ipFields += @(
            @{Section="Nodes"; Key="Node1IP"; Name="Node1 IP"},
            @{Section="Nodes"; Key="Node2IP"; Name="Node2 IP"},
            @{Section="FCI"; Key="FCIIP"; Name="FCI IP"}
        )
    } else {
        $ipFields += @(
            @{Section="SQLNodes"; Key="Node1IP"; Name="Node1 IP"},
            @{Section="SQLNodes"; Key="Node2IP"; Name="Node2 IP"},
            @{Section="AvailabilityGroup"; Key="ListenerIP"; Name="AG Listener IP"}
        )
    }

    foreach ($field in $ipFields) {
        if ($Config.ContainsKey($field.Section) -and $Config[$field.Section].ContainsKey($field.Key)) {
            $ip = $Config[$field.Section][$field.Key]
            if (-not (Test-IPAddress $ip)) {
                $result.Errors += "$($field.Name) has invalid IP format: '$ip'"
            }
        } else {
            $result.Errors += "$($field.Name) is missing in config ([$($field.Section)].$($field.Key))"
        }
    }

    # ========================================================================
    # 3. DUPLICATE IP CHECK
    # ========================================================================
    $allIPs = @()
    foreach ($field in $ipFields) {
        if ($Config.ContainsKey($field.Section) -and $Config[$field.Section].ContainsKey($field.Key)) {
            $ip = $Config[$field.Section][$field.Key]
            if ($ip -in $allIPs) {
                $result.Errors += "Duplicate IP address detected: $ip ($($field.Name))"
            }
            $allIPs += $ip
        }
    }

    # ========================================================================
    # 4. SUBNET CONSISTENCY CHECK (WARNING, not ERROR)
    # ========================================================================
    $nodeSection = if ($isFCI) { "Nodes" } else { "SQLNodes" }
    if ($Config.ContainsKey($nodeSection)) {
        $node1IP = $Config[$nodeSection].Node1IP
        $node2IP = $Config[$nodeSection].Node2IP

        if ((Test-IPAddress $node1IP) -and (Test-IPAddress $node2IP)) {
            $subnet1 = ($node1IP -split '\.')[0..2] -join '.'
            $subnet2 = ($node2IP -split '\.')[0..2] -join '.'

            if ($subnet1 -ne $subnet2) {
                $result.Warnings += "Node1 ($node1IP) and Node2 ($node2IP) are in different subnets"
                $result.Info += "Multi-subnet cluster detected - ensure routing is configured between subnets"
                if (-not $isFCI) {
                    $result.Info += "Connection strings should include MultiSubnetFailover=True"
                }
            }
        }
    }

    # ========================================================================
    # 5. SQL EDITION CHECK (AG requires Enterprise, FCI supports Standard/Enterprise)
    # ========================================================================
    if ($Config.ContainsKey("SQLInstallation") -and $Config.SQLInstallation.ContainsKey("SQLEdition")) {
        $edition = $Config.SQLInstallation.SQLEdition
        $validEditions = @("Enterprise", "Standard", "Developer", "Evaluation")

        if ($edition -notin $validEditions) {
            $result.Errors += "SQL Edition must be one of: $($validEditions -join ', ') (found: '$edition')"
        }

        # AG requires Enterprise
        if ($isAG -and $edition -ne "Enterprise") {
            $result.Errors += "SQL Edition must be 'Enterprise' for Always On AG (found: '$edition')"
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

    # ========================================================================
    # 6. SERVICE ACCOUNT VALIDATION
    # ========================================================================
    if ($Config.ContainsKey("ServiceAccounts")) {
        $AccountType = if ($Config.ServiceAccounts.ContainsKey("AccountType")) { $Config.ServiceAccounts.AccountType } else { "Standard" }

        if ($AccountType -eq "gMSA") {
            # gMSA-specific validation
            if (-not $Config.ServiceAccounts.ContainsKey("gMSAName") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.gMSAName)) {
                $result.Errors += "gMSA account name not set: [ServiceAccounts].gMSAName"
            }

            if ($Config.ServiceAccounts.ContainsKey("gMSARetrievalHosts")) {
                $hosts = $Config.ServiceAccounts.gMSARetrievalHosts
                if (Test-EmptyOrPlaceholder $hosts) {
                    $result.Warnings += "gMSA retrieval hosts not configured - may cause authentication issues"
                }
            } else {
                $result.Warnings += "gMSA retrieval hosts not configured - specify cluster nodes"
            }

            # INFO: gMSA doesn't need password validation
            $result.Info += "Using gMSA (Group Managed Service Account) - automatic password management"

        } elseif ($AccountType -eq "Standard") {
            # Standard account-specific validation
            if (-not $Config.ServiceAccounts.ContainsKey("StandardAccountName") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.StandardAccountName)) {
                $result.Errors += "Standard account name not set: [ServiceAccounts].StandardAccountName"
            }

            if (-not $Config.ServiceAccounts.ContainsKey("StandardAccountPassword") -or (Test-EmptyOrPlaceholder $Config.ServiceAccounts.StandardAccountPassword)) {
                $result.Errors += "Standard account password not set: [ServiceAccounts].StandardAccountPassword"
            }

            # Check legacy password fields for backwards compatibility
            $passwordFields = @("SQLServicePassword", "AgentServicePassword", "ClusterServicePassword")
            foreach ($field in $passwordFields) {
                if ($Config.ServiceAccounts.ContainsKey($field)) {
                    $pwd = $Config.ServiceAccounts[$field]
                    if (Test-EmptyOrPlaceholder $pwd) {
                        $result.Warnings += "Password placeholder detected for: [ServiceAccounts].$field"
                    }
                }
            }

            # Best practice: Password never expires
            if ($Config.ServiceAccounts.ContainsKey("PasswordNeverExpires")) {
                $pneValue = $Config.ServiceAccounts.PasswordNeverExpires
                $pneBool = if ($pneValue -is [bool]) { $pneValue } elseif ($pneValue -is [string]) { [System.Convert]::ToBoolean($pneValue.Trim()) } else { $false }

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

    # ========================================================================
    # 7. EMPTY REQUIRED VALUES CHECK
    # ========================================================================
    $requiredValues = @(
        @{Section="General"; Key="DomainName"; Name="Domain Name"},
        @{Section="SQLNodes"; Key="Node1Name"; Name="Node1 Name"},
        @{Section="SQLNodes"; Key="Node2Name"; Name="Node2 Name"},
        @{Section="Cluster"; Key="ClusterName"; Name="Cluster Name"},
        @{Section="AvailabilityGroup"; Key="AGName"; Name="AG Name"},
        @{Section="AvailabilityGroup"; Key="ListenerName"; Name="AG Listener Name"}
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

    # ========================================================================
    # 8. BEST PRACTICES CHECKS (WARNINGS)
    # ========================================================================

    # TempDB file count vs CPU count
    if ($Config.ContainsKey("TempDB") -and $Config.TempDB.ContainsKey("FileCount") -and
        $Config.ContainsKey("SQLNodes") -and $Config.SQLNodes.ContainsKey("CPUCount")) {

        $tempDBFiles = [int]$Config.TempDB.FileCount
        $cpuCount = [int]$Config.SQLNodes.CPUCount

        if ($tempDBFiles -ne $cpuCount) {
            $result.Warnings += "TempDB FileCount ($tempDBFiles) != CPU Count ($cpuCount) - not optimal for performance"
        }
    }

    # Instant File Initialization
    if ($Config.ContainsKey("SQLInstallation") -and $Config.SQLInstallation.ContainsKey("InstantFileInitialization")) {
        if ($Config.SQLInstallation.InstantFileInitialization -eq $false -or $Config.SQLInstallation.InstantFileInitialization -eq "False") {
            $result.Warnings += "Instant File Initialization is disabled - slower restore/growth operations"
        }
    }

    # ========================================================================
    # 9. NETWORK CONNECTIVITY CHECKS (WARNINGS)
    # ========================================================================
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

    # ========================================================================
    # 10. INFORMATIONAL MESSAGES
    # ========================================================================
    $result.Info += "Validated $($Config.Keys.Count) configuration sections"

    # Count total keys
    $totalKeys = 0
    foreach ($section in $Config.Keys) {
        $totalKeys += $Config[$section].Keys.Count
    }
    $result.Info += "Validated $totalKeys configuration keys"

    # ========================================================================
    # FINALIZE RESULT
    # ========================================================================
    $result.HasErrors = $result.Errors.Count -gt 0
    $result.HasWarnings = $result.Warnings.Count -gt 0

    return $result
}

function Invoke-ConfigValidation {
    <#
    .SYNOPSIS
    Validates configuration and prompts user for confirmation if errors found.

    .DESCRIPTION
    Calls Test-Config to validate configuration, displays results, and prompts
    user to continue if errors are found (unless -Force is specified).

    Throws exception if user chooses not to continue.

    .PARAMETER Config
    Configuration hashtable from Get-Config.

    .PARAMETER Force
    Skip confirmation prompts (for automation).

    .EXAMPLE
    $config = Get-Config
    Invoke-ConfigValidation -Config $config
    # Prompts user if errors found

    .EXAMPLE
    Invoke-ConfigValidation -Config $config -Force
    # No prompts, only displays validation results
    #>
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [switch]$Force
    )

    Write-Host "`n--- Configuration Validation ---" -ForegroundColor Cyan

    # Run validation
    $result = Test-Config -Config $Config

    # Display errors
    if ($result.HasErrors) {
        Write-Host "`n[ERRORS] Configuration issues found:" -ForegroundColor Red
        foreach ($err in $result.Errors) {
            Write-Host "  [X] $err" -ForegroundColor Red
        }
    }

    # Display warnings
    if ($result.HasWarnings) {
        Write-Host "`n[WARNINGS] Review recommended:" -ForegroundColor Yellow
        foreach ($warn in $result.Warnings) {
            Write-Host "  [!] $warn" -ForegroundColor Yellow
        }
    }

    # Display info
    if ($result.Info.Count -gt 0) {
        Write-Host "`n[INFO]" -ForegroundColor Cyan
        foreach ($info in $result.Info) {
            Write-Host "  [i] $info" -ForegroundColor Cyan
        }
    }

    # Summary
    Write-Host ""
    if (-not $result.HasErrors -and -not $result.HasWarnings) {
        Write-Host "[OK] Configuration is valid!" -ForegroundColor Green
    } else {
        $status = ""
        if ($result.HasErrors) { $status += "$($result.Errors.Count) errors" }
        if ($result.HasWarnings) {
            if ($status) { $status += ", " }
            $status += "$($result.Warnings.Count) warnings"
        }
        Write-Host "VALIDATION: $status found" -ForegroundColor $(if ($result.HasErrors) { "Red" } else { "Yellow" })
    }

    # Prompt user if errors found (unless -Force)
    if ($result.HasErrors -and -not $Force) {
        Write-Host ""
        $continue = Read-Host "Configuration has ERRORS! Continue anyway? [y/N]"
        if ($continue -ne 'y' -and $continue -ne 'Y') {
            throw "Configuration validation failed. Fix errors or use -Force parameter to override."
        }
        Write-Host "[WARNING] Proceeding despite configuration errors (user override)" -ForegroundColor Yellow
    }

    Write-Host ""
    return $result
}

Export-ModuleMember -Function Get-Config, Get-ConfigPath, Get-ConfigValue, Show-ConfigSummary, Test-Config, Invoke-ConfigValidation
