<#
.SYNOPSIS
    Simple GUI editor for config.ini using Out-GridView.

.DESCRIPTION
    Provides a grid-based interface to edit configuration values:
    - Load config.ini into grid view
    - Edit values in grid
    - Validate changes
    - Save back to config.ini
    - Supports both root config and migration config

.PARAMETER ConfigPath
    Optional path to config file. Auto-detects by default.

.EXAMPLE
    .\Edit-Config.ps1
    # Edit root config.ini

.EXAMPLE
    .\Edit-Config.ps1 -ConfigPath "..\migration\config.ini"
    # Edit migration config

.NOTES
    Author: Istvan Safar
    Date: 2025-10-21
    Requires: PowerShell with Out-GridView support (Windows only)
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
Write-Host "  Configuration Editor (Grid View)" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Check if Out-GridView is available (Windows only)
try {
    Get-Command Out-GridView -ErrorAction Stop | Out-Null
} catch {
    Write-Host "[ERROR] Out-GridView not available on this system" -ForegroundColor Red
    Write-Host "[INFO] Out-GridView requires Windows PowerShell Desktop" -ForegroundColor Yellow
    Write-Host "[INFO] Use notepad or text editor to edit config.ini manually" -ForegroundColor Yellow
    exit 1
}

# Load configuration
try {
    Write-Host "[INFO] Loading configuration..." -ForegroundColor Cyan

    # Use hierarchical config merge unless explicit path provided
    $config = if ($ConfigPath) {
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

# Convert config hashtable to grid-friendly array
function Convert-ConfigToGrid {
    param([hashtable]$Config)

    $gridData = @()

    foreach ($section in $Config.Keys | Sort-Object) {
        foreach ($key in $Config[$section].Keys | Sort-Object) {
            $value = $Config[$section][$key]

            $gridData += [PSCustomObject]@{
                Section = $section
                Key = $key
                Value = $value
                OriginalValue = $value
            }
        }
    }

    return $gridData
}

# Convert grid data back to config hashtable
function Convert-GridToConfig {
    param([array]$GridData)

    $newConfig = @{}

    foreach ($row in $GridData) {
        if (-not $newConfig.ContainsKey($row.Section)) {
            $newConfig[$row.Section] = @{}
        }

        $newConfig[$row.Section][$row.Key] = $row.Value
    }

    return $newConfig
}

# Save config hashtable to INI file
function Save-ConfigToFile {
    param(
        [hashtable]$Config,
        [string]$FilePath
    )

    $lines = @()

    foreach ($section in $Config.Keys | Sort-Object) {
        $lines += "[$section]"

        foreach ($key in $Config[$section].Keys | Sort-Object) {
            $value = $Config[$section][$key]
            $lines += "$key=$value"
        }

        $lines += ""
    }

    $lines | Out-File -FilePath $FilePath -Encoding UTF8
}

# Convert to grid data
Write-Host "[INFO] Preparing grid view..." -ForegroundColor Cyan
$gridData = Convert-ConfigToGrid -Config $config

Write-Host "[OK] Grid view ready with $($gridData.Count) configuration entries" -ForegroundColor Green
Write-Host ""
Write-Host "===========================================" -ForegroundColor Yellow
Write-Host "  INSTRUCTIONS:" -ForegroundColor Yellow
Write-Host "===========================================" -ForegroundColor Yellow
Write-Host "1. Grid window will open" -ForegroundColor White
Write-Host "2. Double-click any 'Value' cell to edit" -ForegroundColor White
Write-Host "3. Press Enter to confirm edit" -ForegroundColor White
Write-Host "4. Close window when done editing" -ForegroundColor White
Write-Host "" -ForegroundColor White
Write-Host "NOTE: All rows will be saved automatically!" -ForegroundColor Cyan
Write-Host "      (You do NOT need to select rows)" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "Opening grid editor..." -ForegroundColor Cyan
Start-Sleep -Milliseconds 500

# Show grid editor (wait for window to close, auto-save all changes)
# Note: Out-GridView -Wait doesn't return data, so we use a workaround
# Create a temporary variable to store grid data with editable values
$global:GridDataEditable = $gridData | ForEach-Object {
    [PSCustomObject]@{
        Section = $_.Section
        Key = $_.Key
        Value = $_.Value
        OriginalValue = $_.OriginalValue
    }
}

# Show grid (edits happen in-place on $global:GridDataEditable)
$global:GridDataEditable | Out-GridView -Title "Config Editor - Edit 'Value' column, then close window to save" -Wait

# Use the edited data (changes are in $global:GridDataEditable)
$editedData = $global:GridDataEditable
Remove-Variable -Name GridDataEditable -Scope Global

# Check if data still exists (user didn't crash the window)
if (-not $editedData) {
    Write-Host ""
    Write-Host "[ERROR] Grid editor error - no data returned" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "[INFO] Processing changes..." -ForegroundColor Cyan

# Detect changes
$changes = @()
foreach ($row in $editedData) {
    if ($row.Value -ne $row.OriginalValue) {
        $changes += [PSCustomObject]@{
            Section = $row.Section
            Key = $row.Key
            OldValue = $row.OriginalValue
            NewValue = $row.Value
        }
    }
}

if ($changes.Count -eq 0) {
    Write-Host "[INFO] No changes detected" -ForegroundColor Yellow
    exit 0
}

# Show changes
Write-Host ""
Write-Host "Changes detected:" -ForegroundColor Yellow
Write-Host ""
foreach ($change in $changes) {
    Write-Host "  [$($change.Section)].$($change.Key)" -ForegroundColor Cyan
    Write-Host "    Old: $($change.OldValue)" -ForegroundColor Red
    Write-Host "    New: $($change.NewValue)" -ForegroundColor Green
}
Write-Host ""

# Confirm save
$confirm = Read-Host "Save these changes to config file? [y/N]"
if ($confirm -ne 'y' -and $confirm -ne 'Y') {
    Write-Host "[INFO] Changes discarded by user" -ForegroundColor Yellow
    exit 0
}

# Convert back to config hashtable
$newConfig = Convert-GridToConfig -GridData $editedData

# Validate new config
Write-Host ""
Write-Host "[INFO] Validating new configuration..." -ForegroundColor Cyan
$validationResult = Test-Config -Config $newConfig

if ($validationResult.HasErrors) {
    Write-Host ""
    Write-Host "[WARNING] Validation found ERRORS in new configuration:" -ForegroundColor Red
    foreach ($err in $validationResult.Errors) {
        Write-Host "  [X] $err" -ForegroundColor Red
    }
    Write-Host ""

    $saveAnyway = Read-Host "Save anyway (not recommended)? [y/N]"
    if ($saveAnyway -ne 'y' -and $saveAnyway -ne 'Y') {
        Write-Host "[INFO] Changes NOT saved due to validation errors" -ForegroundColor Yellow
        exit 1
    }
}

if ($validationResult.HasWarnings) {
    Write-Host ""
    Write-Host "[WARNING] Validation found warnings:" -ForegroundColor Yellow
    foreach ($warn in $validationResult.Warnings) {
        Write-Host "  [!] $warn" -ForegroundColor Yellow
    }
}

# Backup original config
$backupPath = "$configFilePath.backup.$(Get-Date -Format 'yyyyMMdd_HHmmss')"
Write-Host ""
Write-Host "[INFO] Creating backup: $backupPath" -ForegroundColor Cyan
Copy-Item -Path $configFilePath -Destination $backupPath -Force
Write-Host "[OK] Backup created" -ForegroundColor Green

# Save new config
Write-Host "[INFO] Saving new configuration..." -ForegroundColor Cyan
try {
    Save-ConfigToFile -Config $newConfig -FilePath $configFilePath
    Write-Host "[OK] Configuration saved successfully!" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to save configuration" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] Restoring from backup..." -ForegroundColor Yellow
    Copy-Item -Path $backupPath -Destination $configFilePath -Force
    Write-Host "[OK] Original configuration restored" -ForegroundColor Green
    exit 1
}

Write-Host ""
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Configuration Updated Successfully!" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Updated file: $configFilePath" -ForegroundColor Cyan
Write-Host "[INFO] Backup saved: $backupPath" -ForegroundColor Cyan
Write-Host "[INFO] Changes: $($changes.Count) values modified" -ForegroundColor Cyan
Write-Host ""

# Optionally run full validation
$runValidation = Read-Host "Run full validation on updated config? [Y/n]"
if ($runValidation -ne 'n' -and $runValidation -ne 'N') {
    Write-Host ""
    & "$ScriptDir\Validate-Config.ps1" -ConfigPath $ConfigPath
}

exit 0
