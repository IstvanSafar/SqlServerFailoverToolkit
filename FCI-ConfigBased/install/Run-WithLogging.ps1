<#
.SYNOPSIS
    Wrapper script to run any script with automatic logging and screenshot capture.

.DESCRIPTION
    This script runs another PowerShell script while:
    - Capturing ALL output (including Read-Host prompts and user input) using Start-Transcript
    - Taking screenshots at key moments (start, end, errors)
    - Creating timestamped log files

    CRITICAL: This does NOT modify the original scripts!
    It just wraps them for logging/screenshot purposes.

.PARAMETER ScriptPath
    Path to the script to run (e.g., .\03-InstallFailoverClustering.ps1)

.PARAMETER LogFolder
    Folder for logs and screenshots. Default: .\Logs\<timestamp>

.PARAMETER TakeScreenshots
    Enable screenshot capture. Default: $true

.PARAMETER ScriptArgs
    Additional arguments to pass to the target script (captured automatically)

.EXAMPLE
    .\Run-WithLogging.ps1 .\03-InstallFailoverClustering.ps1

.EXAMPLE
    .\Run-WithLogging.ps1 .\04-InitializeSharedStorage.ps1 -TakeScreenshots $false

.EXAMPLE
    .\Run-WithLogging.ps1 .\07-InstallFCI.ps1 -Phase CreateFCI -WhatIf

.NOTES
    Author: István Sáfár
    Date: 2026-01-06

    Output Structure:
    Logs\
      └── 20260106_143022_03-InstallFailoverClustering\
          ├── transcript.log          (Full session log with input/output)
          ├── screenshot_start.png    (Screenshot at start)
          ├── screenshot_end.png      (Screenshot at end)
          └── screenshot_error.png    (Screenshot if error occurs)
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true, Position=0)]
    [string]$ScriptPath,

    [string]$LogFolder = $null,

    [bool]$TakeScreenshots = $true,

    [Parameter(ValueFromRemainingArguments=$true)]
    [string[]]$ScriptArgs
)

# ===========================================================================
# SCREENSHOT FUNCTION (Windows .NET API - no external dependencies!)
# ===========================================================================
function Take-Screenshot {
    param(
        [string]$FilePath
    )

    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing

        $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = New-Object System.Drawing.Bitmap($screen.Width, $screen.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)

        $bitmap.Save($FilePath, [System.Drawing.Imaging.ImageFormat]::Png)

        $graphics.Dispose()
        $bitmap.Dispose()

        Write-Host "[SCREENSHOT] Saved: $FilePath" -ForegroundColor Cyan
    } catch {
        Write-Host "[WARNING] Screenshot failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# ===========================================================================
# SETUP
# ===========================================================================
$ErrorActionPreference = "Continue"  # Don't stop on errors, we want to log them!

# Resolve script path
$ScriptPath = Resolve-Path $ScriptPath -ErrorAction Stop
$ScriptName = Split-Path $ScriptPath -Leaf
$ScriptBaseName = [System.IO.Path]::GetFileNameWithoutExtension($ScriptName)

# Create log folder
if (-not $LogFolder) {
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $LogFolder = Join-Path $PSScriptRoot "Logs\$timestamp`_$ScriptBaseName"
}

if (-not (Test-Path $LogFolder)) {
    New-Item -Path $LogFolder -ItemType Directory -Force | Out-Null
}

$transcriptPath = Join-Path $LogFolder "transcript.log"
$screenshotStart = Join-Path $LogFolder "screenshot_start.png"
$screenshotEnd = Join-Path $LogFolder "screenshot_end.png"
$screenshotError = Join-Path $LogFolder "screenshot_error.png"

# ===========================================================================
# BANNER
# ===========================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Run With Logging" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[SCRIPT]  $ScriptName" -ForegroundColor White
Write-Host "[LOG]     $transcriptPath" -ForegroundColor White
Write-Host "[FOLDER]  $LogFolder" -ForegroundColor White
Write-Host ""

# ===========================================================================
# START TRANSCRIPT (Captures ALL output, including Read-Host!)
# ===========================================================================
Start-Transcript -Path $transcriptPath -Force

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  LOGGING STARTED: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Take start screenshot
if ($TakeScreenshots) {
    Take-Screenshot -FilePath $screenshotStart
}

# ===========================================================================
# RUN THE SCRIPT
# ===========================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host "  RUNNING SCRIPT: $ScriptName" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host ""

try {
    # Run the script in the CURRENT scope (so Read-Host works!)
    # Use Invoke-Expression to properly pass named parameters
    if ($ScriptArgs -and $ScriptArgs.Count -gt 0) {
        $argsString = $ScriptArgs -join ' '
        Invoke-Expression "& `"$ScriptPath`" $argsString"
    } else {
        & $ScriptPath
    }

    $exitCode = $LASTEXITCODE

    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  SCRIPT COMPLETED SUCCESSFULLY" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    # Take end screenshot
    if ($TakeScreenshots) {
        Take-Screenshot -FilePath $screenshotEnd
    }

} catch {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  SCRIPT FAILED WITH ERROR" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[STACK] $($_.ScriptStackTrace)" -ForegroundColor Yellow
    Write-Host ""

    # Take error screenshot
    if ($TakeScreenshots) {
        Take-Screenshot -FilePath $screenshotError
    }

    $exitCode = 1
}

# ===========================================================================
# STOP TRANSCRIPT
# ===========================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  LOGGING ENDED: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Stop-Transcript

# ===========================================================================
# SUMMARY
# ===========================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  LOG FILES SAVED" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "[TRANSCRIPT] $transcriptPath" -ForegroundColor White

if ($TakeScreenshots) {
    if (Test-Path $screenshotStart) {
        Write-Host "[SCREENSHOT] $screenshotStart" -ForegroundColor White
    }
    if (Test-Path $screenshotEnd) {
        Write-Host "[SCREENSHOT] $screenshotEnd" -ForegroundColor White
    }
    if (Test-Path $screenshotError) {
        Write-Host "[SCREENSHOT] $screenshotError" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "[INFO] Open folder: $LogFolder" -ForegroundColor Cyan
Write-Host ""

# Return exit code from original script
exit $exitCode
