<#
.SYNOPSIS
    Configures SQL Server performance settings from config.ini

.DESCRIPTION
    Sets the following SQL Server configurations based on config.ini:
    - Max Server Memory
    - Max Degree of Parallelism (MAXDOP)
    - Cost Threshold for Parallelism
    - Backup Compression Default

.EXAMPLE
    .\11-ConfigureSQLPerformance.ps1

.NOTES
    Author: István Sáfár
    Date: 2026-01-16
    Run on: Any cluster node (connects to FCI)
#>

$ErrorActionPreference = "Stop"

# Load config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server Performance Configuration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config

# Get FCI name
$FCIName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
Write-Host "[INFO] FCI Name: $FCIName" -ForegroundColor Cyan

# Get performance settings from config
$MaxServerMemoryMB = Get-ConfigValue -Config $Config -Section "Performance" -Key "MaxServerMemoryMB" -Default "0"
$MaxDOP = Get-ConfigValue -Config $Config -Section "Performance" -Key "MaxDOP" -Default "0"
$CostThreshold = Get-ConfigValue -Config $Config -Section "Performance" -Key "CostThresholdForParallelism" -Default "50"
$BackupCompression = Get-ConfigValue -Config $Config -Section "Performance" -Key "BackupCompressionDefault" -Default "1"

Write-Host "[CONFIG] Settings from config.ini:" -ForegroundColor Cyan
Write-Host "  Max Server Memory (MB): $MaxServerMemoryMB" -ForegroundColor White
Write-Host "  Max DOP:                $MaxDOP" -ForegroundColor White
Write-Host "  Cost Threshold:         $CostThreshold" -ForegroundColor White
Write-Host "  Backup Compression:     $BackupCompression" -ForegroundColor White
Write-Host ""

# Build SQL script
$sqlScript = @"
-- SQL Server Performance Configuration
-- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')

PRINT 'Current settings:'
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;

-- Show current values
SELECT name, value, value_in_use, description
FROM sys.configurations
WHERE name IN ('max server memory (MB)', 'max degree of parallelism', 'cost threshold for parallelism', 'backup compression default');

PRINT '';
PRINT 'Applying new settings...';

-- Max Server Memory
EXEC sp_configure 'max server memory (MB)', $MaxServerMemoryMB;
PRINT 'Max Server Memory set to $MaxServerMemoryMB MB';

-- Max Degree of Parallelism
EXEC sp_configure 'max degree of parallelism', $MaxDOP;
PRINT 'Max DOP set to $MaxDOP';

-- Cost Threshold for Parallelism
EXEC sp_configure 'cost threshold for parallelism', $CostThreshold;
PRINT 'Cost Threshold set to $CostThreshold';

-- Backup Compression Default
EXEC sp_configure 'backup compression default', $BackupCompression;
PRINT 'Backup Compression Default set to $BackupCompression';

-- Apply changes
RECONFIGURE;

PRINT '';
PRINT 'New settings applied:'
SELECT name, value, value_in_use, description
FROM sys.configurations
WHERE name IN ('max server memory (MB)', 'max degree of parallelism', 'cost threshold for parallelism', 'backup compression default');

PRINT '';
PRINT 'Configuration complete!';
"@

Write-Host "[INFO] Connecting to $FCIName..." -ForegroundColor Cyan
Write-Host ""

# Execute SQL
try {
    $result = sqlcmd -S $FCIName -E -Q $sqlScript

    if ($LASTEXITCODE -eq 0) {
        Write-Host $result
        Write-Host ""
        Write-Host "============================================================" -ForegroundColor Green
        Write-Host "  SQL Server Performance Settings Applied Successfully!" -ForegroundColor Green
        Write-Host "============================================================" -ForegroundColor Green
    } else {
        throw "sqlcmd returned exit code $LASTEXITCODE"
    }
} catch {
    Write-Host "[ERROR] Failed to apply settings: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[MANUAL FIX] Run this in SSMS on $FCIName`:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "EXEC sp_configure 'show advanced options', 1;" -ForegroundColor Gray
    Write-Host "RECONFIGURE;" -ForegroundColor Gray
    Write-Host "EXEC sp_configure 'max server memory (MB)', $MaxServerMemoryMB;" -ForegroundColor Gray
    Write-Host "EXEC sp_configure 'max degree of parallelism', $MaxDOP;" -ForegroundColor Gray
    Write-Host "EXEC sp_configure 'cost threshold for parallelism', $CostThreshold;" -ForegroundColor Gray
    Write-Host "EXEC sp_configure 'backup compression default', $BackupCompression;" -ForegroundColor Gray
    Write-Host "RECONFIGURE;" -ForegroundColor Gray
    exit 1
}

Write-Host ""
Write-Host "[VERIFY] Run sp_Blitz again to confirm settings are correct." -ForegroundColor Cyan
Write-Host ""
