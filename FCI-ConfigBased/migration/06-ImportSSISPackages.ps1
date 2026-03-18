<#
.SYNOPSIS
    Imports SSIS packages to target SQL Server FCI.

.DESCRIPTION
    Imports SSIS packages from export created by 03-ExportSSISPackages.ps1:
    1. SSISDB - Restore database (contains all projects/packages)
    2. MSDB - Import legacy packages (manual via SSMS)
    3. File System - Copy package files to target path

.PARAMETER TargetFCI
    Target FCI name. Auto-detects from config.ini if not specified.

.PARAMETER ExportPath
    Path to exported SSIS packages.

.PARAMETER RestoreSSISDB
    Restore SSISDB database (if backup file provided).

.PARAMETER SSISDBBackupPath
    Path to SSISDB backup file.

.PARAMETER ImportFileSystem
    Import File System packages.

.EXAMPLE
    .\06-ImportSSISPackages.ps1 -RestoreSSISDB -SSISDBBackupPath "\\BackupServer\SSISDB.bak"
    # Restore SSISDB database

.EXAMPLE
    .\06-ImportSSISPackages.ps1 -ImportFileSystem
    # Import File System packages only

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - 03-ExportSSISPackages.ps1 completed
    - Target FCI accessible
    - SQL Server Integration Services installed on target
#>

[CmdletBinding()]
param(
    [string]$TargetFCI = $null,
    [string]$ExportPath = $null,
    [switch]$RestoreSSISDB,
    [string]$SSISDBBackupPath = $null,
    [switch]$ImportFileSystem = $true
)

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SSIS Package Import" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Read migration config
# Read migration config (hierarchical merge: root + migration overrides)
$config = Get-Config

# Auto-detect target FCI
if (-not $TargetFCI) {
    $TargetFCI = Get-ConfigValue -Config $config -Section "Target" -Key "FCIName"
    Write-Host "[INFO] Target FCI auto-detected: $TargetFCI" -ForegroundColor Cyan
}

# Target SQL Server
$targetInstance = Get-ConfigValue -Config $config -Section "Target" -Key "InstanceName"
$targetSQLServer = if ($targetInstance -eq "MSSQLSERVER") { $TargetFCI } else { "$TargetFCI\$targetInstance" }

Write-Host "[INFO] Target SQL Server FCI: $targetSQLServer" -ForegroundColor Cyan

# Auto-detect export path
if (-not $ExportPath -and -not $RestoreSSISDB) {
    $baseExportPath = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportPath"
    $latestExport = Get-ChildItem -Path $baseExportPath -Directory -Filter "SSIS_Export_*" |
        Sort-Object Name -Descending |
        Select-Object -First 1

    if ($latestExport) {
        $ExportPath = $latestExport.FullName
        Write-Host "[OK] Using latest SSIS export: $ExportPath" -ForegroundColor Green
    }
}

# ============================================================================
# STEP 1: Restore SSISDB Database
# ============================================================================
if ($RestoreSSISDB) {
    Write-Host "`n--- STEP 1: Restore SSISDB Database ---" -ForegroundColor Green

    if (-not $SSISDBBackupPath) {
        Write-Host "[ERROR] -SSISDBBackupPath parameter required for SSISDB restore!" -ForegroundColor Red
        Write-Host "[INFO] Example: -SSISDBBackupPath '\\BackupServer\SSISDB.bak'" -ForegroundColor Yellow
        exit 1
    }

    if (-not (Test-Path $SSISDBBackupPath)) {
        Write-Host "[ERROR] SSISDB backup file not found: $SSISDBBackupPath" -ForegroundColor Red
        exit 1
    }

    Write-Host "[INFO] Restoring SSISDB from: $SSISDBBackupPath" -ForegroundColor Cyan

    try {
        # Check if SSISDB already exists
        $ssisdbExists = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT DB_ID('SSISDB') AS DatabaseID" -ErrorAction Stop

        if ($ssisdbExists.DatabaseID) {
            Write-Host "[WARNING] SSISDB database already exists on target!" -ForegroundColor Yellow
            $overwrite = Read-Host "Overwrite existing SSISDB? (Y/N)"
            if ($overwrite -ne "Y" -and $overwrite -ne "y") {
                Write-Host "[INFO] SSISDB restore cancelled by user" -ForegroundColor Yellow
                exit 0
            }
        }

        # Restore SSISDB
        Write-Host "[INFO] Restoring SSISDB database..." -ForegroundColor Cyan
        $restoreQuery = @"
USE master;
GO

RESTORE DATABASE SSISDB
FROM DISK = N'$SSISDBBackupPath'
WITH REPLACE, RECOVERY;
GO
"@

        Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $restoreQuery -QueryTimeout 3600 -ErrorAction Stop
        Write-Host "[OK] SSISDB database restored successfully!" -ForegroundColor Green

        # Verify SSISDB catalog
        $ssisStats = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
USE SSISDB;
SELECT
    (SELECT COUNT(*) FROM catalog.projects) AS ProjectCount,
    (SELECT COUNT(*) FROM catalog.packages) AS PackageCount,
    (SELECT COUNT(*) FROM catalog.environments) AS EnvironmentCount;
"@ -ErrorAction Stop

        Write-Host "[INFO] SSISDB Statistics after restore:" -ForegroundColor Cyan
        Write-Host "        Projects:     $($ssisStats.ProjectCount)" -ForegroundColor White
        Write-Host "        Packages:     $($ssisStats.PackageCount)" -ForegroundColor White
        Write-Host "        Environments: $($ssisStats.EnvironmentCount)" -ForegroundColor White

    } catch {
        Write-Host "[ERROR] SSISDB restore failed!" -ForegroundColor Red
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
        exit 1
    }
} else {
    Write-Host "`n--- STEP 1: Restore SSISDB Database (SKIPPED) ---" -ForegroundColor Yellow
    Write-Host "[INFO] Use -RestoreSSISDB -SSISDBBackupPath '...' to restore" -ForegroundColor Cyan
}

# ============================================================================
# STEP 2: Import MSDB Packages (Manual)
# ============================================================================
Write-Host "`n--- STEP 2: Import MSDB Packages ---" -ForegroundColor Green

if ($ExportPath) {
    $msdbList = Join-Path $ExportPath "MSDB_Package_List.txt"
    if (Test-Path $msdbList) {
        Write-Host "[INFO] MSDB package list found: $msdbList" -ForegroundColor Cyan
        Write-Host "[WARNING] MSDB package import requires manual steps:" -ForegroundColor Yellow
        Write-Host "          1. Open SSMS" -ForegroundColor White
        Write-Host "          2. Connect to: $targetSQLServer" -ForegroundColor White
        Write-Host "          3. Expand: Integration Services -> Stored Packages -> MSDB" -ForegroundColor White
        Write-Host "          4. Right-click MSDB folder -> Import Package" -ForegroundColor White
        Write-Host "          5. Select packages from: $ExportPath\MSDB\" -ForegroundColor White
        Write-Host ""
    } else {
        Write-Host "[INFO] No MSDB packages to import" -ForegroundColor Cyan
    }
} else {
    Write-Host "[INFO] Export path not specified, skipping MSDB import" -ForegroundColor Cyan
}

# ============================================================================
# STEP 3: Import File System Packages
# ============================================================================
if ($ImportFileSystem -and $ExportPath) {
    Write-Host "`n--- STEP 3: Import File System Packages ---" -ForegroundColor Green

    $fsSource = Join-Path $ExportPath "FileSystem"
    if (Test-Path $fsSource) {
        $targetFileSystemPath = Get-ConfigValue -Config $config -Section "SSIS" -Key "TargetFileSystemPath" -Default $null

        if ($targetFileSystemPath) {
            Write-Host "[INFO] Copying File System packages..." -ForegroundColor Cyan
            Write-Host "[INFO] Source: $fsSource" -ForegroundColor Cyan
            Write-Host "[INFO] Target: $targetFileSystemPath" -ForegroundColor Cyan

            if (-not (Test-Path $targetFileSystemPath)) {
                New-Item -Path $targetFileSystemPath -ItemType Directory -Force | Out-Null
                Write-Host "[OK] Created target directory" -ForegroundColor Green
            }

            try {
                Copy-Item -Path "$fsSource\*" -Destination $targetFileSystemPath -Recurse -Force
                $packageCount = (Get-ChildItem -Path $targetFileSystemPath -Filter "*.dtsx" -Recurse).Count
                Write-Host "[OK] Copied $packageCount .dtsx packages to File System" -ForegroundColor Green
            } catch {
                Write-Host "[ERROR] Failed to copy File System packages" -ForegroundColor Red
                Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        } else {
            Write-Host "[WARNING] Target File System path not configured in config.ini" -ForegroundColor Yellow
            Write-Host "[INFO] Edit [SSIS] TargetFileSystemPath if needed" -ForegroundColor Cyan
        }
    } else {
        Write-Host "[INFO] No File System packages found in export" -ForegroundColor Cyan
    }
} else {
    Write-Host "`n--- STEP 3: Import File System Packages (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# STEP 4: Validation
# ============================================================================
Write-Host "`n--- STEP 4: Validation ---" -ForegroundColor Green

# Check SSIS service
Write-Host "[INFO] Verifying SQL Server Integration Services..." -ForegroundColor Cyan
try {
    $ssisService = Get-Service -Name "MsDtsServer*" -ComputerName $TargetFCI -ErrorAction SilentlyContinue
    if ($ssisService) {
        if ($ssisService.Status -eq 'Running') {
            Write-Host "[OK] SSIS service is running" -ForegroundColor Green
        } else {
            Write-Host "[WARNING] SSIS service is not running!" -ForegroundColor Yellow
            Write-Host "[ACTION] Start service: Start-Service $($ssisService.Name)" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[WARNING] SSIS service not found on target" -ForegroundColor Yellow
        Write-Host "[INFO] Ensure SQL Server Integration Services is installed" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[WARNING] Could not check SSIS service status" -ForegroundColor Yellow
}

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SSIS Import Complete" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Target FCI: $targetSQLServer" -ForegroundColor Cyan
Write-Host ""
Write-Host "[COMPLETED STEPS]:" -ForegroundColor Green
if ($RestoreSSISDB) { Write-Host "  ✓ SSISDB database restored" -ForegroundColor Green } else { Write-Host "  - SSISDB restore skipped" -ForegroundColor Yellow }
Write-Host "  ⚠ MSDB packages (manual import via SSMS)" -ForegroundColor Yellow
if ($ImportFileSystem) { Write-Host "  ✓ File System packages copied" -ForegroundColor Green } else { Write-Host "  - File System packages skipped" -ForegroundColor Yellow }
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Manually import MSDB packages if any exist (via SSMS)" -ForegroundColor Cyan
Write-Host "  2. Test SSIS package execution from SQL Server Agent" -ForegroundColor Cyan
Write-Host "  3. Verify SSIS connections and configurations" -ForegroundColor Cyan
Write-Host "  4. Update SQL Agent jobs that run SSIS packages" -ForegroundColor Cyan
Write-Host ""
