<#
.SYNOPSIS
    Validates SQLAlwaysOn-ConfigBased configuration file.

.DESCRIPTION
    Standalone configuration validator that checks for:
    - Missing required sections and values
    - Invalid IP address formats
    - Duplicate IP addresses
    - SQL Edition compatibility (Enterprise required for AG)
    - Empty or placeholder passwords
    - Best practice violations
    - Network connectivity (ping tests)

.EXAMPLE
    .\Validate-Config.ps1
    # Validates root config.ini

.EXAMPLE
    .\Validate-Config.ps1 -ConfigPath "..\migration\config.ini"
    # Validates migration config

.NOTES
    Author: Istvan Safar
    Date: 2025-10-21
    Uses: ConfigHelper.psm1 Test-Config function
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
Write-Host "  Configuration Validator" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Load configuration
try {
    # Use hierarchical config merge unless explicit path provided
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

# Run comprehensive validation using Test-Config
$result = Test-Config -Config $Config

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
