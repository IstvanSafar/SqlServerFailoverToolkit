<#
.SYNOPSIS
    Comprehensive source SQL Server assessment for FCI migration planning.

.DESCRIPTION
    Analyzes source SQL Server 2014/2016/2017/2019 and exports all critical settings for FCI migration:

    SERVER CONFIGURATION:
    - Server information (version, edition, collation)
    - Hardware resources (CPU, memory)
    - sp_configure settings
    - Trace flags
    - Storage configuration
    - Service accounts

    SECURITY & LOGINS:
    - SQL Logins (Windows and SQL Authentication)
    - Server Roles and Members
    - Server-level Permissions
    - Database Users and Roles (per database)
    - Credentials
    - Certificates and Keys

    DATABASE INVENTORY:
    - Database settings (recovery model, compatibility level, size)
    - Features in use (Full-Text, CLR, Replication)

    AUTOMATION & INTEGRATION:
    - SQL Agent Jobs (detailed with schedules, owners)
    - SQL Agent Operators
    - SQL Agent Alerts
    - SQL Agent Proxies
    - Database Mail configuration
    - Linked Servers (with reverse connection detection)
    - SSIS Packages inventory

    ADVANCED:
    - Endpoints
    - Server Triggers
    - Startup Procedures

    Generates:
    - Clean Markdown report (easily convertible to DOCX)
    - SQL script for applying non-default settings
    - Migration recommendations

.PARAMETER SourceServer
    Source SQL Server instance name (e.g., "OLDSQLFCI-OLD" or "SERVER\INSTANCE")

.PARAMETER OutputPath
    Directory for assessment reports.
    Default: current directory

.EXAMPLE
    .\00-AssessSourceFCI-v2.ps1 -SourceServer "OLDSQLFCI-OLD"
    # Assess source server and generate Markdown report

.EXAMPLE
    .\00-AssessSourceFCI-v2.ps1 -SourceServer "OLDSQLFCI-OLD\INSTANCE" -OutputPath "C:\Reports"
    # Assess and save report to custom location

.NOTES
    Author: Istvan Safar
    Date: 2026-01-12
    Version: 2.1 (Enhanced for FCI migration with database sizes, proxies, replication details, reverse linked servers)

    COMPATIBILITY:
    - SQL Server 2014, 2016, 2017, 2019, 2022
    - Windows Server 2012 R2 or later

    USAGE FOR OPERATIONS TEAM:
    Give this script to source SQL team - they run it and send back the report.
    No modifications needed on source server!

    REQUIREMENTS:
    - PowerShell 4.0+ (Windows Server 2012 R2+)
    - SQL Server PowerShell module (SQLPS or SqlServer)
    - Sysadmin permissions on source SQL Server
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$SourceServer,

    [string]$OutputPath = $null
)

$ErrorActionPreference = "Stop"

Write-Host "`n===========================================" -ForegroundColor Cyan
Write-Host "  SQL SERVER FCI MIGRATION ASSESSMENT" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Source Server: $SourceServer" -ForegroundColor Cyan
Write-Host ""

# Default output path = script directory
if (-not $OutputPath) {
    $OutputPath = Split-Path -Parent $MyInvocation.MyCommand.Path
    if (-not $OutputPath) {
        $OutputPath = Get-Location
    }
}

# Create timestamped report filename
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$reportFile = Join-Path $OutputPath "SourceAssessment_$timestamp.md"  # Markdown report
$sqlScriptFile = Join-Path $OutputPath "ApplySettings_$timestamp.sql"  # SQL script (runnable!)

Write-Host "[INFO] Report file: $reportFile" -ForegroundColor Cyan
Write-Host "[INFO] SQL script: $sqlScriptFile" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Test connectivity
# ============================================================================
Write-Host "--- Testing Connectivity ---" -ForegroundColor Green

try {
    $connectionTest = Invoke-Sqlcmd -ServerInstance $SourceServer -Query "SELECT @@VERSION AS Version, @@SERVERNAME AS ServerName" -ConnectionTimeout 10 -ErrorAction Stop
    Write-Host "[OK] Successfully connected to: $($connectionTest.ServerName)" -ForegroundColor Green
    Write-Host "[INFO] SQL Version: $($connectionTest.Version.Split("`n")[0])" -ForegroundColor Cyan
} catch {
    Write-Host "[ERROR] Cannot connect to source server: $SourceServer" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  - Verify server name/instance name" -ForegroundColor White
    Write-Host "  - Check network connectivity" -ForegroundColor White
    Write-Host "  - Verify SQL Server running" -ForegroundColor White
    Write-Host "  - Check firewall rules (port 1433)" -ForegroundColor White
    Write-Host "  - Verify your account has sysadmin permissions" -ForegroundColor White
    exit 1
}

Write-Host ""

# ============================================================================
# Initialize report with Markdown format
# ============================================================================
$report = @"
# SQL Server FCI Migration Assessment Report

**Source Server:** $SourceServer

**Assessment Date:** $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")

**Assessment Tool:** FCI-ConfigBased Migration Toolkit v2.1

---

## Executive Summary

This document provides a comprehensive assessment of the source SQL Server instance for FCI migration planning.

**Document Purpose:**
- Capture source SQL Server configuration
- Identify migration requirements and dependencies
- Provide recommendations for target FCI setup
- Support migration planning and execution

**Key Areas Covered:**
1. Server Information and Hardware
2. Server Configuration (sp_configure)
3. Trace Flags
4. **SQL Logins and Security** (Windows/SQL Auth, Server Roles, Permissions)
5. **Database Users and Roles** (per database)
6. Database Inventory (with sizes in descending order)
7. **SQL Agent Objects** (Jobs, Operators, Alerts, Schedules, Proxies)
8. **Database Mail Configuration**
9. **Security Objects** (Credentials, Certificates)
10. **Endpoints and Server Triggers**
11. **SSIS Packages** (SSISDB and Legacy)
12. **Extended Events and Maintenance Plans**
13. **CLR Assemblies and Database Triggers**
14. **Performance Baseline** (Wait Stats, I/O Stats)
15. **Cross-Database Dependencies**
16. Linked Servers and Replication Features (detailed with reverse connections)
17. Storage Configuration
18. Service Accounts
19. Migration Recommendations

---

"@

# Initialize SQL script for non-default settings
$sqlScript = @"
-- ============================================================================
-- SQL Server Configuration Settings (Non-Default Values Only)
-- ============================================================================
-- Source Server: $SourceServer
-- Generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
-- Tool: FCI-ConfigBased Migration Toolkit v2.1
--
-- PURPOSE:
-- This script applies non-default sp_configure settings from the source server
-- to the target FCI instance. Only settings that differ from SQL Server defaults
-- are included.
--
-- USAGE:
-- 1. Review settings below and adjust as needed for target environment
-- 2. Execute on target SQL Server instance
-- 3. Settings will take effect after RECONFIGURE (or server restart if required)
--
-- NOTE: Some settings require server restart (is_dynamic = 0)
-- ============================================================================

USE master;
GO

-- Show advanced options to access all settings
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
GO

"@

# ============================================================================
# SECTION 1: Server Information
# ============================================================================
Write-Host "--- SECTION 1: Server Information ---" -ForegroundColor Green

$serverInfo = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    SERVERPROPERTY('ServerName') AS ServerName,
    SERVERPROPERTY('MachineName') AS MachineName,
    SERVERPROPERTY('InstanceName') AS InstanceName,
    SERVERPROPERTY('ProductVersion') AS ProductVersion,
    SERVERPROPERTY('ProductLevel') AS ProductLevel,
    SERVERPROPERTY('ProductUpdateLevel') AS ProductUpdateLevel,
    SERVERPROPERTY('Edition') AS Edition,
    SERVERPROPERTY('EngineEdition') AS EngineEdition,
    SERVERPROPERTY('Collation') AS Collation,
    SERVERPROPERTY('IsClustered') AS IsClustered,
    SERVERPROPERTY('IsHadrEnabled') AS IsHadrEnabled,
    SERVERPROPERTY('IsFullTextInstalled') AS IsFullTextInstalled,
    @@LANGUAGE AS [Language],
    @@VERSION AS FullVersion
"@ -ErrorAction Stop

$report += @"
## 1. Server Information

| Property | Value |
|----------|-------|
| **Server Name** | $($serverInfo.ServerName) |
| **Machine Name** | $($serverInfo.MachineName) |
| **Instance Name** | $($serverInfo.InstanceName) |
| **SQL Version** | $($serverInfo.ProductVersion) |
| **Product Level** | $($serverInfo.ProductLevel) $($serverInfo.ProductUpdateLevel) |
| **Edition** | $($serverInfo.Edition) |
| **Collation** | $($serverInfo.Collation) |
| **Language** | $($serverInfo.Language) |
| **Is Clustered (FCI)** | $($serverInfo.IsClustered) |
| **Is HADR Enabled (AG)** | $($serverInfo.IsHadrEnabled) |
| **Full-Text Installed** | $($serverInfo.IsFullTextInstalled) |

**Full Version String:**
``````
$($serverInfo.FullVersion)
``````

"@

Write-Host "[INFO] Server: $($serverInfo.ServerName)" -ForegroundColor Cyan
Write-Host "[INFO] Version: $($serverInfo.ProductVersion) $($serverInfo.Edition)" -ForegroundColor Cyan
Write-Host "[INFO] Collation: $($serverInfo.Collation)" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 2: Hardware and Resources
# ============================================================================
Write-Host "--- SECTION 2: Hardware and Resources ---" -ForegroundColor Green

$hwInfo = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    cpu_count AS LogicalCPUs,
    hyperthread_ratio AS HyperthreadRatio,
    cpu_count / hyperthread_ratio AS PhysicalCPUs,
    physical_memory_kb / 1024 AS PhysicalMemoryMB,
    committed_kb / 1024 AS CommittedMemoryMB,
    committed_target_kb / 1024 AS CommittedTargetMB
FROM sys.dm_os_sys_info
"@ -ErrorAction Stop

$report += @"
## 2. Hardware and Resources

| Resource | Value |
|----------|-------|
| **Physical CPUs** | $($hwInfo.PhysicalCPUs) |
| **Logical CPUs** | $($hwInfo.LogicalCPUs) |
| **Hyperthread Ratio** | $($hwInfo.HyperthreadRatio) |
| **Physical Memory (MB)** | $($hwInfo.PhysicalMemoryMB) |
| **Committed Memory (MB)** | $($hwInfo.CommittedMemoryMB) |
| **Committed Target (MB)** | $($hwInfo.CommittedTargetMB) |

"@

Write-Host "[INFO] CPUs: $($hwInfo.PhysicalCPUs) physical / $($hwInfo.LogicalCPUs) logical" -ForegroundColor Cyan
Write-Host "[INFO] Memory: $($hwInfo.PhysicalMemoryMB) MB" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 3: Server Configuration (sp_configure)
# ============================================================================
Write-Host "--- SECTION 3: Server Configuration ---" -ForegroundColor Green

$serverConfig = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    name,
    CAST(value AS INT) AS config_value,
    CAST(value_in_use AS INT) AS value_in_use,
    CAST(minimum AS INT) AS minimum,
    CAST(maximum AS INT) AS maximum,
    description,
    is_dynamic,
    is_advanced
FROM sys.configurations
ORDER BY name
"@ -ErrorAction Stop

$report += @"
## 3. Server Configuration (sp_configure)

**Important Configuration Settings:**

| Setting | Config Value | Active Value | Status |
|---------|--------------|--------------|--------|
"@
$report += "`n"

# Important settings to highlight
$importantSettings = @(
    'max server memory (MB)',
    'min server memory (MB)',
    'max degree of parallelism',
    'cost threshold for parallelism',
    'backup compression default',
    'optimize for ad hoc workloads',
    'remote admin connections',
    'clr enabled',
    'xp_cmdshell',
    'Database Mail XPs'
)

foreach ($setting in $serverConfig | Where-Object { $importantSettings -contains $_.name } | Sort-Object name) {
    $status = if ($setting.value_in_use -ne $setting.config_value) { "PENDING RESTART" } else { "OK" }
    $report += "| $($setting.name) | $($setting.config_value) | $($setting.value_in_use) | $status |`n"
}

$report += "`n**All Configuration Settings:**`n`n"
$report += "| Setting | Config Value | Active Value |`n"
$report += "|---------|--------------|--------------|`n"

foreach ($setting in $serverConfig | Sort-Object name) {
    $report += "| $($setting.name) | $($setting.config_value) | $($setting.value_in_use) |`n"
}

$report += "`n"

# Key settings summary
$maxMemory = ($serverConfig | Where-Object { $_.name -eq 'max server memory (MB)' }).value_in_use
$maxDOP = ($serverConfig | Where-Object { $_.name -eq 'max degree of parallelism' }).value_in_use
$costThreshold = ($serverConfig | Where-Object { $_.name -eq 'cost threshold for parallelism' }).value_in_use
$backupCompression = ($serverConfig | Where-Object { $_.name -eq 'backup compression default' }).value_in_use

Write-Host "[INFO] Key Settings - Max Memory: $maxMemory MB, MAXDOP: $maxDOP, Cost Threshold: $costThreshold" -ForegroundColor Cyan

# Generate SQL script for non-default settings
# Known SQL Server 2014/2016/2019 defaults that we want to export if changed
$knownDefaults = @{
    'max server memory (MB)' = 2147483647  # Unlimited
    'min server memory (MB)' = 0
    'max degree of parallelism' = 0  # Unlimited
    'cost threshold for parallelism' = 5
    'backup compression default' = 0  # Disabled
    'optimize for ad hoc workloads' = 0  # Disabled
    'remote admin connections' = 0  # Disabled
    'clr enabled' = 0  # Disabled
    'xp_cmdshell' = 0  # Disabled
    'Database Mail XPs' = 0  # Disabled
}

$sqlScript += "`n-- ============================================================================`n"
$sqlScript += "-- Non-Default Configuration Settings`n"
$sqlScript += "-- ============================================================================`n`n"

$nonDefaultCount = 0
foreach ($setting in $serverConfig | Sort-Object name) {
    # Check if setting is non-default
    $isNonDefault = $false

    if ($knownDefaults.ContainsKey($setting.name)) {
        # Known setting - compare with default
        if ($setting.value_in_use -ne $knownDefaults[$setting.name]) {
            $isNonDefault = $true
        }
    } elseif ($setting.value_in_use -ne 0 -and $setting.value_in_use -ne $null) {
        # Unknown setting but non-zero - likely non-default
        $isNonDefault = $true
    }

    if ($isNonDefault) {
        $restartRequired = if ($setting.is_dynamic -eq 0) { " -- REQUIRES RESTART" } else { "" }
        $sqlScript += "EXEC sp_configure '$($setting.name)', $($setting.value_in_use);$restartRequired`n"
        $nonDefaultCount++
    }
}

if ($nonDefaultCount -eq 0) {
    $sqlScript += "-- No non-default settings detected (all settings are at SQL Server defaults)`n"
}

$sqlScript += "`nGO`n`n"
$sqlScript += "-- Apply configuration changes`n"
$sqlScript += "RECONFIGURE;`n"
$sqlScript += "GO`n`n"

Write-Host "[INFO] Non-default settings for SQL script: $nonDefaultCount" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 4: Trace Flags
# ============================================================================
Write-Host "--- SECTION 4: Trace Flags ---" -ForegroundColor Green

$traceFlags = Invoke-Sqlcmd -ServerInstance $SourceServer -Query "DBCC TRACESTATUS(-1) WITH NO_INFOMSGS" -ErrorAction SilentlyContinue

$report += @"
## 4. Trace Flags

"@

if ($traceFlags) {
    $report += "**Active Trace Flags:**`n`n"
    $report += "| Trace Flag | Status | Global | Session |`n"
    $report += "|------------|--------|--------|---------|`n"

    $sqlScript += "-- ============================================================================`n"
    $sqlScript += "-- Trace Flags`n"
    $sqlScript += "-- ============================================================================`n`n"

    foreach ($flag in $traceFlags) {
        $report += "| $($flag.TraceFlag) | $($flag.Status) | $($flag.Global) | $($flag.Session) |`n"
        Write-Host "[INFO] Trace Flag: $($flag.TraceFlag)" -ForegroundColor Cyan

        # Add to SQL script (only global trace flags)
        if ($flag.Global -eq 1) {
            $sqlScript += "DBCC TRACEON($($flag.TraceFlag), -1); -- Global trace flag`n"
        }
    }

    $sqlScript += "GO`n`n"
    $report += "`n"
} else {
    $report += "No trace flags enabled.`n`n"
    Write-Host "[INFO] No trace flags enabled" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# SECTION 5: SQL Logins and Server Security
# ============================================================================
Write-Host "--- SECTION 5: SQL Logins and Server Security ---" -ForegroundColor Green

# Get all logins (SQL Server 2014 compatible)
$logins = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    sp.name AS LoginName,
    sp.type_desc AS LoginType,
    sp.is_disabled AS IsDisabled,
    sp.create_date AS CreateDate,
    sp.modify_date AS ModifyDate,
    sp.default_database_name AS DefaultDatabase,
    CASE
        WHEN sp.type = 'S' AND sl.is_policy_checked = 1 THEN 'Yes'
        WHEN sp.type = 'S' AND sl.is_policy_checked = 0 THEN 'No'
        ELSE 'N/A'
    END AS PolicyChecked,
    CASE
        WHEN sp.type = 'S' AND sl.is_expiration_checked = 1 THEN 'Yes'
        WHEN sp.type = 'S' AND sl.is_expiration_checked = 0 THEN 'No'
        ELSE 'N/A'
    END AS ExpirationChecked
FROM sys.server_principals sp
LEFT JOIN sys.sql_logins sl ON sp.principal_id = sl.principal_id
WHERE sp.type IN ('S', 'U', 'G')  -- SQL Login, Windows User, Windows Group
  AND sp.name NOT LIKE '##%'      -- Exclude system principals
ORDER BY sp.type_desc, sp.name
"@ -ErrorAction Stop

$report += @"
## 5. SQL Logins and Server Security

### 5.1 SQL Logins

**Total Logins:** $($logins.Count)

**Logins by Type:**

| Login Type | Count |
|------------|-------|
"@
$report += "`n"

$loginsByType = $logins | Group-Object LoginType
foreach ($type in $loginsByType) {
    $report += "| $($type.Name) | $($type.Count) |`n"
}

$report += "`n**Login Details:**`n`n"
$report += "| Login Name | Type | Disabled | Default Database | Policy Checked | Expiration Checked |`n"
$report += "|------------|------|----------|------------------|----------------|-------------------|`n"

foreach ($login in $logins) {
    $disabled = if ($login.IsDisabled) { "Yes" } else { "No" }
    $report += "| $($login.LoginName) | $($login.LoginType) | $disabled | $($login.DefaultDatabase) | $($login.PolicyChecked) | $($login.ExpirationChecked) |`n"
}

$report += "`n"

Write-Host "[INFO] Total Logins: $($logins.Count)" -ForegroundColor Cyan

# Get server role memberships
$serverRoles = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    r.name AS RoleName,
    m.name AS MemberName,
    m.type_desc AS MemberType
FROM sys.server_role_members rm
JOIN sys.server_principals r ON rm.role_principal_id = r.principal_id
JOIN sys.server_principals m ON rm.member_principal_id = m.principal_id
WHERE m.name NOT LIKE '##%'
ORDER BY r.name, m.name
"@ -ErrorAction Stop

$report += @"
### 5.2 Server Role Memberships

**Server Roles and Members:**

| Role Name | Member Name | Member Type |
|-----------|-------------|-------------|
"@
$report += "`n"

foreach ($role in $serverRoles) {
    $report += "| $($role.RoleName) | $($role.MemberName) | $($role.MemberType) |`n"
}

$report += "`n"

Write-Host "[INFO] Server Role Memberships: $($serverRoles.Count)" -ForegroundColor Cyan

# Get server-level permissions
$serverPerms = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    pr.name AS PrincipalName,
    pr.type_desc AS PrincipalType,
    pe.permission_name AS PermissionName,
    pe.state_desc AS PermissionState
FROM sys.server_permissions pe
JOIN sys.server_principals pr ON pe.grantee_principal_id = pr.principal_id
WHERE pr.type IN ('S', 'U', 'G')
  AND pr.name NOT LIKE '##%'
  AND pe.class = 100  -- Server-level permissions
ORDER BY pr.name, pe.permission_name
"@ -ErrorAction Stop

if ($serverPerms.Count -gt 0) {
    $report += @"
### 5.3 Server-Level Permissions

**Explicit Server Permissions:**

| Principal Name | Principal Type | Permission | State |
|----------------|----------------|------------|-------|
"@
    $report += "`n"

    foreach ($perm in $serverPerms) {
        $report += "| $($perm.PrincipalName) | $($perm.PrincipalType) | $($perm.PermissionName) | $($perm.PermissionState) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Server-Level Permissions: $($serverPerms.Count)" -ForegroundColor Cyan
} else {
    $report += "### 5.3 Server-Level Permissions`n`nNo explicit server-level permissions granted.`n`n"
}

Write-Host ""

# ============================================================================
# SECTION 6: Database Users and Roles
# ============================================================================
Write-Host "--- SECTION 6: Database Users and Roles ---" -ForegroundColor Green

# Get all user databases
$databases = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT name FROM sys.databases
WHERE database_id > 4 AND state = 0
ORDER BY name
"@ -ErrorAction Stop

$report += @"
## 6. Database Users and Roles

"@

foreach ($db in $databases) {
    $dbName = $db.name
    Write-Host "[INFO] Analyzing database: $dbName" -ForegroundColor Cyan

    # Get database users
    $dbUsers = Invoke-Sqlcmd -ServerInstance $SourceServer -Database $dbName -Query @"
SELECT
    dp.name AS UserName,
    dp.type_desc AS UserType,
    ISNULL(sp.name, 'N/A') AS LoginName,
    dp.create_date AS CreateDate
FROM sys.database_principals dp
LEFT JOIN sys.server_principals sp ON dp.sid = sp.sid
WHERE dp.type IN ('S', 'U', 'G')  -- SQL User, Windows User, Windows Group
  AND dp.name NOT IN ('dbo', 'guest', 'INFORMATION_SCHEMA', 'sys')
ORDER BY dp.name
"@ -ErrorAction Stop

    # Get database role memberships
    $dbRoles = Invoke-Sqlcmd -ServerInstance $SourceServer -Database $dbName -Query @"
SELECT
    r.name AS RoleName,
    m.name AS MemberName
FROM sys.database_role_members rm
JOIN sys.database_principals r ON rm.role_principal_id = r.principal_id
JOIN sys.database_principals m ON rm.member_principal_id = m.principal_id
WHERE m.name NOT IN ('dbo', 'guest')
ORDER BY r.name, m.name
"@ -ErrorAction Stop

    if ($dbUsers.Count -gt 0 -or $dbRoles.Count -gt 0) {
        $report += @"
### Database: $dbName

**Database Users:** $($dbUsers.Count)

| User Name | User Type | Login Name | Create Date |
|-----------|-----------|------------|-------------|
"@
        $report += "`n"

        foreach ($user in $dbUsers) {
            $report += "| $($user.UserName) | $($user.UserType) | $($user.LoginName) | $($user.CreateDate) |`n"
        }

        if ($dbRoles.Count -gt 0) {
            $report += "`n**Database Role Memberships:**`n`n"
            $report += "| Role Name | Member Name |`n"
            $report += "|-----------|-------------|`n"

            foreach ($role in $dbRoles) {
                $report += "| $($role.RoleName) | $($role.MemberName) |`n"
            }
        }

        $report += "`n"
    }
}

Write-Host ""

# ============================================================================
# SECTION 7: Database Inventory
# ============================================================================
Write-Host "--- SECTION 7: Database Inventory ---" -ForegroundColor Green

$databases = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    d.name,
    d.state_desc,
    d.recovery_model_desc,
    d.compatibility_level,
    d.collation_name,
    d.user_access_desc,
    d.is_read_only,
    d.is_auto_close_on,
    d.is_auto_shrink_on,
    d.page_verify_option_desc,
    CAST(SUM(mf.size) * 8.0 / 1024 AS DECIMAL(18,2)) AS SizeMB
FROM sys.databases d
LEFT JOIN sys.master_files mf ON d.database_id = mf.database_id
WHERE d.database_id > 4  -- Exclude system databases
GROUP BY d.name, d.state_desc, d.recovery_model_desc, d.compatibility_level,
         d.collation_name, d.user_access_desc, d.is_read_only,
         d.is_auto_close_on, d.is_auto_shrink_on, d.page_verify_option_desc
ORDER BY SUM(mf.size) DESC  -- DESCENDING ORDER BY SIZE
"@ -ErrorAction Stop

$report += @"
## 7. Database Inventory

**User Databases:** $($databases.Count)

| Database Name | State | Recovery Model | Compat Level | Size (MB) | Read Only | Auto Close | Auto Shrink |
|---------------|-------|----------------|--------------|-----------|-----------|------------|-------------|
"@
$report += "`n"

foreach ($db in $databases) {
    $readOnly = if ($db.is_read_only) { "Yes" } else { "No" }
    $autoClose = if ($db.is_auto_close_on) { "Yes" } else { "No" }
    $autoShrink = if ($db.is_auto_shrink_on) { "Yes" } else { "No" }

    $report += "| $($db.name) | $($db.state_desc) | $($db.recovery_model_desc) | $($db.compatibility_level) | $($db.SizeMB) | $readOnly | $autoClose | $autoShrink |`n"
}

$report += "`n"

Write-Host "[INFO] User databases: $($databases.Count)" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 8: SQL Agent Jobs, Operators, and Alerts
# ============================================================================
Write-Host "--- SECTION 8: SQL Agent Jobs, Operators, and Alerts ---" -ForegroundColor Green

# Get SQL Agent Jobs
$jobs = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    j.job_id,
    j.name AS JobName,
    j.enabled AS IsEnabled,
    j.description,
    SUSER_SNAME(j.owner_sid) AS JobOwner,
    j.date_created AS CreateDate,
    j.date_modified AS ModifyDate,
    CASE
        WHEN jh.run_date IS NOT NULL
        THEN CAST(jh.run_date AS VARCHAR) + ' ' +
             STUFF(STUFF(RIGHT('000000' + CAST(jh.run_time AS VARCHAR), 6), 5, 0, ':'), 3, 0, ':')
        ELSE 'Never'
    END AS LastRunTime,
    CASE jh.run_status
        WHEN 0 THEN 'Failed'
        WHEN 1 THEN 'Succeeded'
        WHEN 2 THEN 'Retry'
        WHEN 3 THEN 'Canceled'
        WHEN 4 THEN 'In Progress'
        ELSE 'Unknown'
    END AS LastRunStatus
FROM msdb.dbo.sysjobs j
LEFT JOIN (
    SELECT job_id, run_date, run_time, run_status,
           ROW_NUMBER() OVER (PARTITION BY job_id ORDER BY run_date DESC, run_time DESC) AS rn
    FROM msdb.dbo.sysjobhistory
    WHERE step_id = 0
) jh ON j.job_id = jh.job_id AND jh.rn = 1
ORDER BY j.enabled DESC, j.name
"@ -ErrorAction Stop

$report += @"
## 8. SQL Agent Objects

### 8.1 SQL Agent Jobs

**Total Jobs:** $($jobs.Count)
**Enabled Jobs:** $(($jobs | Where-Object { $_.IsEnabled -eq 1 }).Count)
**Disabled Jobs:** $(($jobs | Where-Object { $_.IsEnabled -eq 0 }).Count)

**Job Details:**

| Job Name | Enabled | Owner | Last Run Time | Last Run Status | Description |
|----------|---------|-------|---------------|-----------------|-------------|
"@
$report += "`n"

foreach ($job in $jobs) {
    $enabled = if ($job.IsEnabled) { "Yes" } else { "No" }
    $description = if ($job.description -and $job.description -isnot [DBNull]) { $job.description.Substring(0, [Math]::Min(50, $job.description.Length)) + "..." } else { "" }
    $report += "| $($job.JobName) | $enabled | $($job.JobOwner) | $($job.LastRunTime) | $($job.LastRunStatus) | $description |`n"
}

$report += "`n"

Write-Host "[INFO] SQL Agent Jobs: $($jobs.Count) ($( ($jobs | Where-Object { $_.IsEnabled -eq 1 }).Count ) enabled)" -ForegroundColor Cyan

# Get SQL Agent Job Schedules
$schedules = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    j.name AS JobName,
    s.name AS ScheduleName,
    s.enabled AS IsEnabled,
    CASE s.freq_type
        WHEN 1 THEN 'Once'
        WHEN 4 THEN 'Daily'
        WHEN 8 THEN 'Weekly'
        WHEN 16 THEN 'Monthly'
        WHEN 32 THEN 'Monthly Relative'
        WHEN 64 THEN 'SQL Agent Start'
        WHEN 128 THEN 'Idle'
        ELSE 'Unknown'
    END AS FrequencyType,
    STUFF(STUFF(RIGHT('000000' + CAST(s.active_start_time AS VARCHAR), 6), 5, 0, ':'), 3, 0, ':') AS StartTime
FROM msdb.dbo.sysjobs j
JOIN msdb.dbo.sysjobschedules js ON j.job_id = js.job_id
JOIN msdb.dbo.sysschedules s ON js.schedule_id = s.schedule_id
ORDER BY j.name, s.name
"@ -ErrorAction Stop

if ($schedules.Count -gt 0) {
    $report += @"
### 8.2 SQL Agent Job Schedules

| Job Name | Schedule Name | Enabled | Frequency Type | Start Time |
|----------|---------------|---------|----------------|------------|
"@
    $report += "`n"

    foreach ($sched in $schedules) {
        $enabled = if ($sched.IsEnabled) { "Yes" } else { "No" }
        $report += "| $($sched.JobName) | $($sched.ScheduleName) | $enabled | $($sched.FrequencyType) | $($sched.StartTime) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Job Schedules: $($schedules.Count)" -ForegroundColor Cyan
}

# Get SQL Agent Operators
$operators = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    name AS OperatorName,
    enabled AS IsEnabled,
    email_address AS EmailAddress,
    pager_address AS PagerAddress
FROM msdb.dbo.sysoperators
ORDER BY name
"@ -ErrorAction Stop

if ($operators.Count -gt 0) {
    $report += @"
### 8.3 SQL Agent Operators

| Operator Name | Enabled | Email Address | Pager Address |
|---------------|---------|---------------|---------------|
"@
    $report += "`n"

    foreach ($op in $operators) {
        $enabled = if ($op.IsEnabled) { "Yes" } else { "No" }
        $report += "| $($op.OperatorName) | $enabled | $($op.EmailAddress) | $($op.PagerAddress) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] SQL Agent Operators: $($operators.Count)" -ForegroundColor Cyan
}

# Get SQL Agent Alerts
$alerts = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    name AS AlertName,
    enabled AS IsEnabled,
    severity,
    message_id,
    database_name AS DatabaseName
FROM msdb.dbo.sysalerts
ORDER BY severity DESC, name
"@ -ErrorAction Stop

if ($alerts.Count -gt 0) {
    $report += @"
### 8.4 SQL Agent Alerts

| Alert Name | Enabled | Severity | Message ID | Database |
|------------|---------|----------|------------|----------|
"@
    $report += "`n"

    foreach ($alert in $alerts) {
        $enabled = if ($alert.IsEnabled) { "Yes" } else { "No" }
        $report += "| $($alert.AlertName) | $enabled | $($alert.severity) | $($alert.message_id) | $($alert.DatabaseName) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] SQL Agent Alerts: $($alerts.Count)" -ForegroundColor Cyan
}

# Get SQL Agent Proxies
$proxies = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    p.proxy_id,
    p.name AS ProxyName,
    p.enabled AS IsEnabled,
    p.description,
    c.credential_identity AS CredentialIdentity,
    p.user_sid
FROM msdb.dbo.sysproxies p
LEFT JOIN sys.credentials c ON p.credential_id = c.credential_id
ORDER BY p.name
"@ -ErrorAction Stop

if ($proxies.Count -gt 0) {
    $report += @"
### 8.5 SQL Agent Proxies

**Total Proxies:** $($proxies.Count)

| Proxy Name | Enabled | Credential Identity | Description |
|------------|---------|---------------------|-------------|
"@
    $report += "`n"

    foreach ($proxy in $proxies) {
        $enabled = if ($proxy.IsEnabled) { "Yes" } else { "No" }
        $desc = if ($proxy.description -and $proxy.description -isnot [DBNull]) { $proxy.description.Substring(0, [Math]::Min(50, $proxy.description.Length)) + "..." } else { "" }
        $report += "| $($proxy.ProxyName) | $enabled | $($proxy.CredentialIdentity) | $desc |`n"
    }

    $report += "`n"
    Write-Host "[INFO] SQL Agent Proxies: $($proxies.Count)" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# SECTION 9: Database Mail Configuration
# ============================================================================
Write-Host "--- SECTION 9: Database Mail Configuration ---" -ForegroundColor Green

$dbMailEnabled = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT CAST(value_in_use AS INT) AS IsEnabled
FROM sys.configurations
WHERE name = 'Database Mail XPs'
"@ -ErrorAction Stop

$report += @"
## 9. Database Mail Configuration

**Database Mail Enabled:** $(if ($dbMailEnabled.IsEnabled -eq 1) { "Yes" } else { "No" })

"@

if ($dbMailEnabled.IsEnabled -eq 1) {
    # Get Database Mail Profiles
    $dbMailProfiles = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    p.profile_id,
    p.name AS ProfileName,
    p.description
FROM msdb.dbo.sysmail_profile p
ORDER BY p.name
"@ -ErrorAction Stop

    if ($dbMailProfiles.Count -gt 0) {
        $report += @"
### Database Mail Profiles

| Profile ID | Profile Name | Description |
|------------|--------------|-------------|
"@
        $report += "`n"

        foreach ($profile in $dbMailProfiles) {
            $report += "| $($profile.profile_id) | $($profile.ProfileName) | $($profile.description) |`n"
        }

        $report += "`n"
        Write-Host "[INFO] Database Mail Profiles: $($dbMailProfiles.Count)" -ForegroundColor Cyan
    }

    # Get Database Mail Accounts
    $dbMailAccounts = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    a.account_id,
    a.name AS AccountName,
    a.email_address AS EmailAddress,
    a.display_name AS DisplayName,
    a.replyto_address AS ReplyToAddress,
    s.servertype AS ServerType,
    s.servername AS ServerName,
    s.port AS Port,
    s.enable_ssl AS EnableSSL
FROM msdb.dbo.sysmail_account a
JOIN msdb.dbo.sysmail_server s ON a.account_id = s.account_id
ORDER BY a.name
"@ -ErrorAction Stop

    if ($dbMailAccounts.Count -gt 0) {
        $report += @"
### Database Mail Accounts

| Account Name | Email Address | SMTP Server | Port | SSL |
|--------------|---------------|-------------|------|-----|
"@
        $report += "`n"

        foreach ($account in $dbMailAccounts) {
            $ssl = if ($account.EnableSSL) { "Yes" } else { "No" }
            $report += "| $($account.AccountName) | $($account.EmailAddress) | $($account.ServerName) | $($account.Port) | $ssl |`n"
        }

        $report += "`n"
        Write-Host "[INFO] Database Mail Accounts: $($dbMailAccounts.Count)" -ForegroundColor Cyan
    }
} else {
    $report += "Database Mail is not enabled on this server.`n`n"
    Write-Host "[INFO] Database Mail is not enabled" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# SECTION 10: Security Objects (Credentials, Certificates)
# ============================================================================
Write-Host "--- SECTION 10: Security Objects ---" -ForegroundColor Green

$report += @"
## 10. Security Objects

"@

# Get Credentials
$credentials = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    credential_id,
    name AS CredentialName,
    credential_identity AS CredentialIdentity,
    create_date AS CreateDate,
    modify_date AS ModifyDate
FROM sys.credentials
ORDER BY name
"@ -ErrorAction Stop

if ($credentials.Count -gt 0) {
    $report += @"
### SQL Server Credentials

| Credential Name | Identity | Create Date | Modify Date |
|-----------------|----------|-------------|-------------|
"@
    $report += "`n"

    foreach ($cred in $credentials) {
        $report += "| $($cred.CredentialName) | $($cred.CredentialIdentity) | $($cred.CreateDate) | $($cred.ModifyDate) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] SQL Server Credentials: $($credentials.Count)" -ForegroundColor Cyan
} else {
    $report += "### SQL Server Credentials`n`nNo credentials configured.`n`n"
}

# Get Certificates
$certificates = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    c.certificate_id,
    c.name AS CertificateName,
    c.pvt_key_encryption_type_desc AS PrivateKeyEncryption,
    c.issuer_name AS IssuerName,
    c.start_date AS StartDate,
    c.expiry_date AS ExpiryDate
FROM sys.certificates c
WHERE c.name NOT LIKE '##%'  -- Exclude system certificates
ORDER BY c.name
"@ -ErrorAction Stop

if ($certificates.Count -gt 0) {
    $report += @"
### Certificates

| Certificate Name | Private Key Encryption | Issuer | Start Date | Expiry Date |
|------------------|------------------------|--------|------------|-------------|
"@
    $report += "`n"

    foreach ($cert in $certificates) {
        $report += "| $($cert.CertificateName) | $($cert.PrivateKeyEncryption) | $($cert.IssuerName) | $($cert.StartDate) | $($cert.ExpiryDate) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Certificates: $($certificates.Count)" -ForegroundColor Cyan
} else {
    $report += "### Certificates`n`nNo user certificates found.`n`n"
}

Write-Host ""

# ============================================================================
# SECTION 11: Endpoints and Server Triggers
# ============================================================================
Write-Host "--- SECTION 11: Endpoints and Server Triggers ---" -ForegroundColor Green

$report += @"
## 11. Endpoints and Server Triggers

"@

# Get Endpoints
$endpoints = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    e.endpoint_id,
    e.name AS EndpointName,
    e.type_desc AS EndpointType,
    e.state_desc AS State,
    e.protocol_desc AS Protocol
FROM sys.endpoints e
WHERE e.type <> 0  -- Exclude system endpoints
ORDER BY e.name
"@ -ErrorAction Stop

if ($endpoints.Count -gt 0) {
    $report += @"
### Endpoints

| Endpoint Name | Type | State | Protocol |
|---------------|------|-------|----------|
"@
    $report += "`n"

    foreach ($ep in $endpoints) {
        $report += "| $($ep.EndpointName) | $($ep.EndpointType) | $($ep.State) | $($ep.Protocol) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Endpoints: $($endpoints.Count)" -ForegroundColor Cyan
} else {
    $report += "### Endpoints`n`nNo user-defined endpoints found.`n`n"
}

# Get Server Triggers
$serverTriggers = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    t.name AS TriggerName,
    t.is_disabled AS IsDisabled,
    te.type_desc AS EventType,
    t.create_date AS CreateDate,
    t.modify_date AS ModifyDate
FROM sys.server_triggers t
LEFT JOIN sys.server_trigger_events te ON t.object_id = te.object_id
ORDER BY t.name
"@ -ErrorAction Stop

if ($serverTriggers.Count -gt 0) {
    $report += @"
### Server Triggers

| Trigger Name | Disabled | Event Type | Create Date | Modify Date |
|--------------|----------|------------|-------------|-------------|
"@
    $report += "`n"

    foreach ($trigger in $serverTriggers) {
        $disabled = if ($trigger.IsDisabled) { "Yes" } else { "No" }
        $report += "| $($trigger.TriggerName) | $disabled | $($trigger.EventType) | $($trigger.CreateDate) | $($trigger.ModifyDate) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Server Triggers: $($serverTriggers.Count)" -ForegroundColor Cyan
} else {
    $report += "### Server Triggers`n`nNo server triggers found.`n`n"
}

Write-Host ""

# ============================================================================
# SECTION 12: SSIS Packages
# ============================================================================
Write-Host "--- SECTION 12: SSIS Packages ---" -ForegroundColor Green

$report += @"
## 12. SSIS Packages

"@

# Check if SSIS is installed
$ssisInstalled = $false
try {
    $ssisCheck = Invoke-Sqlcmd -ServerInstance $SourceServer -Query "SELECT 1 FROM sys.databases WHERE name = 'SSISDB'" -ErrorAction Stop
    if ($ssisCheck) {
        $ssisInstalled = $true
    }
} catch {
    $ssisInstalled = $false
}

if ($ssisInstalled) {
    # Get SSISDB packages
    $ssisPackages = Invoke-Sqlcmd -ServerInstance $SourceServer -Database "SSISDB" -Query @"
SELECT
    f.name AS FolderName,
    p.name AS ProjectName,
    pk.name AS PackageName,
    p.deployed_by_name AS DeployedBy,
    p.last_deployed_time AS LastDeployed
FROM catalog.folders f
JOIN catalog.projects p ON f.folder_id = p.folder_id
JOIN catalog.packages pk ON p.project_id = pk.project_id
ORDER BY f.name, p.name, pk.name
"@ -ErrorAction Stop

    if ($ssisPackages.Count -gt 0) {
        $report += @"
### SSISDB Packages

**Total SSIS Packages:** $($ssisPackages.Count)

| Folder | Project | Package | Deployed By | Last Deployed |
|--------|---------|---------|-------------|---------------|
"@
        $report += "`n"

        foreach ($pkg in $ssisPackages) {
            $report += "| $($pkg.FolderName) | $($pkg.ProjectName) | $($pkg.PackageName) | $($pkg.DeployedBy) | $($pkg.LastDeployed) |`n"
        }

        $report += "`n"
        Write-Host "[INFO] SSISDB Packages: $($ssisPackages.Count)" -ForegroundColor Cyan
    } else {
        $report += "### SSISDB Packages`n`nNo packages found in SSISDB.`n`n"
    }
} else {
    $report += "### SSISDB Packages`n`nSSISDB is not installed or not accessible.`n`n"
    Write-Host "[INFO] SSISDB not available" -ForegroundColor Cyan
}

# Check for legacy file system packages (DTS packages in msdb)
$legacyPackages = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    name AS PackageName,
    description,
    createdate AS CreateDate
FROM msdb.dbo.sysdtspackages90
ORDER BY name
"@ -ErrorAction SilentlyContinue

if ($legacyPackages -and $legacyPackages.Count -gt 0) {
    $report += @"
### Legacy DTS/SSIS Packages (File System / msdb)

**Total Legacy Packages:** $($legacyPackages.Count)

| Package Name | Description | Create Date |
|--------------|-------------|-------------|
"@
    $report += "`n"

    foreach ($pkg in $legacyPackages) {
        $desc = if ($pkg.description -and $pkg.description -isnot [DBNull]) { $pkg.description.Substring(0, [Math]::Min(50, $pkg.description.Length)) } else { "" }
        $report += "| $($pkg.PackageName) | $desc | $($pkg.CreateDate) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Legacy SSIS Packages: $($legacyPackages.Count)" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# SECTION 13: Extended Events and Maintenance Plans
# ============================================================================
Write-Host "--- SECTION 13: Extended Events and Maintenance Plans ---" -ForegroundColor Green

$report += @"
## 13. Extended Events and Maintenance Plans

"@

# Get Extended Events sessions
$xeSessions = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    s.name AS SessionName,
    s.event_retention_mode_desc AS RetentionMode,
    CASE WHEN ses.name IS NOT NULL THEN 'Running' ELSE 'Stopped' END AS Status
FROM sys.server_event_sessions s
LEFT JOIN sys.dm_xe_sessions ses ON s.name = ses.name
WHERE s.name NOT LIKE 'system%'  -- Exclude system sessions
ORDER BY s.name
"@ -ErrorAction Stop

if ($xeSessions.Count -gt 0) {
    $report += @"
### Extended Events Sessions

| Session Name | Retention Mode | Status |
|--------------|----------------|--------|
"@
    $report += "`n"

    foreach ($session in $xeSessions) {
        $report += "| $($session.SessionName) | $($session.RetentionMode) | $($session.Status) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Extended Events Sessions: $($xeSessions.Count)" -ForegroundColor Cyan
} else {
    $report += "### Extended Events Sessions`n`nNo user-defined Extended Events sessions found.`n`n"
}

# Get Maintenance Plans
$maintenancePlans = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    p.name AS PlanName,
    p.description,
    p.create_date AS CreateDate,
    CASE
        WHEN EXISTS (
            SELECT 1 FROM msdb.dbo.sysmaintplan_subplans sp
            WHERE sp.plan_id = p.id
        ) THEN 'Yes'
        ELSE 'No'
    END AS HasSubplans
FROM msdb.dbo.sysmaintplan_plans p
ORDER BY p.name
"@ -ErrorAction Stop

if ($maintenancePlans.Count -gt 0) {
    $report += @"
### Maintenance Plans

**Total Maintenance Plans:** $($maintenancePlans.Count)

| Plan Name | Description | Create Date | Has Subplans |
|-----------|-------------|-------------|--------------|
"@
    $report += "`n"

    foreach ($plan in $maintenancePlans) {
        $desc = if ($plan.description -and $plan.description -isnot [DBNull]) { $plan.description.Substring(0, [Math]::Min(50, $plan.description.Length)) } else { "" }
        $report += "| $($plan.PlanName) | $desc | $($plan.CreateDate) | $($plan.HasSubplans) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Maintenance Plans: $($maintenancePlans.Count)" -ForegroundColor Cyan
} else {
    $report += "### Maintenance Plans`n`nNo maintenance plans configured.`n`n"
}

Write-Host ""

# ============================================================================
# SECTION 14: CLR Assemblies and Database Triggers
# ============================================================================
Write-Host "--- SECTION 14: CLR Assemblies and Database Triggers ---" -ForegroundColor Green

$report += @"
## 14. CLR Assemblies and Database Triggers

"@

# Get CLR Assemblies
$clrAssemblies = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    a.name AS AssemblyName,
    a.permission_set_desc AS PermissionSet,
    a.create_date AS CreateDate,
    a.modify_date AS ModifyDate,
    af.name AS FileName
FROM sys.assemblies a
LEFT JOIN sys.assembly_files af ON a.assembly_id = af.assembly_id
WHERE a.is_user_defined = 1
ORDER BY a.name
"@ -ErrorAction Stop

if ($clrAssemblies.Count -gt 0) {
    $report += @"
### CLR Assemblies

| Assembly Name | Permission Set | File Name | Create Date |
|---------------|----------------|-----------|-------------|
"@
    $report += "`n"

    foreach ($asm in $clrAssemblies) {
        $report += "| $($asm.AssemblyName) | $($asm.PermissionSet) | $($asm.FileName) | $($asm.CreateDate) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] CLR Assemblies: $($clrAssemblies.Count)" -ForegroundColor Cyan
} else {
    $report += "### CLR Assemblies`n`nNo user-defined CLR assemblies found.`n`n"
}

# Get Database-Level Triggers (per database)
$report += "### Database-Level Triggers`n`n"

$hasDatabaseTriggers = $false
foreach ($db in $databases) {
    $dbName = $db.name
    $dbTriggers = Invoke-Sqlcmd -ServerInstance $SourceServer -Database $dbName -Query @"
SELECT
    t.name AS TriggerName,
    OBJECT_NAME(t.parent_id) AS TableName,
    t.is_disabled AS IsDisabled,
    te.type_desc AS EventType
FROM sys.triggers t
LEFT JOIN sys.trigger_events te ON t.object_id = te.object_id
WHERE t.parent_class = 0  -- Database-level triggers
ORDER BY t.name
"@ -ErrorAction SilentlyContinue

    if ($dbTriggers -and $dbTriggers.Count -gt 0) {
        if (-not $hasDatabaseTriggers) {
            $report += "| Database | Trigger Name | Table Name | Disabled | Event Type |`n"
            $report += "|----------|--------------|------------|----------|------------|`n"
            $hasDatabaseTriggers = $true
        }

        foreach ($trigger in $dbTriggers) {
            $disabled = if ($trigger.IsDisabled) { "Yes" } else { "No" }
            $report += "| $dbName | $($trigger.TriggerName) | $($trigger.TableName) | $disabled | $($trigger.EventType) |`n"
        }
    }
}

if (-not $hasDatabaseTriggers) {
    $report += "No database-level triggers found.`n"
}

$report += "`n"

Write-Host ""

# ============================================================================
# SECTION 15: Performance Baseline
# ============================================================================
Write-Host "--- SECTION 15: Performance Baseline ---" -ForegroundColor Green

$report += @"
## 15. Performance Baseline

"@

# Get wait statistics
$waitStats = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT TOP 10
    wait_type,
    wait_time_ms / 1000.0 AS wait_time_sec,
    waiting_tasks_count,
    (wait_time_ms - signal_wait_time_ms) / 1000.0 AS resource_wait_sec,
    signal_wait_time_ms / 1000.0 AS signal_wait_sec
FROM sys.dm_os_wait_stats
WHERE wait_type NOT IN (
    'CLR_SEMAPHORE', 'LAZYWRITER_SLEEP', 'RESOURCE_QUEUE', 'SLEEP_TASK',
    'SLEEP_SYSTEMTASK', 'SQLTRACE_BUFFER_FLUSH', 'WAITFOR', 'LOGMGR_QUEUE',
    'CHECKPOINT_QUEUE', 'REQUEST_FOR_DEADLOCK_SEARCH', 'XE_TIMER_EVENT',
    'BROKER_TO_FLUSH', 'BROKER_TASK_STOP', 'CLR_MANUAL_EVENT',
    'CLR_AUTO_EVENT', 'DISPATCHER_QUEUE_SEMAPHORE', 'FT_IFTS_SCHEDULER_IDLE_WAIT',
    'XE_DISPATCHER_WAIT', 'XE_DISPATCHER_JOIN', 'SQLTRACE_INCREMENTAL_FLUSH_SLEEP'
)
ORDER BY wait_time_ms DESC
"@ -ErrorAction Stop

if ($waitStats.Count -gt 0) {
    $report += @"
### Top Wait Statistics

| Wait Type | Wait Time (sec) | Wait Count | Resource Wait (sec) | Signal Wait (sec) |
|-----------|-----------------|------------|---------------------|-------------------|
"@
    $report += "`n"

    foreach ($wait in $waitStats) {
        $report += "| $($wait.wait_type) | $([math]::Round($wait.wait_time_sec, 2)) | $($wait.waiting_tasks_count) | $([math]::Round($wait.resource_wait_sec, 2)) | $([math]::Round($wait.signal_wait_sec, 2)) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Wait statistics captured" -ForegroundColor Cyan
}

# Get I/O statistics
$ioStats = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    DB_NAME(database_id) AS DatabaseName,
    file_id,
    num_of_reads,
    num_of_writes,
    io_stall_read_ms / NULLIF(num_of_reads, 0) AS avg_read_latency_ms,
    io_stall_write_ms / NULLIF(num_of_writes, 0) AS avg_write_latency_ms
FROM sys.dm_io_virtual_file_stats(NULL, NULL)
WHERE database_id > 4
ORDER BY (num_of_reads + num_of_writes) DESC
"@ -ErrorAction Stop

if ($ioStats.Count -gt 0) {
    $report += @"
### I/O Statistics (Top Databases)

| Database | File ID | Reads | Writes | Avg Read Latency (ms) | Avg Write Latency (ms) |
|----------|---------|-------|--------|-----------------------|------------------------|
"@
    $report += "`n"

    foreach ($io in $ioStats | Select-Object -First 20) {
        $readLatency = if ($io.avg_read_latency_ms) { [math]::Round($io.avg_read_latency_ms, 2) } else { "N/A" }
        $writeLatency = if ($io.avg_write_latency_ms) { [math]::Round($io.avg_write_latency_ms, 2) } else { "N/A" }
        $report += "| $($io.DatabaseName) | $($io.file_id) | $($io.num_of_reads) | $($io.num_of_writes) | $readLatency | $writeLatency |`n"
    }

    $report += "`n"
    Write-Host "[INFO] I/O statistics captured" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# SECTION 16: Cross-Database Dependencies
# ============================================================================
Write-Host "--- SECTION 16: Cross-Database Dependencies ---" -ForegroundColor Green

$report += @"
## 16. Cross-Database Dependencies

"@

# Get synonyms
$synonyms = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    DB_NAME() AS DatabaseName,
    s.name AS SynonymName,
    s.base_object_name AS BaseObjectName
FROM sys.synonyms s
"@ -ErrorAction SilentlyContinue

if ($synonyms -and $synonyms.Count -gt 0) {
    $report += @"
### Synonyms (Cross-Database References)

| Database | Synonym Name | Base Object |
|----------|--------------|-------------|
"@
    $report += "`n"

    foreach ($syn in $synonyms) {
        $report += "| $($syn.DatabaseName) | $($syn.SynonymName) | $($syn.BaseObjectName) |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Synonyms: $($synonyms.Count)" -ForegroundColor Cyan
} else {
    $report += "### Synonyms`n`nNo synonyms found.`n`n"
}

$report += @"
**NOTE:** Cross-database dependencies (3-part names in stored procedures, views, functions) require manual code review.

Use the following query on each database to identify potential cross-database references:

``````sql
SELECT DISTINCT
    OBJECT_NAME(object_id) AS ObjectName,
    definition
FROM sys.sql_modules
WHERE definition LIKE '%.[dbo].%' OR definition LIKE '%].[dbo].%'
``````

"@

Write-Host ""

# ============================================================================
# SECTION 17: Linked Servers and Features
# ============================================================================
Write-Host "--- SECTION 17: Linked Servers and Features ---" -ForegroundColor Green

$report += @"
## 17. Linked Servers and Features in Use

"@

# Check for Replication
$replication = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    CASE WHEN EXISTS (SELECT 1 FROM sys.servers WHERE is_distributor = 1) THEN 'Yes' ELSE 'No' END AS IsDistributor,
    CASE WHEN EXISTS (SELECT 1 FROM sys.databases WHERE is_published = 1) THEN 'Yes' ELSE 'No' END AS HasPublisher,
    CASE WHEN EXISTS (SELECT 1 FROM sys.databases WHERE is_subscribed = 1) THEN 'Yes' ELSE 'No' END AS HasSubscriber
"@ -ErrorAction Stop

$report += @"
### Replication Configuration

| Feature | Status |
|---------|--------|
| Is Distributor | $($replication.IsDistributor) |
| Has Publisher | $($replication.HasPublisher) |
| Has Subscriber | $($replication.HasSubscriber) |

"@

Write-Host "[INFO] Replication - Distributor: $($replication.IsDistributor), Publisher: $($replication.HasPublisher)" -ForegroundColor Cyan

# Get detailed replication information if configured
if ($replication.IsDistributor -eq "Yes" -or $replication.HasPublisher -eq "Yes" -or $replication.HasSubscriber -eq "Yes") {

    # Get published databases
    $publishedDBs = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    d.name AS DatabaseName,
    CASE WHEN d.is_published = 1 THEN 'Yes' ELSE 'No' END AS IsPublished,
    CASE WHEN d.is_merge_published = 1 THEN 'Yes' ELSE 'No' END AS IsMergePublished,
    CASE WHEN d.is_subscribed = 1 THEN 'Yes' ELSE 'No' END AS IsSubscribed
FROM sys.databases d
WHERE d.is_published = 1 OR d.is_merge_published = 1 OR d.is_subscribed = 1
ORDER BY d.name
"@ -ErrorAction SilentlyContinue

    if ($publishedDBs -and $publishedDBs.Count -gt 0) {
        $report += @"
**Databases with Replication:**

| Database Name | Is Published | Is Merge Published | Is Subscribed |
|---------------|--------------|-------------------|---------------|
"@
        $report += "`n"
        foreach ($pubDB in $publishedDBs) {
            $report += "| $($pubDB.DatabaseName) | $($pubDB.IsPublished) | $($pubDB.IsMergePublished) | $($pubDB.IsSubscribed) |`n"
        }
        $report += "`n"
        Write-Host "[INFO] Published/Subscribed Databases: $($publishedDBs.Count)" -ForegroundColor Cyan
    }

    # Get replication publications
    $publications = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    DB_NAME(database_id) AS DatabaseName,
    name AS PublicationName,
    publisher_db,
    publication_type,
    CASE publication_type
        WHEN 0 THEN 'Transactional'
        WHEN 1 THEN 'Snapshot'
        WHEN 2 THEN 'Merge'
        ELSE 'Unknown'
    END AS PublicationType
FROM distribution.dbo.MSpublications
"@ -ErrorAction SilentlyContinue

    if ($publications -and $publications.Count -gt 0) {
        $report += @"
**Publications:**

| Database | Publication Name | Type |
|----------|------------------|------|
"@
        $report += "`n"
        foreach ($pub in $publications) {
            $report += "| $($pub.DatabaseName) | $($pub.PublicationName) | $($pub.PublicationType) |`n"
        }
        $report += "`n"
        Write-Host "[INFO] Publications: $($publications.Count)" -ForegroundColor Cyan
    }

    # Get replication subscriptions
    $subscriptions = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    srv.srvname AS SubscriberServer,
    sub.subscriber_db AS SubscriberDatabase,
    pub.name AS PublicationName,
    CASE sub.subscription_type
        WHEN 0 THEN 'Push'
        WHEN 1 THEN 'Pull'
        WHEN 2 THEN 'Anonymous'
        ELSE 'Unknown'
    END AS SubscriptionType,
    CASE sub.status
        WHEN 0 THEN 'Inactive'
        WHEN 1 THEN 'Subscribed'
        WHEN 2 THEN 'Active'
        ELSE 'Unknown'
    END AS Status
FROM distribution.dbo.MSsubscriptions sub
JOIN master.sys.sysservers srv ON sub.subscriber_id = srv.srvid
JOIN distribution.dbo.MSpublications pub ON sub.publication_id = pub.publication_id
"@ -ErrorAction SilentlyContinue

    if ($subscriptions -and $subscriptions.Count -gt 0) {
        $report += @"
**Subscriptions:**

| Subscriber Server | Subscriber DB | Publication | Type | Status |
|-------------------|---------------|-------------|------|--------|
"@
        $report += "`n"
        foreach ($sub in $subscriptions) {
            $report += "| $($sub.SubscriberServer) | $($sub.SubscriberDatabase) | $($sub.PublicationName) | $($sub.SubscriptionType) | $($sub.Status) |`n"
        }
        $report += "`n"
        Write-Host "[INFO] Subscriptions: $($subscriptions.Count)" -ForegroundColor Cyan
    }
}

$report += "`n"

# Get Linked Servers
$linkedServers = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    name AS LinkedServerName,
    product,
    provider,
    data_source AS DataSource,
    is_remote_login_enabled AS RemoteLoginEnabled
FROM sys.servers
WHERE is_linked = 1
ORDER BY name
"@ -ErrorAction Stop

if ($linkedServers.Count -gt 0) {
    $report += @"
### Linked Servers

**Total Linked Servers:** $($linkedServers.Count)

| Linked Server Name | Product | Provider | Data Source | Remote Login |
|--------------------|---------|----------|-------------|--------------|
"@
    $report += "`n"

    foreach ($ls in $linkedServers) {
        $remoteLogin = if ($ls.RemoteLoginEnabled) { "Yes" } else { "No" }
        $report += "| $($ls.LinkedServerName) | $($ls.product) | $($ls.provider) | $($ls.DataSource) | $remoteLogin |`n"
    }

    $report += "`n"
    Write-Host "[INFO] Linked Servers: $($linkedServers.Count)" -ForegroundColor Cyan
} else {
    $report += "### Linked Servers`n`nNo linked servers configured.`n`n"
}

# Check for Full-Text Catalogs
$fullText = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT COUNT(*) AS CatalogCount FROM sys.fulltext_catalogs
"@ -ErrorAction Stop

$report += @"
### Other Features

| Feature | Count/Status |
|---------|--------------|
| Full-Text Catalogs | $($fullText.CatalogCount) |

"@

Write-Host "[INFO] Full-Text Catalogs: $($fullText.CatalogCount)" -ForegroundColor Cyan

# Check Reverse Linked Servers (which remote servers point back to this server)
$report += @"
### Reverse Linked Server Connections

This section shows which remote SQL Servers have a linked server configuration that points back to this server ($SourceServer).

"@

if ($linkedServers.Count -gt 0) {
    Write-Host "[INFO] Checking reverse linked server connections..." -ForegroundColor Cyan

    $reverseConnections = @()

    foreach ($ls in $linkedServers) {
        $linkedServerName = $ls.LinkedServerName

        try {
            # Query the remote server to see if it has a linked server pointing back to this server
            $reverseCheck = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    '$linkedServerName' AS RemoteServer,
    name COLLATE DATABASE_DEFAULT AS LinkedServerOnRemote
FROM [$linkedServerName].master.sys.servers
WHERE name COLLATE DATABASE_DEFAULT = '$($serverInfo.ServerName)' COLLATE DATABASE_DEFAULT
"@ -ErrorAction SilentlyContinue -QueryTimeout 10

            if ($reverseCheck) {
                $reverseConnections += $reverseCheck
                Write-Host "[INFO] Found reverse connection: $linkedServerName -> $($serverInfo.ServerName)" -ForegroundColor Cyan
            }

        } catch {
            # Silently skip servers that can't be queried
            Write-Host "[WARNING] Could not check reverse connection on: $linkedServerName" -ForegroundColor Yellow
        }
    }

    if ($reverseConnections.Count -gt 0) {
        $report += @"
**Reverse Linked Server Connections Found:** $($reverseConnections.Count)

| Remote Server | Has Link to This Server |
|---------------|-------------------------|
"@
        $report += "`n"

        foreach ($rev in $reverseConnections) {
            $report += "| $($rev.RemoteServer) | $($rev.LinkedServerOnRemote) |`n"
        }

        $report += "`n"
        $report += "**Migration Note:** These servers have linked server configurations pointing to **$($serverInfo.ServerName)**. After migration, you may need to update their linked server configurations to point to the new FCI name.`n`n"

        Write-Host "[INFO] Reverse Linked Server Connections: $($reverseConnections.Count)" -ForegroundColor Cyan
    } else {
        $report += "No reverse linked server connections detected. Either remote servers do not have links back to this server, or they could not be queried.`n`n"
        Write-Host "[INFO] No reverse linked server connections found" -ForegroundColor Cyan
    }
} else {
    $report += "No linked servers configured on this server - reverse connection check skipped.`n`n"
}

Write-Host ""

# ============================================================================
# SECTION 18: Storage Configuration
# ============================================================================
Write-Host "--- SECTION 18: Storage Configuration ---" -ForegroundColor Green

$storage = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT DISTINCT
    vs.volume_mount_point AS Drive,
    vs.file_system_type AS FileSystem,
    CAST(vs.total_bytes / 1024.0 / 1024.0 / 1024.0 AS DECIMAL(18,2)) AS TotalGB,
    CAST(vs.available_bytes / 1024.0 / 1024.0 / 1024.0 AS DECIMAL(18,2)) AS AvailableGB,
    CAST((vs.total_bytes - vs.available_bytes) / 1024.0 / 1024.0 / 1024.0 AS DECIMAL(18,2)) AS UsedGB
FROM sys.master_files mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) vs
ORDER BY vs.volume_mount_point
"@ -ErrorAction Stop

$report += @"
## 18. Storage Configuration

| Drive | File System | Total (GB) | Used (GB) | Available (GB) | Used % |
|-------|-------------|------------|-----------|----------------|--------|
"@
$report += "`n"

foreach ($vol in $storage) {
    $usedPct = [math]::Round(($vol.UsedGB / $vol.TotalGB) * 100, 1)
    $report += "| $($vol.Drive) | $($vol.FileSystem) | $($vol.TotalGB) | $($vol.UsedGB) | $($vol.AvailableGB) | $usedPct% |`n"
}

$report += "`n"

Write-Host "[INFO] Storage volumes analyzed: $($storage.Count)" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 19: Service Accounts
# ============================================================================
Write-Host "--- SECTION 19: Service Accounts ---" -ForegroundColor Green

$services = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT
    servicename AS ServiceName,
    service_account AS ServiceAccount,
    startup_type_desc AS StartupType,
    status_desc AS Status,
    last_startup_time AS LastStartupTime
FROM sys.dm_server_services
ORDER BY servicename
"@ -ErrorAction Stop

$report += @"
## 19. Service Accounts

| Service Name | Service Account | Startup Type | Status | Last Startup |
|--------------|-----------------|--------------|--------|--------------|
"@
$report += "`n"

foreach ($svc in $services) {
    $report += "| $($svc.ServiceName) | $($svc.ServiceAccount) | $($svc.StartupType) | $($svc.Status) | $($svc.LastStartupTime) |`n"
}

$report += "`n"

Write-Host "[INFO] Service accounts documented" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SECTION 20: Migration Recommendations
# ============================================================================
Write-Host "--- SECTION 20: Migration Recommendations ---" -ForegroundColor Green

$report += @"
## 20. Migration Recommendations

"@

$recommendations = @()
$warnings = @()

# Check collation
if ($serverInfo.Collation -ne "Latin1_General_CI_AS") {
    $warnings += "Custom collation detected: $($serverInfo.Collation)"
    $recommendations += "**CRITICAL:** Use same collation during SQL 2019/2022 installation!"
    $recommendations += "  - Installation parameter: ``/SQLCOLLATION=`"$($serverInfo.Collation)`"``"
}

# Check edition
if ($serverInfo.Edition -notlike "*Enterprise*") {
    $warnings += "Source is not Enterprise Edition: $($serverInfo.Edition)"
    $recommendations += "**NOTE:** SQL Server FCI supports both Enterprise and Standard Edition"
}

# Check memory configuration
$physicalMemoryGB = [math]::Round($hwInfo.PhysicalMemoryMB / 1024, 0)
$maxMemoryGB = [math]::Round($maxMemory / 1024, 0)

if ($maxMemory -eq 2147483647) {
    $warnings += "Max Server Memory not configured (default: unlimited)"
    $recommendations += "Configure max server memory on target: Reserve 4GB for OS"
    $recommendations += "  - Recommended: $(($physicalMemoryGB - 4) * 1024) MB (for $physicalMemoryGB GB RAM)"
} else {
    $recommendations += "Configure max server memory on target: $maxMemory MB"
}

# Check MAXDOP
if ($maxDOP -eq 0) {
    $warnings += "MAXDOP is 0 (unlimited) - may cause performance issues"
    $recommendations += "Consider setting MAXDOP to number of physical CPUs: $($hwInfo.PhysicalCPUs)"
}

# Check backup compression
if ($backupCompression -eq 0) {
    $recommendations += "Enable backup compression on target (source has it disabled)"
}

# Check TempDB files
$tempdbFiles = Invoke-Sqlcmd -ServerInstance $SourceServer -Query @"
SELECT COUNT(*) AS FileCount FROM sys.master_files
WHERE database_id = DB_ID('tempdb') AND type = 0
"@ -ErrorAction Stop

if ($tempdbFiles.FileCount -ne $hwInfo.LogicalCPUs -and $tempdbFiles.FileCount -lt 8) {
    $warnings += "TempDB file count ($($tempdbFiles.FileCount)) != CPU count ($($hwInfo.LogicalCPUs))"
    $recommendations += "Configure TempDB with 8 files on target (best practice for SQL 2019/2022)"
}

# Check databases for FCI migration compatibility
foreach ($db in $databases) {
    if ($db.recovery_model_desc -ne "FULL") {
        $warnings += "Database $($db.name) not in FULL recovery model"
        $recommendations += "Set $($db.name) to FULL recovery before log shipping setup"
    }

    if ($db.compatibility_level -lt 110) {
        $warnings += "Database $($db.name) has old compatibility level: $($db.compatibility_level)"
        $recommendations += "Consider upgrading $($db.name) compatibility level after migration"
    }
}

# Check for replication
if ($replication.IsDistributor -eq "Yes" -or $replication.HasPublisher -eq "Yes") {
    $warnings += "Replication is configured"
    $recommendations += "Replication needs to be reconfigured on target FCI after migration"
}

# Check for SQL Logins requiring SID preservation
$sqlLogins = $logins | Where-Object { $_.LoginType -eq "SQL_LOGIN" }
if ($sqlLogins.Count -gt 0) {
    $recommendations += "**CRITICAL:** $($sqlLogins.Count) SQL Logins detected - use ``sp_help_revlogin`` to preserve SIDs during migration"
    $recommendations += "  - Prevents orphaned users after migration"
}

# Check for server role memberships that need migration
$sysadminMembers = $serverRoles | Where-Object { $_.RoleName -eq "sysadmin" -and $_.MemberName -notlike "##*" -and $_.MemberName -ne "sa" }
if ($sysadminMembers.Count -gt 0) {
    $recommendations += "**NOTE:** $($sysadminMembers.Count) custom sysadmin members detected - document and recreate on target"
}

# Output warnings
if ($warnings.Count -gt 0) {
    $report += "### Warnings`n`n"
    foreach ($warn in $warnings) {
        $report += "- :warning: $warn`n"
    }
    $report += "`n"
}

# Output recommendations
$report += "### Recommendations`n`n"
foreach ($rec in $recommendations) {
    $report += "- $rec`n"
}
$report += "`n"

# Summary checklist
$report += @"
### Pre-Migration Checklist

- [ ] Collation verified and documented: **$($serverInfo.Collation)**
- [ ] Max Server Memory configured: **$maxMemory MB**
- [ ] MAXDOP configured: **$maxDOP**
- [ ] TempDB file count planned: **8 files**
- [ ] All databases in FULL recovery model
- [ ] SQL Logins exported with SID preservation (``sp_help_revlogin``)
- [ ] Server role memberships documented
- [ ] SQL Agent jobs exported
- [ ] Linked servers documented
- [ ] Database Mail profiles and accounts documented
- [ ] Credentials and certificates backed up
- [ ] Service accounts prepared in Active Directory

"@

Write-Host "[INFO] Migration recommendations generated" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Save report to file
# ============================================================================
$report += @"

---

## End of Assessment Report

**Generated by:** SQL FCI-ConfigBased Migration Toolkit v2.1

**Report Date:** $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")

**Source Server:** $SourceServer

**Total Sections:** 20

---

*This report can be converted to DOCX format for easy sharing with stakeholders.*

"@

$report | Out-File -FilePath $reportFile -Encoding UTF8
Write-Host "[OK] Assessment report saved: $reportFile" -ForegroundColor Green

# ============================================================================
# Save SQL script for applying settings
# ============================================================================
$sqlScript += @"
-- ============================================================================
-- END OF SCRIPT
-- ============================================================================
-- Review the settings above before executing on target SQL Server.
-- Some settings may require server restart (see comments).
--
-- After execution, verify with:
-- EXEC sp_configure 'show advanced options', 1; RECONFIGURE;
-- EXEC sp_configure;
-- DBCC TRACESTATUS(-1);
-- ============================================================================
"@

$sqlScript | Out-File -FilePath $sqlScriptFile -Encoding UTF8
Write-Host "[OK] SQL configuration script saved: $sqlScriptFile" -ForegroundColor Green

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n===========================================" -ForegroundColor Cyan
Write-Host "  ASSESSMENT COMPLETE!" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[FILES CREATED]:" -ForegroundColor Green
Write-Host "  - Assessment Report (Markdown): $reportFile" -ForegroundColor Green
Write-Host "  - SQL Configuration Script (Runnable): $sqlScriptFile" -ForegroundColor Green
Write-Host ""
Write-Host "[KEY FINDINGS]:" -ForegroundColor Cyan
Write-Host "  Server: $($serverInfo.ServerName)" -ForegroundColor White
Write-Host "  Version: $($serverInfo.ProductVersion) $($serverInfo.Edition)" -ForegroundColor White
Write-Host "  Collation: $($serverInfo.Collation)" -ForegroundColor White
Write-Host "  Databases: $($databases.Count)" -ForegroundColor White
Write-Host "  Logins: $($logins.Count)" -ForegroundColor White
Write-Host "  SQL Agent Jobs: $($jobs.Count)" -ForegroundColor White
Write-Host "  CPUs: $($hwInfo.LogicalCPUs)" -ForegroundColor White
Write-Host "  Memory: $physicalMemoryGB GB" -ForegroundColor White
Write-Host ""

if ($warnings.Count -gt 0) {
    Write-Host "[WARNINGS]: $($warnings.Count) issues found" -ForegroundColor Yellow
    Write-Host "  Review report section 20 for details" -ForegroundColor Yellow
    Write-Host ""
}

Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Review assessment report (Markdown): $reportFile" -ForegroundColor White
Write-Host "  2. Convert to DOCX for sharing with stakeholders" -ForegroundColor White
Write-Host "  3. Review SQL configuration script: $sqlScriptFile" -ForegroundColor White
Write-Host "  4. Execute SQL script on target FCI to apply non-default settings" -ForegroundColor White
Write-Host "  5. Export SQL Logins with SID preservation (run 02-ExportServerObjects.ps1)" -ForegroundColor White
Write-Host "  6. Address any warnings before migration" -ForegroundColor White
Write-Host ""

exit 0
