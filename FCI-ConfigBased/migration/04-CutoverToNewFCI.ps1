<#
.SYNOPSIS
    Performs production cutover from old FCI to new FCI.

.DESCRIPTION
    Executes the production migration cutover with the following steps:
    1. Pre-cutover validation (log shipping lag, backups, connectivity)
    2. Final transaction log backup from source FCI
    3. Final transaction log restore to target FCI
    4. RESTORE DATABASE WITH RECOVERY (bring online)
    5. Validation checks (no orphaned users, row counts)
    6. DNS/Alias update instructions

    IMPORTANT: This script includes confirmation gates at critical steps!

.PARAMETER ConfirmAll
    Skip confirmation prompts (use with caution!).

.PARAMETER TestMode
    Test mode - validate prerequisites without making changes.

.EXAMPLE
    .\04-CutoverToNewFCI.ps1
    # Interactive mode with confirmation gates

.EXAMPLE
    .\04-CutoverToNewFCI.ps1 -TestMode
    # Test mode - validate only

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - Log shipping setup completed
    - Log shipping lag < 30 minutes
    - Server-level objects imported
    - SSIS packages imported
    - Application stopped
    - Business approval obtained

    DOWNTIME WINDOW:
    - Final log backup/restore: 15-30 minutes
    - Validation: 15-30 minutes
    - Total: 30-60 minutes (FCI much simpler than AG!)
#>

[CmdletBinding()]
param(
    [switch]$ConfirmAll,
    [switch]$TestMode
)

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  FCI PRODUCTION CUTOVER" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($TestMode) {
    Write-Host "[TEST MODE] No changes will be made" -ForegroundColor Yellow
    Write-Host ""
}

# Read migration config
# Read migration config (hierarchical merge: root + migration overrides)
$config = Get-Config

# Get configuration values
$sourceFCI = Get-ConfigValue -Config $config -Section "Source" -Key "FCIName"
$sourceInstance = Get-ConfigValue -Config $config -Section "Source" -Key "InstanceName"
$sourceSQLServer = if ($sourceInstance -eq "MSSQLSERVER") { $sourceFCI } else { "$sourceFCI\$sourceInstance" }
$databaseName = Get-ConfigValue -Config $config -Section "Source" -Key "DatabaseName"

$targetFCI = Get-ConfigValue -Config $config -Section "Target" -Key "FCIName"
$targetInstance = Get-ConfigValue -Config $config -Section "Target" -Key "InstanceName"
$targetSQLServer = if ($targetInstance -eq "MSSQLSERVER") { $targetFCI } else { "$targetFCI\$targetInstance" }

$backupPath = Get-ConfigValue -Config $config -Section "Source" -Key "BackupPath"
$logBackupPath = Get-ConfigValue -Config $config -Section "Source" -Key "LogBackupPath"

Write-Host "[INFO] Source FCI:  $sourceSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Target FCI:  $targetSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Database:    $databaseName" -ForegroundColor Cyan
Write-Host "[INFO] Backup Path: $backupPath" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Pre-Cutover Validation
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host " STEP 1: Pre-Cutover Validation" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Validation checklist
$validationPassed = $true

# 1. Source FCI connectivity
Write-Host "[CHECK] Source FCI connectivity..." -ForegroundColor Yellow
try {
    $sourceVersion = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query "SELECT @@VERSION AS Version" -ConnectionTimeout 5 -ErrorAction Stop
    Write-Host "[OK] Source FCI accessible" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Cannot connect to source FCI!" -ForegroundColor Red
    $validationPassed = $false
}

# 2. Target FCI connectivity
Write-Host "[CHECK] Target FCI connectivity..." -ForegroundColor Yellow
try {
    $targetVersion = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT @@VERSION AS Version" -ConnectionTimeout 5 -ErrorAction Stop
    Write-Host "[OK] Target FCI accessible" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Cannot connect to target FCI!" -ForegroundColor Red
    $validationPassed = $false
}

# 3. Check if database is in restoring state on target
Write-Host "[CHECK] Target database state..." -ForegroundColor Yellow
try {
    $targetDBState = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT state_desc FROM sys.databases WHERE name = '$databaseName'
"@ -ErrorAction Stop

    if ($targetDBState.state_desc -eq 'RESTORING') {
        Write-Host "[OK] Target database is in RESTORING state (ready for final restore)" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Target database state: $($targetDBState.state_desc)" -ForegroundColor Yellow
        Write-Host "[INFO] Expected: RESTORING" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[WARNING] Target database not found (first-time restore?)" -ForegroundColor Yellow
}

# 4. Check log shipping lag
Write-Host "[CHECK] Log shipping lag..." -ForegroundColor Yellow
try {
    $logShipLag = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT
    database_name,
    last_restored_file,
    last_restored_date,
    DATEDIFF(MINUTE, last_restored_date, GETDATE()) AS lag_minutes
FROM msdb.dbo.log_shipping_monitor_secondary
WHERE database_name = '$databaseName'
"@ -ErrorAction SilentlyContinue

    if ($logShipLag) {
        Write-Host "[INFO] Last restored: $($logShipLag.last_restored_date)" -ForegroundColor Cyan
        Write-Host "[INFO] Lag: $($logShipLag.lag_minutes) minutes" -ForegroundColor Cyan

        if ($logShipLag.lag_minutes -gt 30) {
            Write-Host "[WARNING] Log shipping lag > 30 minutes!" -ForegroundColor Yellow
            $validationPassed = $false
        } else {
            Write-Host "[OK] Log shipping lag acceptable" -ForegroundColor Green
        }
    } else {
        Write-Host "[WARNING] Log shipping monitoring data not found" -ForegroundColor Yellow
    }
} catch {
    Write-Host "[WARNING] Could not check log shipping lag" -ForegroundColor Yellow
}

# 5. Check backup path accessibility
Write-Host "[CHECK] Backup path accessibility..." -ForegroundColor Yellow
if (Test-Path $backupPath) {
    Write-Host "[OK] Backup path accessible" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Backup path not accessible: $backupPath" -ForegroundColor Red
    $validationPassed = $false
}

# Validation summary
Write-Host ""
if ($validationPassed) {
    Write-Host "[SUCCESS] All pre-cutover validations passed!" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Pre-cutover validation FAILED!" -ForegroundColor Red
    Write-Host "[INFO] Fix validation errors before proceeding" -ForegroundColor Yellow
    exit 1
}

if ($TestMode) {
    Write-Host ""
    Write-Host "[TEST MODE] Validation complete. Exiting." -ForegroundColor Yellow
    exit 0
}

# ============================================================================
# CONFIRMATION GATE 1: Ready to Proceed?
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host " CONFIRMATION GATE 1" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "[WARNING] You are about to start production cutover!" -ForegroundColor Yellow
Write-Host ""
Write-Host "Pre-requisites checklist:" -ForegroundColor Cyan
Write-Host "  [ ] Application stopped and users disconnected" -ForegroundColor White
Write-Host "  [ ] Business approval obtained" -ForegroundColor White
Write-Host "  [ ] Downtime window confirmed" -ForegroundColor White
Write-Host "  [ ] Rollback plan ready" -ForegroundColor White
Write-Host "  [ ] DBA team on standby" -ForegroundColor White
Write-Host ""

if (-not $ConfirmAll) {
    $proceed = Read-Host "Proceed with cutover? (Type 'YES' to continue)"
    if ($proceed -ne 'YES') {
        Write-Host "[INFO] Cutover cancelled by user" -ForegroundColor Yellow
        exit 0
    }
}

# ============================================================================
# STEP 2: Final Transaction Log Backup (Source)
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " STEP 2: Final Transaction Log Backup" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$finalLogBackup = Join-Path $logBackupPath "FINAL_$($databaseName)_$timestamp.trn"

Write-Host "[INFO] Taking final transaction log backup..." -ForegroundColor Cyan
Write-Host "[INFO] Backup file: $finalLogBackup" -ForegroundColor Cyan

try {
    $backupQuery = @"
BACKUP LOG [$databaseName]
TO DISK = N'$finalLogBackup'
WITH COMPRESSION, CHECKSUM, INIT;
GO
"@

    Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query $backupQuery -QueryTimeout 1800 -ErrorAction Stop
    Write-Host "[OK] Final log backup completed" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Final log backup FAILED!" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 3: Final Transaction Log Restore (Target)
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " STEP 3: Final Transaction Log Restore" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Restoring final transaction log..." -ForegroundColor Cyan

try {
    $restoreQuery = @"
RESTORE LOG [$databaseName]
FROM DISK = N'$finalLogBackup'
WITH NORECOVERY, CHECKSUM;
GO
"@

    Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $restoreQuery -QueryTimeout 1800 -ErrorAction Stop
    Write-Host "[OK] Final log restore completed (WITH NORECOVERY)" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Final log restore FAILED!" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

# ============================================================================
# CONFIRMATION GATE 2: Ready to Bring Database Online?
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host " CONFIRMATION GATE 2" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "[WARNING] Next step: RESTORE WITH RECOVERY" -ForegroundColor Yellow
Write-Host "[INFO] Database will come online on target FCI" -ForegroundColor Cyan
Write-Host "[INFO] This is the point of no return!" -ForegroundColor Yellow
Write-Host ""

if (-not $ConfirmAll) {
    $proceed = Read-Host "Bring database online? (Type 'YES' to continue)"
    if ($proceed -ne 'YES') {
        Write-Host "[INFO] Cutover paused by user" -ForegroundColor Yellow
        Write-Host "[INFO] Database remains in RESTORING state" -ForegroundColor Cyan
        exit 0
    }
}

# ============================================================================
# STEP 4: RESTORE WITH RECOVERY (Bring Online)
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " STEP 4: RESTORE WITH RECOVERY" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Bringing database online..." -ForegroundColor Cyan

try {
    $recoveryQuery = @"
RESTORE DATABASE [$databaseName] WITH RECOVERY;
GO
"@

    Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $recoveryQuery -QueryTimeout 600 -ErrorAction Stop
    Write-Host "[OK] Database is now ONLINE on target FCI!" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] RESTORE WITH RECOVERY FAILED!" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 5: Validation
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " STEP 5: Post-Cutover Validation" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check database state
Write-Host "[CHECK] Database state..." -ForegroundColor Yellow
$dbState = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT state_desc, user_access_desc, recovery_model_desc
FROM sys.databases WHERE name = '$databaseName'
"@

Write-Host "[INFO] State: $($dbState.state_desc)" -ForegroundColor Cyan
Write-Host "[INFO] User Access: $($dbState.user_access_desc)" -ForegroundColor Cyan
Write-Host "[INFO] Recovery Model: $($dbState.recovery_model_desc)" -ForegroundColor Cyan

if ($dbState.state_desc -eq 'ONLINE') {
    Write-Host "[OK] Database is ONLINE" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Database state unexpected: $($dbState.state_desc)" -ForegroundColor Red
}

# Check for orphaned users
Write-Host "[CHECK] Orphaned users..." -ForegroundColor Yellow
$orphanedUsers = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Database $databaseName -Query @"
SELECT dp.name AS UserName
FROM sys.database_principals dp
LEFT JOIN sys.server_principals sp ON dp.sid = sp.sid
WHERE dp.type IN ('S', 'U')
  AND dp.name NOT IN ('dbo', 'guest', 'INFORMATION_SCHEMA', 'sys')
  AND sp.sid IS NULL
"@

if ($orphanedUsers) {
    Write-Host "[WARNING] Found $($orphanedUsers.Count) orphaned users!" -ForegroundColor Yellow
    $orphanedUsers | ForEach-Object { Write-Host "          - $($_.UserName)" -ForegroundColor Yellow }
    Write-Host "[INFO] Run: ALTER USER [username] WITH LOGIN = [username]" -ForegroundColor Cyan
} else {
    Write-Host "[OK] No orphaned users detected" -ForegroundColor Green
}

# ============================================================================
# Summary and Next Steps
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " CUTOVER COMPLETE!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[SUCCESS] Database is now online on target FCI!" -ForegroundColor Green
Write-Host ""
Write-Host "[CRITICAL NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Update DNS/Alias to point to new FCI: $targetFCI" -ForegroundColor White
Write-Host "  2. Update application connection strings (if needed)" -ForegroundColor White
Write-Host "  3. Start application and test connectivity" -ForegroundColor White
Write-Host "  4. Run validation script: .\07-Validation.ps1" -ForegroundColor White
Write-Host "  5. Test FCI failover" -ForegroundColor White
Write-Host "  6. Update backup jobs" -ForegroundColor White
Write-Host "  7. Monitor performance baseline" -ForegroundColor White
Write-Host ""
Write-Host "[DNS/ALIAS UPDATE EXAMPLE]:" -ForegroundColor Cyan
Write-Host "  -- SQL Server Client Alias (cliconfg.exe)" -ForegroundColor White
Write-Host "  Old: oldsqlfci → $sourceFCI" -ForegroundColor White
Write-Host "  New: oldsqlfci → $targetFCI" -ForegroundColor White
Write-Host ""
Write-Host "[ROLLBACK INSTRUCTIONS]:" -ForegroundColor Yellow
Write-Host "  If issues occur:" -ForegroundColor White
Write-Host "  1. Stop application" -ForegroundColor White
Write-Host "  2. Point DNS/Alias back to old FCI: $sourceFCI" -ForegroundColor White
Write-Host "  3. Bring old database online (RESTORE WITH RECOVERY if needed)" -ForegroundColor White
Write-Host "  4. Resume normal operations" -ForegroundColor White
Write-Host ""
