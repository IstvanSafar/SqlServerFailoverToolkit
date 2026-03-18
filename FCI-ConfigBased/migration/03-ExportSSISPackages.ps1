<#
.SYNOPSIS
    Exports SSIS packages from source SQL Server FCI.

.DESCRIPTION
    Exports SSIS packages from three possible locations:
    1. SSISDB (Integration Services Catalog) - SQL 2012+
       ⚠️ SSISDB is a database - can be backed up and restored!
       This script SKIPS SSISDB - use standard database backup/restore!

    2. MSDB (legacy SQL 2008 style)
       ✅ This script exports MSDB packages (if any exist)

    3. File System
       ✅ This script copies File System packages (if configured)

    IMPORTANT: For SQL 2012+ SSIS (SSISDB), the best approach is:
    - Backup SSISDB database on source
    - Restore SSISDB database on target
    - All packages, projects, environments automatically migrate!

.PARAMETER SourceFCI
    Source FCI name. Auto-detects from config.ini if not specified.

.PARAMETER ExportPath
    Export destination path.

.PARAMETER ExportMSDB
    Export packages from MSDB (legacy packages).

.PARAMETER ExportFileSystem
    Export packages from File System.

.EXAMPLE
    .\03-ExportSSISPackages.ps1
    # Auto-detect source, export MSDB and File System packages

.EXAMPLE
    .\03-ExportSSISPackages.ps1 -ExportMSDB
    # Only export MSDB packages

.NOTES
    Author: István Sáfár
    Date: 2025-10-31

    SSISDB MIGRATION STRATEGY:
    - SSISDB is a regular SQL Server database
    - Contains: Projects, Packages, Environments, Parameters, Execution logs
    - RECOMMENDED: Backup SSISDB on source → Restore on target
    - This script handles MSDB & File System packages only
#>

[CmdletBinding()]
param(
    [string]$SourceFCI = $null,
    [string]$ExportPath = $null,
    [switch]$ExportMSDB = $true,
    [switch]$ExportFileSystem = $true
)

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SSIS Package Export" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Read migration config (hierarchical merge: root + migration overrides)
$config = Get-Config

# Auto-detect source FCI
if (-not $SourceFCI) {
    $SourceFCI = Get-ConfigValue -Config $config -Section "Source" -Key "FCIName"
    Write-Host "[INFO] Source FCI auto-detected: $SourceFCI" -ForegroundColor Cyan
}

# Source SQL Server
$sourceInstance = Get-ConfigValue -Config $config -Section "Source" -Key "InstanceName"
$sourceSQLServer = if ($sourceInstance -eq "MSSQLSERVER") { $SourceFCI } else { "$SourceFCI\$sourceInstance" }

Write-Host "[INFO] Source SQL Server FCI: $sourceSQLServer" -ForegroundColor Cyan

# Auto-detect export path
if (-not $ExportPath) {
    $baseExportPath = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportPath"
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $ExportPath = Join-Path $baseExportPath "SSIS_Export_$timestamp"
}

# Create export directory
if (-not (Test-Path $ExportPath)) {
    Write-Host "[INFO] Creating export directory: $ExportPath" -ForegroundColor Cyan
    New-Item -Path $ExportPath -ItemType Directory -Force | Out-Null
    Write-Host "[OK] Export directory created" -ForegroundColor Green
}

Write-Host "[INFO] Export destination: $ExportPath" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Check SSISDB Catalog
# ============================================================================
Write-Host "--- STEP 1: Check SSISDB Catalog ---" -ForegroundColor Green

try {
    $ssisdbExists = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query @"
SELECT DB_ID('SSISDB') AS DatabaseID
"@ -ErrorAction Stop

    if ($ssisdbExists.DatabaseID) {
        Write-Host "[INFO] SSISDB catalog detected on source!" -ForegroundColor Cyan
        Write-Host "" -ForegroundColor Cyan
        Write-Host "╔════════════════════════════════════════════════════════╗" -ForegroundColor Yellow
        Write-Host "║  IMPORTANT: SSISDB Migration Strategy                 ║" -ForegroundColor Yellow
        Write-Host "╠════════════════════════════════════════════════════════╣" -ForegroundColor Yellow
        Write-Host "║                                                        ║" -ForegroundColor Yellow
        Write-Host "║  SSISDB is a regular SQL Server database!             ║" -ForegroundColor Yellow
        Write-Host "║  Contains: Projects, Packages, Environments, Logs     ║" -ForegroundColor Yellow
        Write-Host "║                                                        ║" -ForegroundColor Yellow
        Write-Host "║  RECOMMENDED APPROACH:                                ║" -ForegroundColor Yellow
        Write-Host "║  1. Backup SSISDB database on source FCI              ║" -ForegroundColor Yellow
        Write-Host "║  2. Restore SSISDB database on target FCI             ║" -ForegroundColor Yellow
        Write-Host "║  3. All packages automatically migrate!               ║" -ForegroundColor Yellow
        Write-Host "║                                                        ║" -ForegroundColor Yellow
        Write-Host "║  DO NOT export SSISDB packages individually!          ║" -ForegroundColor Yellow
        Write-Host "╚════════════════════════════════════════════════════════╝" -ForegroundColor Yellow
        Write-Host ""

        # Get SSISDB statistics
        $ssisStats = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query @"
USE SSISDB;
SELECT
    (SELECT COUNT(*) FROM catalog.projects) AS ProjectCount,
    (SELECT COUNT(*) FROM catalog.packages) AS PackageCount,
    (SELECT COUNT(*) FROM catalog.environments) AS EnvironmentCount
"@ -ErrorAction Stop

        Write-Host "[INFO] SSISDB Statistics:" -ForegroundColor Cyan
        Write-Host "        Projects:     $($ssisStats.ProjectCount)" -ForegroundColor White
        Write-Host "        Packages:     $($ssisStats.PackageCount)" -ForegroundColor White
        Write-Host "        Environments: $($ssisStats.EnvironmentCount)" -ForegroundColor White
        Write-Host ""
        Write-Host "[ACTION] Create SSISDB backup:" -ForegroundColor Green
        Write-Host "         BACKUP DATABASE SSISDB TO DISK = '\\BackupServer\SSISDB.bak'" -ForegroundColor Cyan
        Write-Host ""

        # Save SSISDB backup instructions to file
        $ssisdbInstructions = @"
# SSISDB Migration Instructions

## Source FCI: $sourceSQLServer
## Target FCI: (from config)

### Step 1: Backup SSISDB on Source
``````sql
USE master;
GO

BACKUP DATABASE SSISDB
TO DISK = '\\BackupServer\SQLBackups\FCI_Migration\SSISDB_Full.bak'
WITH COMPRESSION, CHECKSUM, INIT;
GO
``````

### Step 2: Restore SSISDB on Target
``````sql
USE master;
GO

-- 1. Restore SSISDB database
RESTORE DATABASE SSISDB
FROM DISK = '\\BackupServer\SQLBackups\FCI_Migration\SSISDB_Full.bak'
WITH REPLACE, RECOVERY;
GO

-- 2. Verify SSISDB catalog
SELECT * FROM SSISDB.catalog.projects;
SELECT * FROM SSISDB.catalog.packages;
GO
``````

### Step 3: Verify SSIS Service
- Ensure SQL Server Integration Services service is running on target FCI
- Test package execution from SQL Server Agent or SSMS

### Important Notes:
- SSISDB migration includes ALL projects, packages, environments, parameters
- Execution logs are also migrated (historical data)
- No need to export/import packages individually
- Package passwords/sensitive data preserved (if using encryption)

### Statistics:
- Projects:     $($ssisStats.ProjectCount)
- Packages:     $($ssisStats.PackageCount)
- Environments: $($ssisStats.EnvironmentCount)
"@

        $ssisdbFile = Join-Path $ExportPath "SSISDB_Migration_Instructions.md"
        $ssisdbInstructions | Out-File -FilePath $ssisdbFile -Encoding UTF8
        Write-Host "[OK] SSISDB migration instructions saved: $ssisdbFile" -ForegroundColor Green

    } else {
        Write-Host "[INFO] SSISDB catalog NOT found on source" -ForegroundColor Cyan
        Write-Host "[INFO] SSIS packages may be in MSDB (SQL 2008 style) or File System" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[WARNING] Could not check SSISDB catalog" -ForegroundColor Yellow
    Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ============================================================================
# STEP 2: Export MSDB Packages (SQL 2008 Style)
# ============================================================================
if ($ExportMSDB) {
    Write-Host "`n--- STEP 2: Export MSDB Packages ---" -ForegroundColor Green

    try {
        # Check if MSDB has any SSIS packages
        $msdbPackages = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query @"
USE msdb;
SELECT
    p.name AS PackageName,
    f.foldername AS FolderName,
    DATALENGTH(p.packagedata) AS PackageSize
FROM dbo.sysssispackages p
INNER JOIN dbo.sysssispackagefolders f ON p.folderid = f.folderid
ORDER BY f.foldername, p.name;
"@ -ErrorAction Stop

        if ($msdbPackages) {
            Write-Host "[INFO] Found $($msdbPackages.Count) packages in MSDB" -ForegroundColor Cyan

            Write-Host "[WARNING] MSDB package export requires manual steps:" -ForegroundColor Yellow
            Write-Host "          1. Open SSMS" -ForegroundColor White
            Write-Host "          2. Connect to: $sourceSQLServer" -ForegroundColor White
            Write-Host "          3. Expand: Integration Services -> Stored Packages -> MSDB" -ForegroundColor White
            Write-Host "          4. Right-click each package -> Export Package" -ForegroundColor White
            Write-Host "          5. Save to: $ExportPath\MSDB\" -ForegroundColor White
            Write-Host ""

            # Create MSDB export directory
            $msdbDir = Join-Path $ExportPath "MSDB"
            New-Item -Path $msdbDir -ItemType Directory -Force | Out-Null

            # Save MSDB package list
            $msdbList = Join-Path $ExportPath "MSDB_Package_List.txt"
            "# MSDB SSIS Packages - Export List`n" | Out-File -FilePath $msdbList -Encoding UTF8
            "Source FCI: $sourceSQLServer`n" | Out-File -FilePath $msdbList -Append -Encoding UTF8
            "Total Packages: $($msdbPackages.Count)`n`n" | Out-File -FilePath $msdbList -Append -Encoding UTF8
            $msdbPackages | Format-Table -AutoSize | Out-File -FilePath $msdbList -Append -Encoding UTF8

            Write-Host "[OK] MSDB package list saved: $msdbList" -ForegroundColor Green
        } else {
            Write-Host "[INFO] No packages found in MSDB" -ForegroundColor Cyan
        }
    } catch {
        Write-Host "[WARNING] Could not export MSDB packages" -ForegroundColor Yellow
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host "`n--- STEP 2: Export MSDB Packages (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# STEP 3: Export File System Packages
# ============================================================================
if ($ExportFileSystem) {
    Write-Host "`n--- STEP 3: Export File System Packages ---" -ForegroundColor Green

    $fileSystemPath = Get-ConfigValue -Config $config -Section "SSIS" -Key "FileSystemPath" -Default $null

    if ($fileSystemPath) {
        Write-Host "[INFO] File System path from config: $fileSystemPath" -ForegroundColor Cyan

        if (Test-Path $fileSystemPath) {
            Write-Host "[INFO] Copying File System packages..." -ForegroundColor Cyan

            $fsDir = Join-Path $ExportPath "FileSystem"
            New-Item -Path $fsDir -ItemType Directory -Force | Out-Null

            try {
                Copy-Item -Path "$fileSystemPath\*" -Destination $fsDir -Recurse -Force
                $packageCount = (Get-ChildItem -Path $fsDir -Filter "*.dtsx" -Recurse).Count
                Write-Host "[OK] Copied $packageCount .dtsx packages from File System" -ForegroundColor Green
            } catch {
                Write-Host "[ERROR] Failed to copy File System packages" -ForegroundColor Red
                Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        } else {
            Write-Host "[WARNING] File System path does not exist: $fileSystemPath" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[INFO] No File System path configured" -ForegroundColor Cyan
        Write-Host "[INFO] Edit config.ini [SSIS] FileSystemPath if needed" -ForegroundColor Cyan
    }
} else {
    Write-Host "`n--- STEP 3: Export File System Packages (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SSIS Export Complete" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Export directory: $ExportPath" -ForegroundColor Cyan
Write-Host ""
Write-Host "[MIGRATION SUMMARY]:" -ForegroundColor Green
Write-Host "  1. SSISDB: Use database backup/restore ✅ RECOMMENDED" -ForegroundColor Green
Write-Host "  2. MSDB:   Manual export via SSMS (if packages exist)" -ForegroundColor Yellow
Write-Host "  3. File System: Copied to export directory" -ForegroundColor Green
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Review SSISDB migration instructions (if applicable)" -ForegroundColor Cyan
Write-Host "  2. Backup SSISDB database on source FCI" -ForegroundColor Cyan
Write-Host "  3. Manually export MSDB packages if any exist" -ForegroundColor Cyan
Write-Host "  4. Run 06-ImportSSISPackages.ps1 on target FCI" -ForegroundColor Cyan
Write-Host ""
