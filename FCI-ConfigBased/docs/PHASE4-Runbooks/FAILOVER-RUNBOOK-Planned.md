# Planned Failover Runbook - SQL Server FCI

**Version:** 1.0
**Date:** 2026-02-24
**Environment:** SQLCLUSTER01 Cluster (SQLFCI01 FCI)
**Author:** István Sáfár

---

## 1. Overview

This runbook covers the steps for a **planned maintenance failover** on the SQLCLUSTER01 SQL Server Failover Cluster Instance. A planned failover is performed when:

- Windows patch installation is required
- SQL Server CU update is required
- Hardware maintenance (node reboot)
- Storage maintenance

**Estimated downtime:** 10–30 seconds (clients may experience brief connection loss)

---

## 2. Prerequisites

| Check | Command | Expected Result |
|-------|---------|-----------------|
| Both nodes ONLINE | `Get-ClusterNode` | Node1 and Node2 = Up |
| SQL Server running | `Get-ClusterGroup "SQL Server (MSSQLSERVER)"` | Online |
| No running backups | SSMS > Activity Monitor | No active backup jobs |
| No active transactions | `SELECT * FROM sys.dm_exec_requests WHERE status = 'running'` | No long-running queries |
| Cluster health OK | Failover Cluster Manager > Cluster Events | No red/yellow alerts |

---

## 3. Pre-Checks

### 3.1 Check Cluster State

```powershell
# Run on the ACTIVE node (where the FCI is currently running)
# Connect via RDP to SQLNODE01 OR SQLNODE02 (whichever is active)

# Cluster node state
Get-ClusterNode | Format-Table Name, State, NodeWeight

# SQL Server FCI group state
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode

# Cluster disk state
Get-ClusterSharedVolume 2>$null
Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk" | Format-Table Name, State, OwnerGroup
```

**Expected output:**
```
Name         State NodeWeight
----         ----- ----------
SQLNODE01   Up    1
SQLNODE02   Up    1

Name                           State   OwnerNode
----                           -----   ---------
SQL Server (MSSQLSERVER)       Online  SQLNODE01
```

`[SCREENSHOT: Cluster node states - Get-ClusterNode output]`

### 3.2 Check SQL Server State

```powershell
# Connect to the FCI (using VCO name)
$fciName = "SQLFCI01"

# SQL Server version and uptime
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT
    SERVERPROPERTY('MachineName') AS [ActiveNode],
    SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS [PhysicalNode],
    SERVERPROPERTY('ProductVersion') AS [Version],
    SERVERPROPERTY('ProductLevel') AS [ServicePack],
    (SELECT create_date FROM sys.databases WHERE name = 'tempdb') AS [LastRestart]
"
```

### 3.3 Check Active Sessions

```powershell
# Active user sessions (non-system)
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT
    COUNT(*) AS [ActiveSessionCount],
    COUNT(CASE WHEN status = 'running' THEN 1 END) AS [RunningQueries]
FROM sys.dm_exec_sessions
WHERE is_user_process = 1
"
```

> **Important:** If there are long-running queries in progress, coordinate with users on the failover timing!

---

## 4. Performing the Failover

### 4.1 Method A: PowerShell (Recommended)

```powershell
# ================================================================
# PLANNED FAILOVER - PowerShell
# ================================================================
# Run on the ACTIVE node!

# 1. Identify which node is active
$currentOwner = (Get-ClusterGroup "SQL Server (MSSQLSERVER)").OwnerNode.Name
Write-Host "Current active node: $currentOwner" -ForegroundColor Cyan

# 2. Determine target node (the other node)
$targetNode = if ($currentOwner -eq "SQLNODE01") { "SQLNODE02" } else { "SQLNODE01" }
Write-Host "Target node: $targetNode" -ForegroundColor Yellow

# 3. Execute failover
Write-Host "Starting failover to $targetNode..." -ForegroundColor Yellow
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node $targetNode

# 4. Verify result
Start-Sleep -Seconds 5
$newOwner = (Get-ClusterGroup "SQL Server (MSSQLSERVER)").OwnerNode.Name
Write-Host "New active node: $newOwner" -ForegroundColor Green

if ($newOwner -eq $targetNode) {
    Write-Host "FAILOVER SUCCESSFUL!" -ForegroundColor Green
} else {
    Write-Host "FAILOVER FAILED - check the Cluster Event Log!" -ForegroundColor Red
}
```

`[SCREENSHOT: PowerShell failover output - successful]`

### 4.2 Method B: Failover Cluster Manager (GUI)

1. Open: **Failover Cluster Manager** (`cluadmin.msc`)
2. Navigate: **SQLCLUSTER01** > **Roles**
3. Right-click: **SQL Server (MSSQLSERVER)**
4. Select: **Move** > **Select Node...**
5. Choose the target node (SQLNODE01 or SQLNODE02)
6. Click: **OK**

`[SCREENSHOT: Failover Cluster Manager - Move menu]`

`[SCREENSHOT: Failover Cluster Manager - Node selection]`

### 4.3 Method C: SSMS (SQL Server Management Studio)

1. Connect to the FCI: `SQLFCI01`
2. Right-click: SQL Server instance > **Properties**
3. Check the currently active node
4. SSMS cannot initiate a failover - use PowerShell or FCM instead

---

## 5. Post-Failover Checks

### 5.1 Cluster State

```powershell
# Run on the NEW active node

# Cluster state
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode
Get-ClusterNode | Format-Table Name, State

# Cluster disks
Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk" | Format-Table Name, State, OwnerGroup
```

`[SCREENSHOT: Cluster state after failover]`

### 5.2 SQL Server Checks

```powershell
$fciName = "SQLFCI01"

# 1. Is SQL Server accessible?
Invoke-Sqlcmd -ServerInstance $fciName -Query "SELECT @@SERVERNAME AS [ServerName], GETDATE() AS [CurrentTime]"

# 2. Database state
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT name, state_desc, recovery_model_desc
FROM sys.databases
ORDER BY name
"

# 3. Are SQL Agent jobs running?
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT j.name, j.enabled,
       CASE ja.run_requested_date
            WHEN NULL THEN 'Never run'
            ELSE CAST(ja.run_requested_date AS VARCHAR(20))
       END AS [LastRun]
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.sysjobactivity ja ON j.job_id = ja.job_id
WHERE j.enabled = 1
ORDER BY j.name
"

# 4. Have clients reconnected?
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT COUNT(*) AS [ActiveClients]
FROM sys.dm_exec_sessions
WHERE is_user_process = 1
"
```

### 5.3 Network Checks

```powershell
# FCI name resolves correctly
Resolve-DnsName SQLFCI01 | Format-Table Name, IPAddress

# SQL port is accessible
Test-NetConnection -ComputerName SQLFCI01 -Port 1433
```

---

## 6. Rollback (if needed)

If issues arise after the failover, the rollback is **the same process** in reverse, back to the original node:

```powershell
# Rollback to the original node
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node "SQLNODE01"

# Verify
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode
```

---

## 7. Communication Template

### Before Failover (email/Teams)

```
Subject: [PLANNED] SQL Server maintenance - SQLFCI01 - [DATE] [TIME]

Dear Colleagues,

We will be performing planned SQL Server maintenance:
- Time: [DATE] [TIME] (estimated duration: 5–10 minutes)
- Affected server: SQLFCI01 (SQL Server FCI)
- Impact: Brief (10–30 sec) connection loss, then automatic reconnection

Actions required:
- Save any open work
- Applications will reconnect automatically

Questions: [DBA NAME] ([DBA EMAIL])
```

### After Failover (email/Teams)

```
Subject: [DONE] SQL Server maintenance complete - SQLFCI01

Dear Colleagues,

The planned SQL Server maintenance has completed successfully.
- Downtime duration: [X] seconds
- Current active node: [NODE NAME]
- All databases are accessible

If you experience any issues, please contact: [DBA EMAIL]
```

---

## 8. Checklist

| # | Step | Done |
|---|------|------|
| 1 | Send communication (before failover) | [ ] |
| 2 | Check cluster state | [ ] |
| 3 | Check SQL Server state | [ ] |
| 4 | Check active sessions | [ ] |
| 5 | Pause backup jobs (if necessary) | [ ] |
| 6 | **Execute FAILOVER** | [ ] |
| 7 | Check cluster state (after) | [ ] |
| 8 | Check SQL Server (after) | [ ] |
| 9 | Check database state | [ ] |
| 10 | Check client connections | [ ] |
| 11 | Send communication (complete) | [ ] |
