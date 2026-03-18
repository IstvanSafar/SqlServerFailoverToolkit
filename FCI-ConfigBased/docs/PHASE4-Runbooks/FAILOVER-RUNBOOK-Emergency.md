# Emergency Failover Runbook - SQL Server FCI

**Version:** 1.0
**Date:** 2026-02-24
**Environment:** SQLCLUSTER01 Cluster (SQLFCI01 FCI)
**Author:** István Sáfár

---

## 1. QUICK REFERENCE - Emergency Failover

> **If there is no time to read the full document, here are the most important steps:**

```powershell
# 1. Check cluster state
Get-ClusterNode
Get-ClusterGroup "SQL Server (MSSQLSERVER)"

# 2. If FCI is OFFLINE and the other node is UP:
# Automatic failover HAS OCCURRED - verify on the target node:
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode

# 3. If FCI is in FAILED state and did not fail over automatically:
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
```

---

## 2. Scenarios and Response Steps

### 2.1 Node Goes Down (crash / reboot / network loss)

**Symptoms:**
- The active node is unreachable (ping timeout)
- Failover Cluster Manager shows the node as "Down"
- Clients report connection loss

**Automatic behavior:**
- Windows Failover Clustering **automatically** fails over to the other node
- The FCI becomes available again within 10–30 seconds
- Clients reconnect (if the application handles reconnection)

**Actions:**

```powershell
# Connect to the OTHER (live) node via RDP

# 1. Check cluster state
Get-ClusterNode | Format-Table Name, State

# Expected: One node "Down", other node "Up"
# Name         State
# ----         -----
# SQLNODE01   Down    <-- failed node
# SQLNODE02   Up      <-- live node

# 2. Check FCI state
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode

# Expected: Online on the other node
# Name                         State   OwnerNode
# ----                         -----   ---------
# SQL Server (MSSQLSERVER)     Online  SQLNODE02

# 3. Verify SQL Server is running
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "SELECT @@SERVERNAME, GETDATE()"

# 4. Check database state
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
SELECT name, state_desc FROM sys.databases ORDER BY name
"
```

`[SCREENSHOT: Cluster state after node failure]`

### 2.2 FCI Enters Failed State

**Symptoms:**
- SQL Server is not accessible
- Cluster Manager shows "Failed" state
- No automatic failover occurred

**Possible causes:**
- Both nodes went down at the same time
- Shared storage became unavailable
- SQL Server service crashed on both nodes
- Quorum was lost (if both nodes + witness go down)

**Actions:**

```powershell
# 1. Detailed cluster state check
Get-ClusterNode | Format-Table Name, State
Get-ClusterGroup | Format-Table Name, State, OwnerNode
Get-ClusterResource | Format-Table Name, State, ResourceType, OwnerGroup

# 2. If a live node exists and disks are accessible - try restarting
Start-ClusterGroup "SQL Server (MSSQLSERVER)"

# 3. If it does not start - check the detailed error
Get-ClusterResource | Where-Object State -eq "Failed" | Format-Table Name, State, ResourceType

# 4. Try restarting failed resources one by one
Get-ClusterResource | Where-Object State -eq "Failed" | ForEach-Object {
    Write-Host "Restarting: $($_.Name)" -ForegroundColor Yellow
    $_ | Start-ClusterResource
    Start-Sleep -Seconds 3
}
```

### 2.3 Shared Storage Failure

**Symptoms:**
- SQL Server stops
- "Physical Disk" resources are in Failed state
- Disk error messages in Event Log

**Actions:**

```powershell
# 1. Check disk state
Get-ClusterResource | Where-Object ResourceType -eq "Physical Disk" | Format-Table Name, State, OwnerGroup

# 2. If disks are not accessible:
# --> Check SAN / iSCSI connectivity
# --> LAB environment: check iSCSI Target on LAB-DC

# LAB: Check iSCSI session
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent

# LAB: Reconnect iSCSI (if disconnected)
Get-IscsiTarget | Where-Object IsConnected -eq $false | Connect-IscsiTarget

# 3. Bring disks back online
Get-ClusterResource | Where-Object {
    $_.ResourceType -eq "Physical Disk" -and $_.State -eq "Failed"
} | Start-ClusterResource

# 4. Restart SQL Server FCI
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
```

### 2.4 Quorum Lost

**Symptoms:**
- Entire cluster shuts down
- Event Log: "The cluster service is shutting down because quorum was lost"
- Both nodes enter Down state

**Actions:**

```powershell
# 1. Force Quorum start
# Run on ONE node (the one that is physically accessible)

# Force start cluster service
net stop clussvc
net start clussvc /fq

# WARNING: /fq = Force Quorum - cluster starts without quorum
# This is a TEMPORARY solution - quorum must be restored!

# 2. Check cluster state
Get-ClusterNode | Format-Table Name, State
Get-ClusterGroup | Format-Table Name, State, OwnerNode

# 3. Start SQL Server
Start-ClusterGroup "SQL Server (MSSQLSERVER)"

# 4. Restore quorum (File Share Witness - LAB)
Set-ClusterQuorum -NodeAndFileShareMajority "\\LAB-DC\ClusterWitness"

# 4b. Restore quorum (Cloud Witness - PRODUCTION)
# Set-ClusterQuorum -CloudWitness `
#     -AccountName "Vincofcisqlwitness" `
#     -AccessKey "<storage-key>"
```

---

## 3. Diagnostic Commands

### 3.1 Cluster Event Log

```powershell
# Last 20 cluster events
Get-WinEvent -LogName "Microsoft-Windows-FailoverClustering/Operational" -MaxEvents 20 |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap

# Errors and warnings only
Get-WinEvent -LogName "Microsoft-Windows-FailoverClustering/Operational" -MaxEvents 50 |
    Where-Object { $_.Level -le 3 } |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap
```

### 3.2 SQL Server Error Log

```powershell
# SQL Server error log - last 50 lines
Invoke-Sqlcmd -ServerInstance "SQLFCI01" -Query "
EXEC sp_readerrorlog 0, 1, NULL, NULL, NULL, NULL, 'DESC'
" | Select-Object -First 50 | Format-Table LogDate, ProcessInfo, Text -Wrap
```

### 3.3 Windows System Event Log

```powershell
# System events - last 1 hour
$startTime = (Get-Date).AddHours(-1)
Get-WinEvent -FilterHashtable @{
    LogName = 'System'
    Level = 1,2,3  # Critical, Error, Warning
    StartTime = $startTime
} -MaxEvents 30 | Format-Table TimeCreated, ProviderName, Message -Wrap
```

---

## 4. Escalation

| Level | Situation | Action |
|-------|-----------|--------|
| L1 - DBA | Node went down, automatic failover OK | Verify, restore failed node |
| L2 - DBA + Infra | FCI Failed, won't start | Storage/network check, manual restart |
| L3 - Vendor support | Quorum lost, full cluster shutdown | Engage Vendor remote support |
| L4 - Microsoft support | Unknown error, suspected data loss | Microsoft support ticket |

**Vendor remote support:** [VENDOR CONTACT DETAILS]
**Microsoft support:** Premier/Unified support ticket

---

## 5. Recovering the Failed Node

After the emergency is resolved and the FCI is running:

```powershell
# 1. Restart the failed node (if not already rebooted)
# Via RDP or ILO/IPMI

# 2. Start cluster service on the node (starts automatically, but if not):
Start-Service -Name ClusSvc

# 3. Wait for the node to join the cluster
# Check (from the other node):
Get-ClusterNode | Format-Table Name, State
# Expected: both nodes "Up"

# 4. Cluster validation (optional, but recommended after a major failure)
Test-Cluster -Node SQLNODE01,SQLNODE02 -Include "Inventory","Network","Storage"
```

---

## 6. Post-Incident Steps

After every emergency failover:

| # | Step | Responsible |
|---|------|-------------|
| 1 | Root cause analysis (RCA) documentation | DBA |
| 2 | Save Event Logs | DBA |
| 3 | Run cluster validation | DBA |
| 4 | Verify backups (last successful backup) | DBA |
| 5 | Performance check (see Performance Baseline) | DBA |
| 6 | Prepare incident report | DBA + Management |
| 7 | Plan necessary fixes/preventions | DBA + Infra |

---

## 7. Checklist (Emergency Checklist)

| # | Step | Done |
|---|------|------|
| 1 | Is the FCI accessible? (ping, SQL connection) | [ ] |
| 2 | Which node is active? | [ ] |
| 3 | Are both nodes Up? | [ ] |
| 4 | Are all databases ONLINE? | [ ] |
| 5 | Are shared disks accessible? | [ ] |
| 6 | Can clients connect? | [ ] |
| 7 | Are SQL Agent jobs running? | [ ] |
| 8 | Event Logs reviewed | [ ] |
| 9 | Communication sent (users, management) | [ ] |
| 10 | Incident report prepared | [ ] |
