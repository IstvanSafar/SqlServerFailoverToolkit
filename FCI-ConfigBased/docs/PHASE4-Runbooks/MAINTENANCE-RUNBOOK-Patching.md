# Maintenance Runbook - Windows Patching and SQL Server CU Update

**Version:** 1.0
**Date:** 2026-02-24
**Environment:** SQLCLUSTER01 Cluster (SQLFCI01 FCI)
**Author:** István Sáfár

---

## 1. Overview

This runbook covers two main maintenance operations:
- **A)** Windows Server patching (Cluster-Aware Updating - CAU)
- **B)** SQL Server Cumulative Update (CU) installation

Both operations must be performed in **zero-downtime** mode, leveraging the cluster failover capability.

---

## A) Windows Server Patching (CAU)

### A.1 Cluster-Aware Updating (CAU) - Automatic

CAU automatically manages patching: it fails over, patches, reboots, and restores the node.

**Current CAU schedule (based on config.ini):**
- Days: Monday–Sunday (LAB) / Saturday–Sunday (PRODUCTION)
- Time: 22:00 (LAB) / 02:00 (PRODUCTION)
- Source: WindowsUpdate (LAB) / WSUS (PRODUCTION)

#### Check CAU State

```powershell
# Display CAU configuration
Get-CauClusterRole -ClusterName SQLCLUSTER01

# Check last CAU run
Get-CauReport -ClusterName SQLCLUSTER01 -Last 5 |
    Format-Table StartTimestamp, EndTimestamp, Status, NodesUpdated
```

#### Manual CAU Trigger

```powershell
# ================================================================
# MANUAL CAU TRIGGER - if automatic run did not execute
# ================================================================

# 1. Verify all nodes are UP
Get-ClusterNode | Format-Table Name, State

# 2. Run CAU (interactive - shows progress)
Invoke-CauRun -ClusterName SQLCLUSTER01 -Force -EnableFirewallRules

# OR silent mode (runs in background):
Invoke-CauRun -ClusterName SQLCLUSTER01 -Force -EnableFirewallRules -ForceRecovery
```

`[SCREENSHOT: CAU run result]`

#### Monitor CAU

```powershell
# Current CAU state (if running)
Get-CauRun -ClusterName SQLCLUSTER01

# Detailed report
Get-CauReport -ClusterName SQLCLUSTER01 -Last 1 -Detailed
```

### A.2 Manual Windows Patching (if CAU is not available)

If CAU is not working, manual patching is required. **The order is critical!**

#### Step 1: Patch the Passive Node

```powershell
# 1. Identify which node is PASSIVE (the one NOT running the FCI)
$fciOwner = (Get-ClusterGroup "SQL Server (MSSQLSERVER)").OwnerNode.Name
Write-Host "FCI active node: $fciOwner" -ForegroundColor Cyan

$passiveNode = if ($fciOwner -eq "SQLNODE01") { "SQLNODE02" } else { "SQLNODE01" }
Write-Host "Passive node (patch first): $passiveNode" -ForegroundColor Yellow

# 2. RDP to the passive node
# 3. Install Windows Updates (Settings > Update & Security)
# 4. Reboot the passive node
# 5. Wait until it returns to "Up" state:
Get-ClusterNode | Format-Table Name, State
```

#### Step 2: Failover + Patch Active Node

```powershell
# 1. Fail over to the already-patched node
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node $passiveNode

# 2. Verify failover
Start-Sleep -Seconds 10
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode

# 3. RDP to the OLD active node (now passive)
# 4. Install Windows Updates
# 5. Reboot
# 6. Wait until "Up"
Get-ClusterNode | Format-Table Name, State
```

#### Step 3: (Optional) Failback to Original Node

```powershell
# If you want to restore the original node as active
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node "SQLNODE01"
```

---

## B) SQL Server Cumulative Update (CU) Installation

### B.1 Preparation

```powershell
# 1. Check current SQL Server version
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT
    SERVERPROPERTY('ProductVersion') AS [CurrentVersion],
    SERVERPROPERTY('ProductLevel') AS [Level],
    SERVERPROPERTY('Edition') AS [Edition]
"

# 2. Download the CU from Microsoft
# SQL Server 2019 CU: https://learn.microsoft.com/en-us/sql/database-engine/install-windows/latest-updates-for-microsoft-sql-server
# Copy the CU installer to both nodes (e.g. C:\Temp\SQLServerCU\)

# 3. Database backup (for safety)
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
-- Backup all user databases
EXEC sp_MSforeachdb '
    IF DB_ID(''?'') > 4
    BEGIN
        BACKUP DATABASE [?] TO DISK = ''M:\SQLBackup\?_PreCU_$(Get-Date -Format yyyyMMdd).bak''
        WITH COMPRESSION, CHECKSUM
    END
'
"
```

### B.2 Install CU - Node 1 (passive)

**Important:** Always start the CU on the **PASSIVE** node!

```powershell
# ================================================================
# SQL SERVER CU UPDATE - PASSIVE NODE
# ================================================================

# 1. Identify the passive node
$fciOwner = (Get-ClusterGroup "SQL Server (MSSQLSERVER)").OwnerNode.Name
Write-Host "Active node: $fciOwner" -ForegroundColor Cyan

$passiveNode = if ($fciOwner -eq "SQLNODE01") { "SQLNODE02" } else { "SQLNODE01" }
Write-Host "Install CU first on: $passiveNode" -ForegroundColor Yellow

# 2. RDP to the passive node and run the CU installer:
# C:\Temp\SQLServerCU\SQLServer2019-KB5040948-x64.exe /qs /IAcceptSQLServerLicenseTerms /Action=Patch /AllInstances

# OR from shared folder in LAB:
# \\LAB-DC\SQLMedia\2019\CU\SQLServer2019-KB5040948-x64.exe /qs /IAcceptSQLServerLicenseTerms /Action=Patch /AllInstances
```

`[SCREENSHOT: CU installer running on passive node]`

### B.3 Install CU - Failover + Node 2

```powershell
# 1. Fail over to the patched node
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node $passiveNode

# 2. Verify
Start-Sleep -Seconds 10
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode

# 3. Check new SQL version
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "SELECT SERVERPROPERTY('ProductVersion') AS [NewVersion]"

# 4. RDP to the other node (old active, now passive)
# 5. Run THE SAME CU installer:
# C:\Temp\SQLServerCU\SQLServer2019-KB5040948-x64.exe /qs /IAcceptSQLServerLicenseTerms /Action=Patch /AllInstances
```

`[SCREENSHOT: CU installer running on second node]`

### B.4 Final Verification

```powershell
# Both nodes must have the same version!

# 1. Current (active node) version
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT SERVERPROPERTY('ProductVersion') AS [Version], SERVERPROPERTY('ProductUpdateLevel') AS [CU]
"

# 2. Fail over to other node and verify there too
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node "SQLNODE01"
Start-Sleep -Seconds 10
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT SERVERPROPERTY('ProductVersion') AS [Version], SERVERPROPERTY('ProductUpdateLevel') AS [CU]
"

# 3. Database state
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT name, state_desc, compatibility_level FROM sys.databases ORDER BY name
"

# 4. DBCC CHECKDB (recommended after CU)
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
EXEC sp_MSforeachdb '
    IF DB_ID(''?'') > 4
    BEGIN
        PRINT ''DBCC CHECKDB: ?''
        DBCC CHECKDB(''?'') WITH NO_INFOMSGS
    END
'
" -QueryTimeout 3600
```

---

## C) Recommended Maintenance Window Schedule

| Operation | Frequency | Time | Estimated Duration |
|-----------|-----------|------|--------------------|
| Windows patching (CAU) | Twice monthly | Sat/Sun 02:00 | 1–2 hours (automatic) |
| SQL Server CU | Quarterly | Planned window | 1–2 hours (manual) |
| DBCC CHECKDB | Weekly | Sunday 04:00 | 1–4 hours (depends on DB size) |
| Index maintenance | Daily | 23:00 | 30–60 minutes |
| Full backup | Daily | 22:00 | 1–2 hours |
| Transaction log backup | Hourly | Every hour | 1–5 minutes |

---

## D) Checklists

### Windows Patching Checklist

| # | Step | Done |
|---|------|------|
| 1 | Both nodes UP | [ ] |
| 2 | Check CAU state | [ ] |
| 3 | Patch passive node | [ ] |
| 4 | Passive node reboot + rejoin | [ ] |
| 5 | Fail over to passive node | [ ] |
| 6 | Patch old active node | [ ] |
| 7 | Old active node reboot + rejoin | [ ] |
| 8 | (Optional) Failback to original node | [ ] |
| 9 | Final check: both nodes UP, FCI online | [ ] |

### SQL Server CU Checklist

| # | Step | Done |
|---|------|------|
| 1 | Download CU and copy to both nodes | [ ] |
| 2 | Database backup (PreCU) | [ ] |
| 3 | Record current version | [ ] |
| 4 | Install CU on passive node | [ ] |
| 5 | Fail over to patched node | [ ] |
| 6 | Verify new version | [ ] |
| 7 | Install CU on second node | [ ] |
| 8 | Final check: version match on both nodes | [ ] |
| 9 | Run DBCC CHECKDB | [ ] |
