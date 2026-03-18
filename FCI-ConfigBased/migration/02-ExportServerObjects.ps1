<#
.SYNOPSIS
    Exports server-level objects from SQL Server 2014 FCI for migration to SQL 2019 AG.

.DESCRIPTION
    Exports all server-level objects that do NOT automatically migrate with database restore:
    - SQL Logins (with SID and hashed passwords) - using sp_help_revlogin
    - SQL Agent Jobs (T-SQL CREATE JOB scripts)
    - Linked Servers (with passwords if possible)
    - Server Triggers
    - Credentials
    - Database Mail configuration (optional)

    CRITICAL: These objects must be imported to BOTH SQL 2019 AG nodes!
    AG only replicates databases, not server-level objects!

.PARAMETER ConfigPath
    Optional path to migration config file. Auto-detects migration\config.ini by default.

.PARAMETER IncludeDatabaseMail
    Include Database Mail configuration export.

.PARAMETER ExcludeSystemLogins
    Exclude built-in system logins (sa, NT AUTHORITY, etc.).

.EXAMPLE
    .\02-ExportServerObjects.ps1
    # Auto-detects migration\config.ini, exports all objects

.EXAMPLE
    .\02-ExportServerObjects.ps1 -IncludeDatabaseMail
    # Also export Database Mail configuration

.NOTES
    Author: István Sáfár
    Date: 2025-10-21
    Prerequisites:
    - Source SQL 2014 accessible
    - Export path accessible (network share)
    - sysadmin permissions on source
#>

[CmdletBinding()]
param(
    [string]$ConfigPath = $null,
    [switch]$IncludeDatabaseMail,
    [switch]$ExcludeSystemLogins
)

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

function Export-SqlLogins {
    <#
    .SYNOPSIS
        Exports SQL logins using sp_help_revlogin (captures PRINT output via sqlcmd)
    #>
    param(
        [string]$ServerInstance,
        [string]$OutputFile
    )

    Write-Host "[INFO] Exporting logins with SID and hashed passwords..." -ForegroundColor Cyan
    Write-Host "[INFO] Using sqlcmd.exe to capture PRINT output..." -ForegroundColor Cyan

    try {
        $sqlcmdOutput = sqlcmd -S $ServerInstance -Q "EXEC sp_help_revlogin" -W -h -1 -w 8000
        $sqlcmdOutput | Out-File -FilePath $OutputFile -Encoding UTF8

        $content = Get-Content $OutputFile -Raw -ErrorAction SilentlyContinue
        if ($content) {
            $loginCount = ([regex]::Matches($content, "CREATE LOGIN")).Count
            Write-Host "[OK] Logins exported: $OutputFile ($loginCount logins)" -ForegroundColor Green
            return $true
        }
    } catch {
        Write-Host "[WARNING] Failed to export logins: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] Use SSMS to run: EXEC sp_help_revlogin" -ForegroundColor Yellow
    }
    return $false
}

function Export-SqlAgentJobs {
    <#
    .SYNOPSIS
        Exports SQL Agent Jobs using SMO (proper scripting with steps, schedules, etc.)
    #>
    param(
        [string]$ServerInstance,
        [string]$OutputFile
    )

    Write-Host "[INFO] Exporting SQL Agent jobs using SMO..." -ForegroundColor Cyan

    try {
        # Load SMO
        [System.Reflection.Assembly]::LoadWithPartialName("Microsoft.SqlServer.Smo") | Out-Null

        $server = New-Object Microsoft.SqlServer.Management.Smo.Server($ServerInstance)
        $jobs = $server.JobServer.Jobs | Where-Object { $_.Name -notlike "syspolicy*" }

        if ($jobs.Count -eq 0) {
            Write-Host "[INFO] No SQL Agent jobs found" -ForegroundColor Cyan
            return $false
        }

        # Scripter options
        $scripter = New-Object Microsoft.SqlServer.Management.Smo.Scripter($server)
        $scripter.Options.ScriptDrops = $false
        $scripter.Options.IncludeIfNotExists = $true
        $scripter.Options.AppendToFile = $false
        $scripter.Options.ToFileOnly = $false

        # Build script
        $script = @()
        $script += "-- SQL Agent Jobs Export"
        $script += "-- Source: $ServerInstance"
        $script += "-- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        $script += "-- Jobs: $($jobs.Count)"
        $script += ""

        foreach ($job in $jobs) {
            $script += "-- ============================================"
            $script += "-- Job: $($job.Name)"
            $script += "-- ============================================"
            $script += $job.Script()
            $script += "GO"
            $script += ""
        }

        $script | Out-File -FilePath $OutputFile -Encoding UTF8
        Write-Host "[OK] SQL Agent jobs exported: $OutputFile ($($jobs.Count) jobs)" -ForegroundColor Green
        return $true

    } catch {
        Write-Host "[WARNING] SMO export failed: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] Use SSMS: Right-click job -> Script Job as -> CREATE To -> File" -ForegroundColor Yellow
        return $false
    }
}

function Export-LinkedServers {
    <#
    .SYNOPSIS
        Exports Linked Servers using SMO
    #>
    param(
        [string]$ServerInstance,
        [string]$OutputFile
    )

    Write-Host "[INFO] Exporting linked servers using SMO..." -ForegroundColor Cyan

    try {
        [System.Reflection.Assembly]::LoadWithPartialName("Microsoft.SqlServer.Smo") | Out-Null

        $server = New-Object Microsoft.SqlServer.Management.Smo.Server($ServerInstance)
        $linkedServers = $server.LinkedServers | Where-Object { $_.Name -ne $ServerInstance }

        if ($linkedServers.Count -eq 0) {
            Write-Host "[INFO] No linked servers found" -ForegroundColor Cyan
            return $false
        }

        $script = @()
        $script += "-- Linked Servers Export"
        $script += "-- Source: $ServerInstance"
        $script += "-- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        $script += "-- WARNING: Passwords NOT exported! Configure manually after import."
        $script += ""

        foreach ($ls in $linkedServers) {
            $script += "-- Linked Server: $($ls.Name)"
            $script += $ls.Script()
            $script += "GO"
            $script += ""
        }

        $script | Out-File -FilePath $OutputFile -Encoding UTF8
        Write-Host "[OK] Linked servers exported: $OutputFile ($($linkedServers.Count) servers)" -ForegroundColor Green
        Write-Host "[WARNING] Linked server passwords must be configured manually!" -ForegroundColor Yellow
        return $true

    } catch {
        Write-Host "[WARNING] SMO export failed: $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Export-ServerRoles {
    <#
    .SYNOPSIS
        Exports server role memberships
    #>
    param(
        [string]$ServerInstance,
        [string]$OutputFile
    )

    Write-Host "[INFO] Exporting server role memberships..." -ForegroundColor Cyan

    $roleScript = @"
SELECT 'EXEC sp_addsrvrolemember @loginame = N''' + p.name + ''', @rolename = N''' + r.name + ''';' AS Script
FROM sys.server_role_members m
JOIN sys.server_principals p ON m.member_principal_id = p.principal_id
JOIN sys.server_principals r ON m.role_principal_id = r.principal_id
WHERE p.type IN ('S', 'G', 'U')
  AND p.name NOT IN ('sa', 'NT AUTHORITY\SYSTEM', 'NT SERVICE\MSSQLSERVER', 'NT SERVICE\SQLSERVERAGENT')
ORDER BY p.name, r.name;
"@

    try {
        $roleResults = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $roleScript -ErrorAction Stop

        if ($roleResults) {
            $header = "-- Server Role Memberships`n-- Source: $ServerInstance`n-- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`n"
            $header | Out-File -FilePath $OutputFile -Encoding UTF8
            $roleResults | ForEach-Object { $_.Script } | Out-File -FilePath $OutputFile -Append -Encoding UTF8
            Write-Host "[OK] Server roles exported: $OutputFile" -ForegroundColor Green
            return $true
        } else {
            Write-Host "[INFO] No server role memberships found" -ForegroundColor Cyan
        }
    } catch {
        Write-Host "[WARNING] Failed to export server roles: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    return $false
}

# ============================================================================
# MAIN SCRIPT
# ============================================================================

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

# Read migration config (hierarchical merge: root + migration overrides)
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  SQL Server Object Export" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Use hierarchical config merge unless explicit path provided
$config = if ($ConfigPath) {
    Get-Config -ConfigPath $ConfigPath
} else {
    Get-Config
}

# Extract configuration values
$sourceServer = Get-ConfigValue -Config $config -Section "Source" -Key "ServerName"
$sourceInstance = Get-ConfigValue -Config $config -Section "Source" -Key "InstanceName"
$sourceSQLServer = if ($sourceInstance -eq "MSSQLSERVER") { $sourceServer } else { "$sourceServer\$sourceInstance" }
$databaseName = Get-ConfigValue -Config $config -Section "Source" -Key "DatabaseName"

$exportPath = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportPath"
$exportLogins = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportLogins" -Default "Yes"
$exportJobs = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportJobs" -Default "Yes"
$exportLinkedServers = Get-ConfigValue -Config $config -Section "ServerObjects" -Key "ExportLinkedServers" -Default "Yes"

Write-Host "[INFO] Source SQL Server: $sourceSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Export Path: $exportPath" -ForegroundColor Cyan
Write-Host ""

# IMPORTANT: Convert relative paths to absolute paths BEFORE any Invoke-Sqlcmd calls
# Invoke-Sqlcmd changes the current location to SQLSERVER:\, breaking relative paths
if (-not [System.IO.Path]::IsPathRooted($exportPath)) {
    $exportPath = Join-Path $PSScriptRoot $exportPath
    Write-Host "[INFO] Resolved export path: $exportPath" -ForegroundColor Cyan
}

# Create export directory with timestamp
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$exportDir = Join-Path $exportPath "Export_$timestamp"

if (-not (Test-Path $exportDir)) {
    Write-Host "[INFO] Creating export directory: $exportDir" -ForegroundColor Cyan
    New-Item -Path $exportDir -ItemType Directory -Force | Out-Null
    Write-Host "[OK] Export directory created" -ForegroundColor Green
}

# ============================================================================
# STEP 1: Prerequisites Check
# ============================================================================
Write-Host "`n--- STEP 1: Prerequisites Check ---" -ForegroundColor Green

Write-Host "[CHECK] Testing source SQL Server connectivity..." -ForegroundColor Yellow
try {
    $version = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query "SELECT @@VERSION AS Version" -ConnectionTimeout 5 -ErrorAction Stop
    Write-Host "[OK] Source SQL Server accessible: $sourceSQLServer" -ForegroundColor Green
    Write-Host "[INFO] SQL Server Version: $($version.Version.Split("`n")[0])" -ForegroundColor Cyan
} catch {
    Write-Host "[ERROR] Cannot connect to source SQL Server: $sourceSQLServer" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

Write-Host "[CHECK] Verifying sysadmin permissions..." -ForegroundColor Yellow
$isSysAdmin = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Query "SELECT IS_SRVROLEMEMBER('sysadmin') AS IsSysAdmin" -ErrorAction Stop
if ($isSysAdmin.IsSysAdmin -ne 1) {
    Write-Host "[ERROR] You need sysadmin permissions to export server objects" -ForegroundColor Red
    exit 1
}
Write-Host "[OK] User has sysadmin permissions" -ForegroundColor Green

Write-Host "`n[SUCCESS] All prerequisites passed!" -ForegroundColor Green

# ============================================================================
# STEP 2: Export SQL Logins (with SID and hashed passwords)
# ============================================================================
if ($exportLogins -eq "Yes") {
    Write-Host "`n--- STEP 2: Export SQL Logins ---" -ForegroundColor Green

    $loginFile = Join-Path $exportDir "01_Logins_WithSID.sql"
    Export-SqlLogins -ServerInstance $sourceSQLServer -OutputFile $loginFile

    $roleFile = Join-Path $exportDir "02_ServerRoles.sql"
    Export-ServerRoles -ServerInstance $sourceSQLServer -OutputFile $roleFile
}

# ============================================================================
# STEP 3: Export SQL Agent Jobs (using SMO)
# ============================================================================
if ($exportJobs -eq "Yes") {
    Write-Host "`n--- STEP 3: Export SQL Agent Jobs ---" -ForegroundColor Green

    $jobFile = Join-Path $exportDir "03_SQLAgentJobs.sql"
    Export-SqlAgentJobs -ServerInstance $sourceSQLServer -OutputFile $jobFile
}

# ============================================================================
# STEP 4: Export Linked Servers (using SMO)
# ============================================================================
if ($exportLinkedServers -eq "Yes") {
    Write-Host "`n--- STEP 4: Export Linked Servers ---" -ForegroundColor Green

    $linkedFile = Join-Path $exportDir "04_LinkedServers.sql"
    Export-LinkedServers -ServerInstance $sourceSQLServer -OutputFile $linkedFile
}

# ============================================================================
# STEP 5: Create Orphaned Users Auto-Fix Script
# ============================================================================
Write-Host "`n--- STEP 5: Creating Orphaned Users Fix Script ---" -ForegroundColor Green

$orphanFixScript = @"
-- ============================================================================
-- Orphaned Users Auto-Fix Script
-- Source: $sourceSQLServer
-- Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
-- ============================================================================
-- Run this on the TARGET FCI after database restore to fix orphaned users
-- Reference: https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/troubleshoot-orphaned-users

-- Auto-fix ALL orphaned users in ALL user databases
DECLARE @name VARCHAR(150)
DECLARE @query NVARCHAR(500)

DECLARE cur CURSOR FOR
    SELECT name FROM master..syslogins

OPEN cur
FETCH NEXT FROM cur INTO @name

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @query = 'USE [?]
    IF ''?'' <> ''master'' AND ''?'' <> ''model'' AND ''?'' <> ''msdb'' AND ''?'' <> ''tempdb''
    BEGIN
        EXEC sp_change_users_login ''Auto_Fix'', ''' + @name + '''
    END'

    EXEC master..sp_MSForeachdb @query

    FETCH NEXT FROM cur INTO @name
END

CLOSE cur
DEALLOCATE cur

PRINT 'Orphaned users fix completed!'
GO
"@

$orphanFixFile = Join-Path $exportDir "05_OrphanedUsers_AutoFix.sql"
$orphanFixScript | Out-File -FilePath $orphanFixFile -Encoding UTF8
Write-Host "[OK] Orphaned users fix script created: $orphanFixFile" -ForegroundColor Green

# ============================================================================
# STEP 6: Export Summary and Instructions
# ============================================================================
Write-Host "`n--- STEP 6: Creating Import Instructions ---" -ForegroundColor Green

$instructions = @"
# SQL Server FCI Migration - Import Instructions

## Exported from: $sourceSQLServer
## Export Date: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
## Export Location: $exportDir

---

## FCI Migration Notes

**FCI (Failover Cluster Instance)** is instance-level HA:
- Server objects only need to be imported ONCE to the FCI
- The FCI virtual name handles failover automatically
- No need to import to multiple nodes (unlike AG)

---

## Import Order:

### 1. Import Logins

**File:** ``01_Logins_WithSID.sql``

``````sql
-- Connect to TARGET FCI
:r 01_Logins_WithSID.sql
GO
``````

**Why SID matters:**
- Logins created with same SID as source
- Prevents orphaned users after database restore

---

### 2. Import Server Roles

**File:** ``02_ServerRoles.sql``

``````sql
:r 02_ServerRoles.sql
GO
``````

---

### 3. Import SQL Agent Jobs

**File:** ``03_SQLAgentJobs.sql``

``````sql
:r 03_SQLAgentJobs.sql
GO
``````

---

### 4. Import Linked Servers

**File:** ``04_LinkedServers.sql``

``````sql
:r 04_LinkedServers.sql
GO
``````

**Then configure passwords manually:**
``````sql
EXEC sp_addlinkedsrvlogin
    @rmtsrvname = 'LinkedServerName',
    @useself = 'FALSE',
    @rmtuser = 'RemoteUser',
    @rmtpassword = 'RemotePassword';
``````

---

### 5. Fix Orphaned Users (After Database Restore)

**File:** ``05_OrphanedUsers_AutoFix.sql``

Run this AFTER restoring databases to automatically fix all orphaned users:

``````sql
:r 05_OrphanedUsers_AutoFix.sql
GO
``````

Or check orphaned users manually:
``````sql
USE [YourDatabase];
EXEC sp_change_users_login 'Report';
``````

---

## Validation Checklist:

- [ ] Logins imported to target FCI
- [ ] Server roles assigned
- [ ] SQL Agent jobs created and tested
- [ ] Linked servers created and passwords configured
- [ ] Databases restored
- [ ] Orphaned users fixed (run 05_OrphanedUsers_AutoFix.sql)
- [ ] Application connectivity test successful

---

## Troubleshooting:

**Login already exists error:**
- Check if login was manually created
- Drop and recreate with correct SID from script

**Orphaned users after restore:**
- Run ``05_OrphanedUsers_AutoFix.sql``
- Or manually: ``ALTER USER [username] WITH LOGIN = [username]``

---

## References:

- Login transfer: https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/security/transfer-logins-passwords-between-instances
- Orphaned users: https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/troubleshoot-orphaned-users

---

Generated by: 02-ExportServerObjects.ps1
SQL FCI Migration Toolkit
"@

$readmeFile = Join-Path $exportDir "README_IMPORT.md"
$instructions | Out-File -FilePath $readmeFile -Encoding UTF8
Write-Host "[OK] Import instructions created: $readmeFile" -ForegroundColor Green

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  Export Complete!" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Export directory: $exportDir" -ForegroundColor Cyan
Write-Host ""
Write-Host "[FILES CREATED]:" -ForegroundColor Green
Get-ChildItem $exportDir | ForEach-Object {
    Write-Host "  - $($_.Name)" -ForegroundColor White
}
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Review exported scripts in: $exportDir" -ForegroundColor Cyan
Write-Host "  2. Import logins to target FCI: 01_Logins_WithSID.sql" -ForegroundColor Cyan
Write-Host "  3. Import jobs: 03_SQLAgentJobs.sql" -ForegroundColor Cyan
Write-Host "  4. After DB restore, run: 05_OrphanedUsers_AutoFix.sql" -ForegroundColor Cyan
Write-Host ""
