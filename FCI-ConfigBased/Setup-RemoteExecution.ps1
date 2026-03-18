<#
.SYNOPSIS
    Sets up remote execution prerequisites on all cluster nodes

.DESCRIPTION
    Prepares target nodes for remote script execution:
    - Enables PSRemoting
    - Creates shared deployment folder
    - Copies all scripts and configs to shared location
    - Verifies connectivity

.EXAMPLE
    .\Setup-RemoteExecution.ps1

.NOTES
    Run this ONCE before using Run-NextStep.ps1 remote execution
    Must run as Domain Admin
#>

$ErrorActionPreference = "Stop"
$ScriptRoot = $PSScriptRoot

Import-Module "$ScriptRoot\ConfigHelper.psm1" -Force
$Config = Get-Config

$Node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
$Node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"
$DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"
$DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"

$AllNodes = @($DCName, $Node1, $Node2)

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  Remote Execution Setup" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "This script will:" -ForegroundColor White
Write-Host "  1. Enable PSRemoting on all nodes" -ForegroundColor Gray
Write-Host "  2. Create shared deployment folder" -ForegroundColor Gray
Write-Host "  3. Copy scripts and configs" -ForegroundColor Gray
Write-Host "  4. Verify connectivity" -ForegroundColor Gray
Write-Host ""
Write-Host "Target Nodes:" -ForegroundColor White
$AllNodes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Gray }
Write-Host ""

$continue = Read-Host "Continue? (Y/N)"
if ($continue -ne "Y" -and $continue -ne "y") {
    Write-Host "[INFO] Setup cancelled" -ForegroundColor Yellow
    exit 0
}

# ============================================================================
# Step 1: Enable PSRemoting on all nodes
# ============================================================================
Write-Host ""
Write-Host "[STEP 1] Enable PSRemoting" -ForegroundColor Cyan
Write-Host ""

foreach ($node in $AllNodes) {
    Write-Host "  Testing $node..." -ForegroundColor Gray -NoNewline

    try {
        $result = Test-WSMan -ComputerName $node -ErrorAction Stop
        Write-Host " [OK] PSRemoting already enabled" -ForegroundColor Green
    } catch {
        Write-Host " [WARN] PSRemoting not enabled" -ForegroundColor Yellow

        try {
            Write-Host "    Enabling PSRemoting on $node..." -ForegroundColor Gray
            Invoke-Command -ComputerName $node -ScriptBlock {
                Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
            } -ErrorAction Stop
            Write-Host "    [OK] PSRemoting enabled" -ForegroundColor Green
        } catch {
            Write-Host "    [ERROR] Failed to enable PSRemoting: $_" -ForegroundColor Red
            Write-Host "    [INFO] Manually enable on $node with: Enable-PSRemoting -Force" -ForegroundColor Yellow
        }
    }
}

# ============================================================================
# Step 2: Create shared deployment folder on DC
# ============================================================================
Write-Host ""
Write-Host "[STEP 2] Create shared deployment folder" -ForegroundColor Cyan
Write-Host ""

$shareName = "FCIDeployment"
$sharePath = "C:\FCIDeployment"
$shareUNC = "\\$DCName\$shareName"

Write-Host "  Share: $shareUNC" -ForegroundColor Gray

Invoke-Command -ComputerName $DCName -ScriptBlock {
    param($sharePath, $shareName, $domainName)

    # Create folder
    if (-not (Test-Path $sharePath)) {
        New-Item -Path $sharePath -ItemType Directory -Force | Out-Null
        Write-Host "    [OK] Created folder: $sharePath" -ForegroundColor Green
    } else {
        Write-Host "    [INFO] Folder already exists: $sharePath" -ForegroundColor Gray
    }

    # Create share
    $existingShare = Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue
    if (-not $existingShare) {
        New-SmbShare -Name $shareName -Path $sharePath -FullAccess "Everyone" | Out-Null
        Write-Host "    [OK] Created share: $shareName" -ForegroundColor Green
    } else {
        Write-Host "    [INFO] Share already exists: $shareName" -ForegroundColor Gray
    }

    # Set permissions (Everyone = domain users)
    Grant-SmbShareAccess -Name $shareName -AccountName "Everyone" -AccessRight Full -Force | Out-Null
    Write-Host "    [OK] Permissions set" -ForegroundColor Green

} -ArgumentList $sharePath, $shareName, $DomainName

# ============================================================================
# Step 3: Copy all scripts and configs
# ============================================================================
Write-Host ""
Write-Host "[STEP 3] Copy scripts and configs to shared folder" -ForegroundColor Cyan
Write-Host ""

Write-Host "  Copying files..." -ForegroundColor Gray

# Copy entire project structure
$itemsToCopy = @(
    "config.ini",
    "ConfigHelper.psm1",
    "Run-NextStep.ps1",
    "dc",
    "install",
    "migration",
    "utils"
)

$copied = 0
$failed = 0

foreach ($item in $itemsToCopy) {
    $sourcePath = Join-Path $ScriptRoot $item
    $destPath = Join-Path $shareUNC $item

    try {
        if (Test-Path $sourcePath) {
            Copy-Item -Path $sourcePath -Destination $destPath -Recurse -Force -ErrorAction Stop
            $copied++
        }
    } catch {
        Write-Host "    [ERROR] Failed to copy $item : $_" -ForegroundColor Red
        $failed++
    }
}

Write-Host "    [OK] Copied $copied items" -ForegroundColor Green
if ($failed -gt 0) {
    Write-Host "    [WARN] Failed to copy $failed items" -ForegroundColor Yellow
}

# ============================================================================
# Step 4: Verify connectivity from all nodes
# ============================================================================
Write-Host ""
Write-Host "[STEP 4] Verify connectivity" -ForegroundColor Cyan
Write-Host ""

foreach ($node in $AllNodes) {
    Write-Host "  Testing from $node..." -ForegroundColor Gray -NoNewline

    try {
        $canAccess = Invoke-Command -ComputerName $node -ScriptBlock {
            param($shareUNC)
            Test-Path $shareUNC
        } -ArgumentList $shareUNC

        if ($canAccess) {
            Write-Host " [OK] Can access $shareUNC" -ForegroundColor Green
        } else {
            Write-Host " [ERROR] Cannot access $shareUNC" -ForegroundColor Red
        }
    } catch {
        Write-Host " [ERROR] Connection failed: $_" -ForegroundColor Red
    }
}

# ============================================================================
# Summary
# ============================================================================
Write-Host ""
Write-Host "================================================================" -ForegroundColor Green
Write-Host "  Remote Execution Setup Complete" -ForegroundColor Green
Write-Host "================================================================" -ForegroundColor Green
Write-Host ""
Write-Host "Shared Deployment Folder: $shareUNC" -ForegroundColor White
Write-Host ""
Write-Host "NEXT STEPS:" -ForegroundColor Cyan
Write-Host "  1. Update config.ini:" -ForegroundColor White
Write-Host "     [Environment]" -ForegroundColor Gray
Write-Host "     EnableRemoteExecution=Yes" -ForegroundColor Gray
Write-Host "     DeploymentShare=$shareUNC" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Run deployment from ANY node:" -ForegroundColor White
Write-Host "     cd $shareUNC" -ForegroundColor Gray
Write-Host "     .\Run-NextStep.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "  3. Scripts will execute remotely as needed" -ForegroundColor White
Write-Host ""
