# VMware Workstation Batch Snapshot Guide

## Overview

Batch snapshot management for SQL FCI lab VMs (LAB-DC, SQLNODE1, SQLNODE2).

**Script**: `VMware-Snapshot-All.ps1`
**VMs**: LAB-DC, SQLNODE1, SQLNODE2
**Location**: `C:\SQLFCIToolkit\VMware-Snapshot-All.ps1`

---

## Quick Start

### Create Snapshot (all VMs):
```powershell
.\VMware-Snapshot-All.ps1
# Default name: Snapshot-YYYY-MM-DD-HHMM

# OR with custom name:
.\VMware-Snapshot-All.ps1 -SnapshotName "Before-Cluster"
```

### List Snapshots:
```powershell
.\VMware-Snapshot-All.ps1 -Action List
```

### Revert to Snapshot:
```powershell
.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Before-Cluster"
```

### Delete Snapshot:
```powershell
.\VMware-Snapshot-All.ps1 -Action Delete -SnapshotName "Old-Snapshot"
```

---

## Parameters

| Parameter | Values | Description | Required |
|-----------|--------|-------------|----------|
| `-Action` | Create, List, Revert, Delete | Action to perform | No (default: Create) |
| `-SnapshotName` | String | Snapshot name | No (auto-generated for Create) |
| `-IncludeMemory` | Switch | Include VM memory state | No (default: disk only) |

---

## Usage Examples

### **Phase-based snapshots (recommended):**

```powershell
# Phase 0: DC Setup
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase0-DC-Ready"

# Phase 1: Domain Join
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase1-Domain-Joined"

# Phase 2: Network Configured (2 NICs, NO teaming)
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase2-Network-Configured"

# Phase 3: Cluster Created
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase3-Cluster-Ready"

# Phase 4: FCI Installed
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase4-FCI-Complete"
```

### **Daily backup:**

```powershell
# Simple daily backup
.\VMware-Snapshot-All.ps1 -SnapshotName "Daily-$(Get-Date -Format 'yyyy-MM-dd')"
```

### **Clean state snapshot (VMs stopped):**

```powershell
# Stop VMs (graceful)
$vmrun = "C:\Program Files (x86)\VMware\VMware Workstation\vmrun.exe"
$vmPath = "D:\VMware-Lab"

& $vmrun stop "$vmPath\LAB-DC\LAB-DC.vmx" soft
& $vmrun stop "$vmPath\SQLNODE1\SQLNODE1.vmx" soft
& $vmrun stop "$vmPath\SQLNODE2\SQLNODE2.vmx" soft

Start-Sleep -Seconds 30

# Snapshot (clean state)
.\VMware-Snapshot-All.ps1 -SnapshotName "Clean-State"

# Start VMs
& $vmrun start "$vmPath\LAB-DC\LAB-DC.vmx"
& $vmrun start "$vmPath\SQLNODE1\SQLNODE1.vmx"
& $vmrun start "$vmPath\SQLNODE2\SQLNODE2.vmx"
```

---

## Memory vs Disk-Only Snapshots

| Type | Content | Speed | Size | Use Case |
|------|---------|-------|------|----------|
| **Disk-only** | Disk state only | Fast (10s) | Small | Clean shutdown, known state |
| **Memory** | Disk + RAM | Slow (30-60s) | Large | Running VMs, exact state |

**SQL FCI Recommendation:**
- **Disk-only** (default): Before major changes (stopped VMs)
- **Memory**: Running VMs, need exact recovery point

---

## Snapshot Naming Conventions

### **Good naming:**
```
✅ Phase2-NIC-Teaming-Complete
✅ Before-Cluster-Setup-2025-12-22
✅ Working-Config-After-Domain-Join
✅ Clean-State-SQL-Nodes-Ready
```

### **Bad naming:**
```
❌ snapshot1
❌ test
❌ backup
❌ 12-22 (ambiguous date format)
```

---

## Best Practices

### **1. Snapshot before critical operations:**

```powershell
# Before Cluster creation
.\VMware-Snapshot-All.ps1 -SnapshotName "Before-Cluster"

# Before SQL installation
.\VMware-Snapshot-All.ps1 -SnapshotName "Before-SQL-FCI"

# After successful milestone
.\VMware-Snapshot-All.ps1 -SnapshotName "Milestone-Cluster-Working"
```

### **2. Clean up old snapshots:**

```powershell
# List snapshots
.\VMware-Snapshot-All.ps1 -Action List

# Delete old snapshot
.\VMware-Snapshot-All.ps1 -Action Delete -SnapshotName "Old-Snapshot-Name"
```

### **3. Verify snapshot before risky operations:**

```powershell
# 1. Create snapshot
.\VMware-Snapshot-All.ps1 -SnapshotName "Safety-Snapshot"

# 2. Verify it exists
.\VMware-Snapshot-All.ps1 -Action List

# 3. Proceed with risky operation
# ... (your commands)

# 4. If something fails, revert:
.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Safety-Snapshot"
```

---

## Troubleshooting

### **Error: vmrun.exe not found**

**Solution:**
```powershell
# Edit script (line 12-15), update path:
$VMwareInstallPath = "C:\Program Files (x86)\VMware\VMware Workstation"
# OR
$VMwareInstallPath = "C:\Program Files\VMware\VMware Workstation"
```

### **Error: VM not found**

**Solution:**
```powershell
# Edit script (line 22-27), update VM paths:
$VMPath = "D:\VMware-Lab"  # Your VM directory
$VMs = @(
    @{Name="LAB-DC"; Path="$VMPath\LAB-DC\LAB-DC.vmx"},
    # ... etc
)
```

### **Snapshot creation slow**

**Reasons:**
- Large VM disks (normal)
- `-IncludeMemory` flag (slower but complete state)
- Disk I/O bottleneck

**Solutions:**
- Use disk-only snapshots (default, no `-IncludeMemory`)
- Stop VMs before snapshot (faster, cleaner)
- Close other disk-intensive applications

---

## Scheduled Snapshots (Automated)

### **Daily backup at 2 AM:**

```powershell
# Create scheduled task
$scriptPath = "C:\SQLFCIToolkit\VMware-Snapshot-All.ps1"
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""

$trigger = New-ScheduledTaskTrigger -Daily -At 2:00AM

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" `
    -LogonType ServiceAccount -RunLevel Highest

Register-ScheduledTask -TaskName "VMware-Lab-Daily-Snapshot" `
    -Action $action -Trigger $trigger -Principal $principal

# Verify
Get-ScheduledTask -TaskName "VMware-Lab-Daily-Snapshot"
```

### **Weekly cleanup (delete old snapshots):**

Create a cleanup script and schedule it.

---

## Recovery Scenarios

### **Scenario 1: Cluster setup failed, revert:**

```powershell
# Revert to before cluster creation
.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Before-Cluster"

# All VMs restored to pre-cluster state
# Start VMs and try again
```

### **Scenario 2: Network misconfiguration:**

```powershell
# Revert to working network config
.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Phase2-NIC-Teaming"

# Network restored to working state
```

### **Scenario 3: SQL FCI installation failed:**

```powershell
# Revert to before SQL installation
.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Before-SQL-FCI"

# Clean state, retry installation
```

---

## Snapshot Storage Management

### **Check snapshot sizes:**

```powershell
# List snapshot files
Get-ChildItem -Path "D:\VMware-Lab" -Recurse -Include "*.vmsd","*.vmsn" |
    Select-Object Name, Length, LastWriteTime |
    Sort-Object Length -Descending
```

### **Disk space considerations:**

- Each snapshot: ~1-5% of base disk size (initially)
- Grows with VM changes (delta files)
- Multiple snapshots: Can use significant space

**Recommendation:**
- Keep 2-3 critical snapshots
- Delete old snapshots regularly
- Monitor disk space (200GB+ free recommended)

---

## Integration with FCI Deployment

### **Recommended snapshot points:**

```powershell
# Phase 0: Initial setup complete
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase0-Initial-Setup"

# Phase 1: Domain joined
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase1-Domain-Joined"

# Phase 2: Network configured (2 standalone NICs)
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase2-Network-Configured"

# Phase 3: Cluster created
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase3-Cluster-Created"

# Phase 4: Shared storage configured
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase4-Storage-Ready"

# Phase 5: SQL FCI installed
.\VMware-Snapshot-All.ps1 -SnapshotName "Phase5-FCI-Complete"
```

---

## Summary

| Task | Command |
|------|---------|
| **Create snapshot** | `.\VMware-Snapshot-All.ps1 -SnapshotName "Name"` |
| **List snapshots** | `.\VMware-Snapshot-All.ps1 -Action List` |
| **Revert to snapshot** | `.\VMware-Snapshot-All.ps1 -Action Revert -SnapshotName "Name"` |
| **Delete snapshot** | `.\VMware-Snapshot-All.ps1 -Action Delete -SnapshotName "Name"` |
| **Create with memory** | `.\VMware-Snapshot-All.ps1 -SnapshotName "Name" -IncludeMemory` |

**Best Practice**: Snapshot before every major configuration change!

---

**Created**: 2025-12-22
**Project**: SQL FCI Migration - VMware Lab
**Author**: István Sáfár
