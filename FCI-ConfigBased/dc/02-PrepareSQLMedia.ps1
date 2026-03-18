<#
.SYNOPSIS
    Prepares SQL Server installation media on Domain Controller.

.DESCRIPTION
    Creates network share for SQL Server installation media accessible from cluster nodes.
    Works for both FCI and AG deployments.

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - Run on Domain Controller
    - SQL Server ISO media available
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

# Determine which config to use (deployment or migration)
# Read config - uses ROOT config.ini (DC scripts should use common settings)
Write-Host "[INFO] Reading root config..." -ForegroundColor Cyan
$Config = Get-Config

$DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"
$SQLMediaPath = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLMediaPath"
$SQLVersion = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLVersion"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Media Preparation on Domain Controller" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "This script prepares SQL Server installation media for network distribution"
Write-Host "Run this on: $DCName"
Write-Host "SQL Version: SQL Server $SQLVersion"
Write-Host "Network share: $SQLMediaPath"
Write-Host ""

$confirm = Read-Host "Are you on the Domain Controller $DCName? (Y/N)"
if ($confirm -ne "Y" -and $confirm -ne "y") {
    Write-Host "Please run this script on $DCName" -ForegroundColor Yellow
    exit 0
}

$localPath = "C:\SQLMedia\$SQLVersion"
$shareName = "SQLMedia"

Write-Host ""
Write-Host "Step 1: Creating local directory structure"
New-Item -ItemType Directory -Path $localPath -Force | Out-Null
New-Item -ItemType Directory -Path "$localPath\CU" -Force | Out-Null
Write-Host "  Created: $localPath" -ForegroundColor Green
Write-Host "  Created: $localPath\CU" -ForegroundColor Green

Write-Host ""
Write-Host "Step 2: Copy SQL Server $SQLVersion ISO contents" -ForegroundColor Yellow
Write-Host ""
Write-Host "  INSTRUCTIONS:"
Write-Host "  1. Mount the SQL Server $SQLVersion ISO file"
Write-Host "  2. Copy ALL contents to: $localPath"
Write-Host "  3. If you have a CU ISO, copy to: $localPath\CU"
Write-Host ""
Read-Host "Press Enter when copy is complete"

if (-not (Test-Path "$localPath\setup.exe")) {
    Write-Host ""
    Write-Host "ERROR: setup.exe not found in $localPath" -ForegroundColor Red
    Write-Host "Please copy SQL Server media files first." -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "  SQL Server media found!" -ForegroundColor Green

$cuSetup = Get-ChildItem -Path "$localPath\CU" -Filter "*.exe" -ErrorAction SilentlyContinue
if ($cuSetup) {
    Write-Host "  CU file found: $($cuSetup.Name)" -ForegroundColor Green
} else {
    Write-Host "  No CU file found in $localPath\CU (optional)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Step 3: Creating network share"

$existingShare = Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue
if ($existingShare) {
    Write-Host "  Share already exists: \\$DCName\$shareName" -ForegroundColor Yellow
} else {
    New-SmbShare -Name $shareName -Path "C:\SQLMedia" -FullAccess "Everyone"
    Write-Host "  Share created: \\$DCName\$shareName" -ForegroundColor Green
}

Write-Host ""
Write-Host "Step 4: Setting NTFS permissions"
$acl = Get-Acl "C:\SQLMedia"
$existingRule = $acl.Access | Where-Object { $_.IdentityReference -eq "Everyone" -and $_.FileSystemRights -eq "Read" }
if (-not $existingRule) {
    $permission = "Everyone", "Read", "ContainerInherit,ObjectInherit", "None", "Allow"
    $accessRule = New-Object System.Security.AccessControl.FileSystemAccessRule $permission
    $acl.SetAccessRule($accessRule)
    Set-Acl "C:\SQLMedia" $acl
    Write-Host "  Permissions set for Everyone (Read)" -ForegroundColor Green
} else {
    Write-Host "  Permissions already configured" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "SQL Media setup complete!" -ForegroundColor Green
Write-Host ""
Write-Host "Network paths:"
Write-Host "  Base media: \\$DCName\$shareName\$SQLVersion"
Write-Host "  CU media:   \\$DCName\$shareName\$SQLVersion\CU"
Write-Host ""
Write-Host "Config.ini settings:"
Write-Host "  InstallMediaPath = $SQLMediaPath"
Write-Host "  CUMediaPath = (see config)" -ForegroundColor Cyan
Write-Host ""
Write-Host "SQL cluster nodes can now access the media for installation." -ForegroundColor Green
Write-Host ""
Write-Host "[NEXT STEP]:" -ForegroundColor Yellow
Write-Host "  .\Run-NextStep.ps1" -ForegroundColor White
Write-Host "  OR manually: .\dc\03-CreateWitnessShare.ps1" -ForegroundColor Gray
Write-Host ""
