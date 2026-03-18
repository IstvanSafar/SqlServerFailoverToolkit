<#
.SYNOPSIS
    Installs SQL Server Integration Services (SSIS) as a standalone component

.DESCRIPTION
    SSIS is NOT a cluster-aware service and must be installed separately on each node.
    This script installs SSIS as a standalone service that connects to the SSISDB catalog
    hosted in the SQL Server FCI.

    IMPORTANT: Run this script on BOTH nodes after FCI installation is complete.

.EXAMPLE
    # On Node1 or Node2 - Script auto-detects if SSISDB exists
    .\08-InstallSSIS.ps1

    # The script will:
    # - Install SSIS service on current node
    # - Check if SSISDB catalog exists in FCI
    # - If NOT exists: prompt to create it (first node)
    # - If exists: skip creation (second node)

.NOTES
    Author: István Sáfár
    Date: 2026-01-11

    SSIS Architecture in FCI:
    - SSIS Service: Runs independently on each node (NOT cluster-aware)
    - SSISDB Catalog: Stored in FCI Database Engine (cluster-aware, HA)
    - Packages: Stored in SSISDB (automatically available on both nodes after failover)

    Prerequisites:
    - SQL Server FCI must be installed and online
    - SQL Server installation media accessible
    - Run as Domain Administrator
#>

[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

# Import config
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server Integration Services (SSIS) Installation" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] SSIS is NOT cluster-aware - installs as standalone service" -ForegroundColor Yellow
Write-Host "[INFO] SSISDB catalog is stored in the FCI (cluster-aware)" -ForegroundColor Yellow
Write-Host ""

# Read configuration
$sqlMediaPath = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLMediaPath"
$fciName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$instanceName = Get-ConfigValue -Config $Config -Section "FCI" -Key "InstanceName"
$currentNode = $env:COMPUTERNAME

Write-Host "[CONFIG] Current Node: $currentNode" -ForegroundColor Cyan
Write-Host "[CONFIG] FCI Name: $fciName" -ForegroundColor Cyan
Write-Host "[CONFIG] Instance: $instanceName" -ForegroundColor Cyan
Write-Host "[CONFIG] SQL Media: $sqlMediaPath" -ForegroundColor Cyan
Write-Host ""

# Validate SQL media
if (-not (Test-Path "$sqlMediaPath\setup.exe")) {
    Write-Host "[ERROR] SQL Server setup.exe not found at: $sqlMediaPath" -ForegroundColor Red
    Write-Host "Please verify SQLMediaPath in config.ini" -ForegroundColor Yellow
    exit 1
}

Write-Host "[OK] SQL Server media found" -ForegroundColor Green
Write-Host ""

# ============================================================================
# Check if SSIS is already installed
# ============================================================================
Write-Host "[INFO] Checking if SSIS is already installed on this node..." -ForegroundColor Cyan

$ssisServiceName = "MsDtsServer150"  # SQL Server 2019
$ssisService = Get-Service -Name $ssisServiceName -ErrorAction SilentlyContinue

if ($ssisService) {
    Write-Host "[WARNING] SSIS service already exists on this node!" -ForegroundColor Yellow
    Write-Host "[INFO] Service Name: $ssisServiceName" -ForegroundColor Gray
    Write-Host "[INFO] Status: $($ssisService.Status)" -ForegroundColor Gray
    Write-Host ""

    $reinstall = Read-Host "Reinstall SSIS? [y/N]"
    if ($reinstall -ne 'y' -and $reinstall -ne 'Y') {
        Write-Host "[INFO] Installation cancelled" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host ""

# ============================================================================
# Build SSIS setup command
# ============================================================================
Write-Host "[INFO] Preparing SSIS standalone installation..." -ForegroundColor Cyan
Write-Host ""

# SSIS standalone installation (NOT FCI!)
# IMPORTANT: SSIS is NOT instance-aware in SQL 2016+ (one service per machine)
$setupArgs = @(
    "/QS"
    "/ACTION=Install"
    "/FEATURES=IS"  # Integration Services only
    # NO /INSTANCENAME - SSIS is machine-level, not instance-level!
    "/IACCEPTSQLSERVERLICENSETERMS"
    "/ISSVCSTARTUPTYPE=Automatic"
)

# Display setup command
Write-Host "[COMMAND] SQL Server SSIS setup command:" -ForegroundColor Yellow
Write-Host "setup.exe \" -ForegroundColor Gray
foreach ($arg in $setupArgs) {
    Write-Host "  $arg \" -ForegroundColor Gray
}
Write-Host ""

# ============================================================================
# Execute SSIS installation
# ============================================================================
Write-Host "[INFO] Installing SSIS (this may take 5-10 minutes)..." -ForegroundColor Yellow
Write-Host ""

$process = Start-Process -FilePath "$sqlMediaPath\setup.exe" -ArgumentList $setupArgs -Wait -PassThru
$exitCode = $process.ExitCode

if ($exitCode -eq 0) {
    Write-Host ""
    Write-Host "[SUCCESS] SSIS installed successfully on $currentNode!" -ForegroundColor Green
    Write-Host ""

    # Verify service
    $ssisService = Get-Service -Name $ssisServiceName -ErrorAction SilentlyContinue
    if ($ssisService) {
        Write-Host "[OK] SSIS service detected: $ssisServiceName" -ForegroundColor Green
        Write-Host "[INFO] Service Status: $($ssisService.Status)" -ForegroundColor Cyan

        if ($ssisService.Status -ne 'Running') {
            Write-Host "[INFO] Starting SSIS service..." -ForegroundColor Cyan
            Start-Service -Name $ssisServiceName
            Write-Host "[OK] SSIS service started" -ForegroundColor Green
        }
    }
    Write-Host ""

} elseif ($exitCode -eq 3010) {
    Write-Host ""
    Write-Host "[SUCCESS] SSIS installed (reboot required)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[ACTION REQUIRED] Reboot this server before using SSIS" -ForegroundColor Yellow
    Write-Host ""

} else {
    Write-Host ""
    Write-Host "[ERROR] SSIS installation failed with exit code: $exitCode" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Check setup logs: C:\Program Files\Microsoft SQL Server\*\Setup Bootstrap\Log\Summary.txt" -ForegroundColor White
    Write-Host "  2. Verify SQL Server installation media is correct version" -ForegroundColor White
    Write-Host "  3. Ensure no other SQL setup is running" -ForegroundColor White
    Write-Host ""
    exit $exitCode
}

# ============================================================================
# Check if SSISDB Catalog exists in FCI (Auto-detect)
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Checking SSISDB Catalog in FCI" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Connecting to FCI: $fciName" -ForegroundColor Cyan

$ssisdbExists = $false

try {
    # Check if SSISDB database exists
    $checkQuery = "SELECT COUNT(*) as DbCount FROM sys.databases WHERE name = 'SSISDB'"
    $result = Invoke-Sqlcmd -ServerInstance $fciName -Query $checkQuery -QueryTimeout 30 -ErrorAction Stop

    if ($result.DbCount -gt 0) {
        $ssisdbExists = $true
        Write-Host "[OK] SSISDB catalog already exists in FCI" -ForegroundColor Green
        Write-Host "[INFO] This is likely Node2 (SSISDB was created on Node1)" -ForegroundColor Cyan
        Write-Host ""
    } else {
        Write-Host "[INFO] SSISDB catalog does NOT exist yet" -ForegroundColor Yellow
        Write-Host "[INFO] This is likely Node1 (first installation)" -ForegroundColor Cyan
        Write-Host ""
    }

} catch {
    Write-Host "[WARNING] Cannot connect to FCI: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "[INFO] FCI may not be online yet, or permissions issue" -ForegroundColor Gray
    Write-Host ""

    $ssisdbExists = $false
}

# ============================================================================
# SSISDB Catalog Creation (Manual via SSMS Only)
# ============================================================================
if (-not $ssisdbExists) {
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  SSISDB Catalog Creation Required" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] SSISDB catalog does not exist in the FCI" -ForegroundColor Yellow
    Write-Host "[INFO] This is likely Node1 (first SSIS installation)" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[IMPORTANT] SSISDB catalog MUST be created via SSMS:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  1. Open SQL Server Management Studio (SSMS)" -ForegroundColor White
    Write-Host "  2. Connect to: $fciName" -ForegroundColor White
    Write-Host "  3. Expand Object Explorer" -ForegroundColor White
    Write-Host "  4. Right-click 'Integration Services Catalogs'" -ForegroundColor White
    Write-Host "  5. Select 'Create Catalog...'" -ForegroundColor White
    Write-Host "  6. Check 'Enable CLR Integration'" -ForegroundColor White
    Write-Host "  7. Enter a strong password (8+ chars, mixed case, numbers, special chars)" -ForegroundColor White
    Write-Host "  8. Click OK" -ForegroundColor White
    Write-Host ""
    Write-Host "[WHY SSMS?] The catalog.create_catalog stored procedure is NOT available" -ForegroundColor Gray
    Write-Host "            via SQL Server command-line installation. SSMS provides the" -ForegroundColor Gray
    Write-Host "            built-in GUI wizard for SSISDB creation." -ForegroundColor Gray
    Write-Host ""
    Write-Host "[AFTER CREATION] Re-run this script on Node2 (it will auto-detect SSISDB exists)" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# Next Steps
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  SSIS Installation Complete on $currentNode" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""

Write-Host "1. Install SSIS on the OTHER node (if not done yet):" -ForegroundColor Cyan
Write-Host "   .\08-InstallSSIS.ps1" -ForegroundColor White
Write-Host "   (Script will auto-detect SSISDB already exists)" -ForegroundColor Gray
Write-Host ""

Write-Host "2. Verify SSIS service on both nodes:" -ForegroundColor Cyan
Write-Host "   Get-Service MsDtsServer150" -ForegroundColor White
Write-Host ""

Write-Host "3. Deploy SSIS packages to SSISDB catalog (via SSMS or SSIS tools)" -ForegroundColor Cyan
Write-Host ""

Write-Host "4. Test package execution on both nodes" -ForegroundColor Cyan
Write-Host ""

Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
