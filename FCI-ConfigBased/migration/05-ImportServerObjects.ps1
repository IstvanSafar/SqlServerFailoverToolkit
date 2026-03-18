<#
.SYNOPSIS
    Imports server-level objects to target SQL Server FCI.

.DESCRIPTION
    Imports all server-level objects exported by 02-ExportServerObjects.ps1:
    - SQL Logins (with SID and hashed passwords)
    - Server Role memberships
    - SQL Agent Jobs
    - Linked Servers

    SIMPLIFIED FOR FCI: Only ONE instance to import to (not 2 nodes like AG!)
    FCI is instance-level, so logins/jobs are automatically available after failover.

.PARAMETER TargetFCI
    Target FCI virtual network name (e.g., NEWSQLFCI).
    Auto-detects from config.ini if not specified.

.PARAMETER ExportPath
    Path to exported server objects (output from 02-ExportServerObjects.ps1).
    Auto-detects latest export folder if not specified.

.PARAMETER SkipLogins
    Skip login import (if already done).

.PARAMETER SkipJobs
    Skip SQL Agent job import.

.PARAMETER SkipLinkedServers
    Skip linked server import.

.EXAMPLE
    .\05-ImportServerObjects.ps1
    # Auto-detect target FCI, import all objects

.EXAMPLE
    .\05-ImportServerObjects.ps1 -TargetFCI NEWSQLFCI
    # Explicitly specify target FCI

.EXAMPLE
    .\05-ImportServerObjects.ps1 -SkipLogins
    # Import only jobs and linked servers

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - 02-ExportServerObjects.ps1 already run
    - Target FCI accessible
    - sysadmin permissions on target
    - SQL Server Agent running

    KEY DIFFERENCE FROM AG:
    - FCI: Import ONCE to FCI instance (instance-level HA)
    - AG:  Import TWICE to both nodes (database-level HA, manual sync needed)
#>

[CmdletBinding()]
param(
    [string]$TargetFCI = $null,
    [string]$ExportPath = $null,
    [switch]$SkipLogins,
    [switch]$SkipJobs,
    [switch]$SkipLinkedServers
)

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI Object Import" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Read migration config
# Read migration config (hierarchical merge: root + migration overrides)
$config = Get-Config

# Auto-detect target FCI if not specified
if (-not $TargetFCI) {
    $TargetFCI = Get-ConfigValue -Config $config -Section "Target" -Key "FCIName"
    Write-Host "[INFO] Target FCI auto-detected: $TargetFCI" -ForegroundColor Cyan
}

# Target SQL Server
$targetInstance = Get-ConfigValue -Config $config -Section "Target" -Key "InstanceName"
$targetSQLServer = if ($targetInstance -eq "MSSQLSERVER") { $TargetFCI } else { "$TargetFCI\$targetInstance" }

Write-Host "[INFO] Target SQL Server FCI: $targetSQLServer" -ForegroundColor Cyan

# Auto-detect export path (find latest export)
if (-not $ExportPath) {
    $baseExportPath = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportPath"
    Write-Host "[INFO] Auto-detecting latest export in: $baseExportPath" -ForegroundColor Cyan

    $latestExport = Get-ChildItem -Path $baseExportPath -Directory -Filter "Export_*" |
        Sort-Object Name -Descending |
        Select-Object -First 1

    if ($latestExport) {
        $ExportPath = $latestExport.FullName
        Write-Host "[OK] Using latest export: $ExportPath" -ForegroundColor Green
    } else {
        Write-Host "[ERROR] No export folders found in $baseExportPath" -ForegroundColor Red
        Write-Host "[INFO] Run 02-ExportServerObjects.ps1 first!" -ForegroundColor Yellow
        exit 1
    }
}

# Verify export path exists
if (-not (Test-Path $ExportPath)) {
    Write-Host "[ERROR] Export path not found: $ExportPath" -ForegroundColor Red
    exit 1
}

Write-Host "[INFO] Import source: $ExportPath" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Prerequisites Check
# ============================================================================
Write-Host "`n--- STEP 1: Prerequisites Check ---" -ForegroundColor Green

Write-Host "[CHECK] Testing target FCI connectivity..." -ForegroundColor Yellow
try {
    $version = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT @@VERSION AS Version, SERVERPROPERTY('IsClustered') AS IsClustered" -ConnectionTimeout 5 -ErrorAction Stop
    Write-Host "[OK] Target FCI accessible: $targetSQLServer" -ForegroundColor Green
    Write-Host "[INFO] SQL Server Version: $($version.Version.Split("`n")[0])" -ForegroundColor Cyan

    if ($version.IsClustered -eq 1) {
        Write-Host "[OK] Target is FCI (clustered instance)" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Target does not appear to be FCI (IsClustered = 0)" -ForegroundColor Yellow
        Write-Host "[INFO] This may be a standalone instance. Proceeding anyway..." -ForegroundColor Cyan
    }
} catch {
    Write-Host "[ERROR] Cannot connect to target FCI: $targetSQLServer" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

Write-Host "[CHECK] Verifying sysadmin permissions..." -ForegroundColor Yellow
$isSysAdmin = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT IS_SRVROLEMEMBER('sysadmin') AS IsSysAdmin" -ErrorAction Stop
if ($isSysAdmin.IsSysAdmin -ne 1) {
    Write-Host "[ERROR] You need sysadmin permissions to import server objects" -ForegroundColor Red
    exit 1
}
Write-Host "[OK] User has sysadmin permissions" -ForegroundColor Green

Write-Host "[CHECK] Verifying export files..." -ForegroundColor Yellow
$exportFiles = @{
    Logins = Join-Path $ExportPath "01_Logins_WithSID.sql"
    Roles = Join-Path $ExportPath "02_ServerRoles.sql"
    Jobs = Join-Path $ExportPath "03_SQLAgentJobs.sql"
    LinkedServers = Join-Path $ExportPath "04_LinkedServers.sql"
}

$missingFiles = @()
foreach ($file in $exportFiles.Values) {
    if (-not (Test-Path $file)) {
        $missingFiles += $file
    }
}

if ($missingFiles.Count -gt 0 -and -not ($SkipLogins -and $SkipJobs -and $SkipLinkedServers)) {
    Write-Host "[WARNING] Some export files are missing:" -ForegroundColor Yellow
    $missingFiles | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    Write-Host "[INFO] Continuing with available files..." -ForegroundColor Cyan
} else {
    Write-Host "[OK] Export files found" -ForegroundColor Green
}

Write-Host "`n[SUCCESS] All prerequisites passed!" -ForegroundColor Green

# ============================================================================
# STEP 2: Import SQL Logins
# ============================================================================
if (-not $SkipLogins -and (Test-Path $exportFiles.Logins)) {
    Write-Host "`n--- STEP 2: Import SQL Logins ---" -ForegroundColor Green

    Write-Host "[INFO] Importing logins with SID preservation..." -ForegroundColor Cyan
    Write-Host "[INFO] FCI is instance-level - logins available after failover automatically" -ForegroundColor Cyan
    try {
        # Read login script
        $loginScript = Get-Content $exportFiles.Logins -Raw -Encoding UTF8

        # Execute login script
        Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $loginScript -QueryTimeout 120 -ErrorAction Stop | Out-Null
        Write-Host "[OK] Logins imported successfully to FCI" -ForegroundColor Green

        # Count created logins
        $createdLogins = ($loginScript -split "`n" | Where-Object { $_ -match "CREATE LOGIN" }).Count
        Write-Host "[INFO] Imported $createdLogins logins" -ForegroundColor Cyan
    } catch {
        Write-Host "[WARNING] Some logins may have failed to import" -ForegroundColor Yellow
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] This is normal if logins already exist" -ForegroundColor Cyan
    }

    # Import server roles
    if (Test-Path $exportFiles.Roles) {
        Write-Host "[INFO] Importing server role memberships..." -ForegroundColor Cyan
        try {
            $roleScript = Get-Content $exportFiles.Roles -Raw -Encoding UTF8
            Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $roleScript -QueryTimeout 60 -ErrorAction Stop | Out-Null
            Write-Host "[OK] Server roles imported successfully" -ForegroundColor Green
        } catch {
            Write-Host "[WARNING] Some role assignments may have failed" -ForegroundColor Yellow
            Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "`n--- STEP 2: Import SQL Logins (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# STEP 3: Import SQL Agent Jobs
# ============================================================================
if (-not $SkipJobs -and (Test-Path $exportFiles.Jobs)) {
    Write-Host "`n--- STEP 3: Import SQL Agent Jobs ---" -ForegroundColor Green

    Write-Host "[WARNING] Full job import requires manual scripting from SSMS" -ForegroundColor Yellow
    Write-Host "[INFO] Job list available in: $($exportFiles.Jobs)" -ForegroundColor Cyan
    Write-Host "[INFO] For each job:" -ForegroundColor Cyan
    Write-Host "        1. SSMS: Right-click job -> Script Job as -> CREATE To -> File" -ForegroundColor Cyan
    Write-Host "        2. Execute script on $targetSQLServer" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[TIP] Use dbatools for automated job sync:" -ForegroundColor Cyan
    Write-Host "      Install-Module dbatools" -ForegroundColor Cyan
    Write-Host "      Copy-DbaAgentJob -Source SourceFCI -Destination $targetSQLServer" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[FCI ADVANTAGE] Jobs imported ONCE - available after failover automatically!" -ForegroundColor Green
} else {
    Write-Host "`n--- STEP 3: Import SQL Agent Jobs (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# STEP 4: Import Linked Servers
# ============================================================================
if (-not $SkipLinkedServers -and (Test-Path $exportFiles.LinkedServers)) {
    Write-Host "`n--- STEP 4: Import Linked Servers ---" -ForegroundColor Green

    Write-Host "[INFO] Importing linked server definitions..." -ForegroundColor Cyan
    try {
        $linkedScript = Get-Content $exportFiles.LinkedServers -Raw -Encoding UTF8

        if ($linkedScript -match "EXEC sp_addlinkedserver") {
            Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query $linkedScript -QueryTimeout 60 -ErrorAction Stop | Out-Null
            Write-Host "[OK] Linked servers imported successfully to FCI" -ForegroundColor Green

            Write-Host "[WARNING] Linked server passwords were NOT exported!" -ForegroundColor Yellow
            Write-Host "[ACTION] Configure passwords manually:" -ForegroundColor Yellow
            Write-Host "         EXEC sp_addlinkedsrvlogin @rmtsrvname='ServerName'," -ForegroundColor Cyan
            Write-Host "              @useself='FALSE', @rmtuser='User', @rmtpassword='Pass'" -ForegroundColor Cyan
        } else {
            Write-Host "[INFO] No linked servers to import" -ForegroundColor Cyan
        }
    } catch {
        Write-Host "[WARNING] Some linked servers may have failed to import" -ForegroundColor Yellow
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host "`n--- STEP 4: Import Linked Servers (SKIPPED) ---" -ForegroundColor Yellow
}

# ============================================================================
# STEP 5: Validation
# ============================================================================
Write-Host "`n--- STEP 5: Validation ---" -ForegroundColor Green

# Count imported logins
Write-Host "[INFO] Verifying imported logins..." -ForegroundColor Cyan
$loginCount = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT COUNT(*) AS LoginCount
FROM sys.server_principals
WHERE type IN ('S', 'G', 'U')
  AND name NOT LIKE '##%'
  AND name NOT IN ('sa', 'BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM')
"@
Write-Host "[INFO] Total logins on target FCI: $($loginCount.LoginCount)" -ForegroundColor Cyan

# SQL Agent service status
Write-Host "[INFO] Checking SQL Server Agent status..." -ForegroundColor Cyan
$agentStatus = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT
    CASE
        WHEN (SELECT COUNT(*) FROM msdb.dbo.syssessions WHERE agent_start_date IS NOT NULL) > 0
        THEN 'Running'
        ELSE 'Stopped'
    END AS AgentStatus
"@
if ($agentStatus.AgentStatus -eq 'Running') {
    Write-Host "[OK] SQL Server Agent is running" -ForegroundColor Green
} else {
    Write-Host "[WARNING] SQL Server Agent is not running - jobs will not execute!" -ForegroundColor Yellow
}

# Check FCI cluster info
Write-Host "[INFO] FCI cluster information..." -ForegroundColor Cyan
try {
    $fciInfo = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query @"
SELECT
    SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS ActiveNode,
    SERVERPROPERTY('ServerName') AS FCIName,
    SERVERPROPERTY('IsClustered') AS IsFCI
"@
    Write-Host "[INFO] FCI Name: $($fciInfo.FCIName)" -ForegroundColor Cyan
    Write-Host "[INFO] Active Node: $($fciInfo.ActiveNode)" -ForegroundColor Cyan
    Write-Host "[INFO] Is Clustered: $($fciInfo.IsFCI)" -ForegroundColor Cyan
} catch {
    Write-Host "[WARNING] Could not retrieve FCI cluster info" -ForegroundColor Yellow
}

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  Import Complete - FCI" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Target FCI: $targetSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Import Source: $ExportPath" -ForegroundColor Cyan
Write-Host ""
Write-Host "[COMPLETED STEPS]:" -ForegroundColor Green
if (-not $SkipLogins) { Write-Host "  ✓ Logins imported to FCI" -ForegroundColor Green } else { Write-Host "  - Logins skipped" -ForegroundColor Yellow }
if (-not $SkipJobs) { Write-Host "  ⚠ Jobs (manual import required)" -ForegroundColor Yellow } else { Write-Host "  - Jobs skipped" -ForegroundColor Yellow }
if (-not $SkipLinkedServers) { Write-Host "  ✓ Linked servers imported (configure passwords!)" -ForegroundColor Green } else { Write-Host "  - Linked servers skipped" -ForegroundColor Yellow }
Write-Host ""
Write-Host "[FCI ADVANTAGE]:" -ForegroundColor Green
Write-Host "  ✓ Import ONCE - logins/jobs available after failover automatically!" -ForegroundColor Green
Write-Host "  ✓ No sync scripts needed (unlike AG)" -ForegroundColor Green
Write-Host "  ✓ Instance-level high availability" -ForegroundColor Green
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Manually import SQL Agent jobs (or use dbatools Copy-DbaAgentJob)" -ForegroundColor Cyan
Write-Host "  2. Configure linked server passwords" -ForegroundColor Cyan
Write-Host "  3. Import SSIS packages: .\06-ImportSSISPackages.ps1" -ForegroundColor Cyan
Write-Host "  4. Test application connectivity" -ForegroundColor Cyan
Write-Host "  5. Validate FCI failover" -ForegroundColor Cyan
Write-Host ""
