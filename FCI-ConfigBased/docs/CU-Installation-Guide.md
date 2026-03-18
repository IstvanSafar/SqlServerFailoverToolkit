# SQL Server 2019 FCI - Cumulative Update Installation Guide

**Created:** 2025-12-20
**Environment:** SQL Server 2019 Failover Cluster Instance (FCI)

---

## Preparation

### 1. Download the CU

**Recommended version:** SQL Server 2019 **CU28** or newer (August 2024)

**Download location:**
- https://learn.microsoft.com/en-us/sql/database-engine/install-windows/latest-updates-for-microsoft-sql-server

**Example filename:**
- `SQLServer2019-KB5037331-x64.exe` (CU28)

**Where to copy it:**
```
\\LAB-DC\SQLMedia\2019\x64\CU\
```
Or per config.ini: `SQLMediaPath\CU\`

---

### 2. Check Current State

**Node1 (SQLNODE01) - Run:**

```powershell
# Which node is the active owner?
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode -AutoSize

# Check SQL version
sqlcmd -S SQLFCI01 -Q "SELECT @@VERSION"
```

**Output:**
```
Name                     State  OwnerNode
----                     -----  ---------
SQL Server (MSSQLSERVER) Online SQLNODE01  <- This is the ACTIVE node
```

**Version example (RTM - no CU):**
```
Microsoft SQL Server 2019 (RTM) - 15.0.2000.5 (X64)
```

**Version example (CU28 installed):**
```
Microsoft SQL Server 2019 (RTM-CU28) - 15.0.4385.2 (X64)
```

---

## FCI CU Installation Order

**CRITICAL:** For FCI, the CU must be installed on **both nodes**, **passive node first!**

### Why This Order?

1. **Updating the passive node does not disrupt operation**
   - SQL is NOT running on this node → no downtime
   - Only updates the node's local SQL binaries

2. **After failover, the new active node is already running the CU**
   - Guarantees the same version runs on both nodes
   - Avoids version mismatch

3. **Update the original active node (now passive)**
   - No longer active → again no downtime
   - Both nodes end up on the same version

**Total downtime:** Only the failover duration (~1-5 minutes, with IFI enabled ~30-60 sec)

---

## Installation Steps (LAB Example)

### PHASE 1: Update Passive Node (Node2)

**Prerequisite:** Node1 is the active owner (SQL is running there)

**Node2 (SQLNODE02) - PASSIVE node:**

```powershell
# 1. Verify that Node2 is PASSIVE
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
# OwnerNode: SQLNODE01 <- Node2 is passive, OK!

# 2. Run the CU installer on Node2
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\09-InstallSQLCU.ps1

# 3. Wait for it to complete (10-30 minutes)
# Exit code: 0 or 3010 (reboot required)

# 4. If reboot is required (3010):
Restart-Computer -Force
# Wait for Node2 to restart and rejoin the cluster

# 5. Verify Node2 is Up again
Get-ClusterNode
# SQLNODE02: Up <- OK!
```

**Node2 now has CU28, but SQL is still running on Node1 (old version).**

---

### PHASE 2: Fail Over to Node2

**From Node1:**

```powershell
# Move SQL to Node2 (which already has CU28)
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node SQLNODE02

# Wait until it comes Online (without IFI: 5-10 min, with IFI: 30-60 sec)
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
# State: Online
# OwnerNode: SQLNODE02 <- Node2 is now active (with CU28!)

# Test the connection
sqlcmd -S SQLFCI01 -Q "SELECT @@VERSION"
# Output: "RTM-CU28" <- CU28 is active!
```

**Now Node2 is active (CU28), Node1 is passive (RTM).**

---

### PHASE 3: Update Active Node (Node1, now passive)

**Node1 (SQLNODE01) - now PASSIVE:**

```powershell
# 1. Verify that Node1 is PASSIVE
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
# OwnerNode: SQLNODE02 <- Node1 is passive, OK!

# 2. Run the CU installer on Node1
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\09-InstallSQLCU.ps1

# 3. Wait (10-30 minutes)

# 4. If reboot is required:
Restart-Computer -Force
# Wait for Node1 to restart

# 5. Verify Node1 is Up
Get-ClusterNode
# SQLNODE01: Up <- OK!
```

**Both nodes now have CU28!**

---

### PHASE 4: Failback to Node1 (Optional)

If you want Node1 to be active again:

```powershell
# From Node2 or Node1:
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node SQLNODE01

# Wait
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
# OwnerNode: SQLNODE01 <- Back to original
```

---

## Verification

**Verify the version on both nodes:**

```powershell
# On Node1:
Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQLServer\CurrentVersion"
# CurrentVersion: 15.0.4385.2 (CU28)

# On Node2:
Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQLServer\CurrentVersion"
# CurrentVersion: 15.0.4385.2 (CU28)

# From SQL:
sqlcmd -S SQLFCI01 -Q "SELECT @@VERSION"
# Microsoft SQL Server 2019 (RTM-CU28) - 15.0.4385.2
```

**Both nodes must have the SAME build number!**

---

## Troubleshooting

### CU Installation Fails

**Log location:**
```
C:\Program Files\Microsoft SQL Server\150\Setup Bootstrap\Log\
```

**Most common errors:**

1. **Node is not passive** → Fail over to the other node first
2. **Not enough disk space** → Free up ~2GB on the C: drive
3. **SQL service does not stop** → `Stop-ClusterGroup "SQL Server (MSSQLSERVER)"` manually

### Version Mismatch Between the Two Nodes

```powershell
# Node1 version
Invoke-Command -ComputerName SQLNODE01 -ScriptBlock {
    (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQLServer\CurrentVersion").CurrentVersion
}

# Node2 version
Invoke-Command -ComputerName SQLNODE02 -ScriptBlock {
    (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQLServer\CurrentVersion").CurrentVersion
}
```

**If they differ:**
- Re-run the CU installer on the node with the older version
- NEVER leave the two nodes on different versions!

---

## Quick Reference - Commands in Order

```powershell
# === PHASE 1: Update Node2 (passive) ===
# On Node2:
.\09-InstallSQLCU.ps1
# (If reboot needed: Restart-Computer -Force)

# === PHASE 2: Fail over to Node2 ===
# From Node1:
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node SQLNODE02
Get-ClusterGroup "SQL Server (MSSQLSERVER)"  # Wait: Online

# === PHASE 3: Update Node1 (now passive) ===
# On Node1:
.\09-InstallSQLCU.ps1
# (If reboot needed: Restart-Computer -Force)

# === PHASE 4: Verification ===
# From any node:
sqlcmd -S SQLFCI01 -Q "SELECT @@VERSION"
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
```

---

## Notes

### Downtime

**Total downtime:** ~1-10 minutes (only the failover duration)
- CU installations do NOT cause downtime (they run on passive nodes)
- With IFI enabled: downtime ~30-60 sec
- Without IFI: downtime ~5-10 minutes (TempDB init is slow)

### Production vs LAB

- **LAB:** Full process can be tested for realistic downtime measurement
- **PRODUCTION:** Requires a precise maintenance window (e.g. overnight)
- **ALWAYS** test in LAB first!

### CU Update Frequency

**Microsoft recommendation:**
- **Minimum:** Once a year (latest CU)
- **Recommended:** Every 6 months
- **Critical security fix:** Immediately

**Recommended practice:**
- After deployment: Apply latest CU immediately (CU28 currently)
- Afterwards: Coordinate with infrastructure team

---

**Version:** 1.0
**Author:** István Sáfár
**Approved by:** Infrastructure Team
