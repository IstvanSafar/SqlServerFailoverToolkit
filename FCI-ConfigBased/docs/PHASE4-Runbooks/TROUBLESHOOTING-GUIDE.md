# Troubleshooting Guide - SQL Server FCI

**Version:** 1.0
**Date:** 2026-02-24
**Environment:** SQLCLUSTER01 Cluster (SQLFCI01 FCI)
**Author:** István Sáfár

---

## 1. SQL Server Not Accessible

### 1.1 Symptom: Cannot Connect to the FCI

**Checks:**
```powershell
# Network check
Test-NetConnection -ComputerName SQLFCI01 -Port 1433

# DNS resolution
Resolve-DnsName SQLFCI01

# Cluster state
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode
```

**Possible causes and solutions:**

| Cause | Check | Solution |
|-------|-------|----------|
| FCI Offline | `Get-ClusterGroup` - State: Offline | `Start-ClusterGroup "SQL Server (MSSQLSERVER)"` |
| SQL Service stopped | `Get-Service MSSQLSERVER` | Start from Cluster Manager (not `net start`!) |
| Firewall blocking | `Get-NetFirewallRule -DisplayGroup "SQL Server"` | Add firewall rule for port 1433 |
| DNS not resolving | `Resolve-DnsName SQLFCI01` | Flush DNS cache: `ipconfig /flushdns` |
| Network issue | `Test-NetConnection` | Involve networking team |

### 1.2 Symptom: Connection Timeout

```powershell
# Check number of active connections
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT COUNT(*) AS [TotalConnections],
       COUNT(CASE WHEN status = 'running' THEN 1 END) AS [RunningQueries],
       COUNT(CASE WHEN status = 'sleeping' THEN 1 END) AS [SleepingConnections]
FROM sys.dm_exec_sessions
WHERE is_user_process = 1
"

# Check for blocking
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT
    r.session_id AS [BlockedSession],
    r.blocking_session_id AS [BlockedBy],
    r.wait_type,
    r.wait_time / 1000.0 AS [WaitSec],
    t.text AS [Query]
FROM sys.dm_exec_requests r
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t
WHERE r.blocking_session_id > 0
"
```

---

## 2. Cluster Issues

### 2.1 Node Not Joining the Cluster

**Check:**
```powershell
Get-ClusterNode | Format-Table Name, State

# If in "Down" state:
# Connect to the node via RDP and check:
Get-Service ClusSvc | Format-Table Name, Status, StartType

# Restart cluster service
Restart-Service ClusSvc
```

**If the Cluster service won't start:**
```powershell
# Check Event Log
Get-WinEvent -LogName "Microsoft-Windows-FailoverClustering/Operational" -MaxEvents 10 |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap

# Check network communication to the other node
Test-NetConnection -ComputerName SQLNODE01 -Port 3343  # Cluster port
Test-NetConnection -ComputerName SQLNODE02 -Port 3343
```

### 2.2 Cluster Validation Warnings

```powershell
# Run cluster validation
Test-Cluster -Node SQLNODE01,SQLNODE02 -Include "Inventory","Network","Storage"

# The result is an HTML report at:
# C:\Windows\Cluster\Reports\Validation Report *.html
```

**Known warnings (acceptable):**

| Warning | Explanation | Action |
|---------|-------------|--------|
| "Only one network interface found" | Single NIC config (PRODUCTION) | Acceptable, not an error |
| "No disks found for quorum" | File Share / Cloud Witness is in use | Acceptable |
| "DISTRIBUTED_NETWORK_NAME is NOT defined" | VNN mode (not DNN) - normal on-prem | Informational message, not an error |

### 2.3 Cluster Disk Issues

```powershell
# Disk states
Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk" | Format-Table Name, State, OwnerGroup

# If a disk is "Failed":
# 1. Try to bring it online
Get-ClusterResource "Cluster Disk 1" | Start-ClusterResource

# 2. If it won't come online - check physical disks
Get-Disk | Format-Table Number, FriendlyName, OperationalStatus, Size

# 3. LAB environment: check iSCSI
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected
```

---

## 3. SQL Server Performance Issues

### 3.1 Slow Queries

```powershell
# Top 10 slowest queries (by CPU)
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT TOP 10
    qs.total_elapsed_time / qs.execution_count / 1000 AS [AvgMs],
    qs.execution_count AS [Executions],
    qs.total_logical_reads / qs.execution_count AS [AvgReads],
    SUBSTRING(st.text, (qs.statement_start_offset/2)+1,
        ((CASE qs.statement_end_offset
            WHEN -1 THEN DATALENGTH(st.text)
            ELSE qs.statement_end_offset
        END - qs.statement_start_offset)/2) + 1) AS [Query]
FROM sys.dm_exec_query_stats qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) st
ORDER BY qs.total_elapsed_time / qs.execution_count DESC
"
```

### 3.2 Memory Issues

```powershell
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
-- SQL Server memory usage
SELECT
    physical_memory_in_use_kb / 1024 AS [PhysicalMemoryMB],
    locked_page_allocations_kb / 1024 AS [LockedPagesMB],
    total_virtual_address_space_kb / 1024 AS [VirtualMB],
    available_commit_limit_kb / 1024 AS [FreeCommitMB]
FROM sys.dm_os_process_memory

-- Buffer pool usage by database
SELECT
    DB_NAME(database_id) AS [Database],
    COUNT(*) * 8 / 1024 AS [BufferPoolMB]
FROM sys.dm_os_buffer_descriptors
GROUP BY database_id
ORDER BY COUNT(*) DESC
"
```

### 3.3 TempDB Issues

```powershell
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
-- TempDB file state
SELECT
    name,
    size * 8 / 1024 AS [SizeMB],
    FILEPROPERTY(name, 'SpaceUsed') * 8 / 1024 AS [UsedMB],
    physical_name
FROM tempdb.sys.database_files

-- TempDB waits
SELECT
    wait_type,
    waiting_tasks_count,
    wait_time_ms / 1000.0 AS [WaitSec]
FROM sys.dm_os_wait_stats
WHERE wait_type LIKE '%PAGELATCH%'
   OR wait_type LIKE '%PAGEIOLATCH%'
ORDER BY wait_time_ms DESC
"
```

---

## 4. Backup / Restore Issues

### 4.1 Backup Error

```powershell
# Last failed backup jobs
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT
    j.name AS [JobName],
    h.run_date,
    h.run_time,
    h.run_status,
    CASE h.run_status
        WHEN 0 THEN 'Failed'
        WHEN 1 THEN 'Succeeded'
        WHEN 2 THEN 'Retry'
        WHEN 3 THEN 'Cancelled'
    END AS [Status],
    h.message
FROM msdb.dbo.sysjobs j
JOIN msdb.dbo.sysjobhistory h ON j.job_id = h.job_id
WHERE h.step_id = 0 AND h.run_status = 0
ORDER BY h.run_date DESC, h.run_time DESC
"
```

**Common causes:**

| Error | Cause | Solution |
|-------|-------|----------|
| "Cannot open backup device" | Folder does not exist or no permission | Check: `Test-Path M:\SQLBackup` |
| "There is insufficient free space" | Not enough disk space | Delete old backups: `BackupRetentionDays=7` |
| "The operating system returned error 5" | Permission error | Service account rights on M: drive |

### 4.2 Backup Disk Space Check

```powershell
# M: drive free space
Get-PSDrive M | Format-Table Root, @{N='FreeGB';E={[math]::Round($_.Free/1GB,1)}}, @{N='TotalGB';E={[math]::Round(($_.Used+$_.Free)/1GB,1)}}

# List old backups
Get-ChildItem M:\SQLBackup -Recurse -File | Sort-Object LastWriteTime |
    Format-Table Name, @{N='SizeMB';E={[math]::Round($_.Length/1MB,1)}}, LastWriteTime
```

---

## 5. Kerberos / SPN Issues

### 5.1 Symptom: "Login failed" or NTLM Fallback

```powershell
# SPN check
setspn -L vinco\sqlsvc

# Expected SPNs:
# MSSQLSvc/SQLFCI01:1433
# MSSQLSvc/SQLFCI01.corp.local:1433
# MSSQLSvc/SQLFCI01
# MSSQLSvc/SQLFCI01.corp.local

# Check if Kerberos or NTLM is used for the current connection
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT
    session_id,
    auth_scheme,
    login_name,
    host_name
FROM sys.dm_exec_connections
WHERE session_id = @@SPID
"
```

### 5.2 SPN Re-registration

```powershell
# If SPNs are missing - run with Domain Admin rights:
setspn -S MSSQLSvc/SQLFCI01:1433 vinco\sqlsvc
setspn -S MSSQLSvc/SQLFCI01.corp.local:1433 vinco\sqlsvc
setspn -S MSSQLSvc/SQLFCI01 vinco\sqlsvc
setspn -S MSSQLSvc/SQLFCI01.corp.local vinco\sqlsvc

# Check for duplicate SPNs
setspn -X
```

---

## 6. Quick Diagnostic Commands

```powershell
# ================================================================
# FULL STATE CHECK (paste and run)
# ================================================================

Write-Host "=== CLUSTER ===" -ForegroundColor Cyan
Get-ClusterNode | Format-Table Name, State
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode
Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk" | Format-Table Name, State

Write-Host "=== SQL SERVER ===" -ForegroundColor Cyan
try {
    Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
    SELECT
        SERVERPROPERTY('MachineName') AS [Node],
        SERVERPROPERTY('ProductVersion') AS [Version],
        (SELECT create_date FROM sys.databases WHERE name='tempdb') AS [LastRestart]
    " | Format-Table
} catch {
    Write-Host "SQL Server NOT ACCESSIBLE: $_" -ForegroundColor Red
}

Write-Host "=== DISKS ===" -ForegroundColor Cyan
Get-PSDrive D,L,M,T -ErrorAction SilentlyContinue |
    Format-Table Root, @{N='FreeGB';E={[math]::Round($_.Free/1GB,1)}}, @{N='UsedGB';E={[math]::Round($_.Used/1GB,1)}}

Write-Host "=== LAST EVENTS ===" -ForegroundColor Cyan
Get-WinEvent -LogName "Microsoft-Windows-FailoverClustering/Operational" -MaxEvents 5 |
    Where-Object { $_.Level -le 3 } |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap
```
