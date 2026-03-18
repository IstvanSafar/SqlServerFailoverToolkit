## Cluster Disks Offline After VM Restart / Server Reboot

### Applicability

| Storage Type | Applicable | Notes |
|--------------|------------|-------|
| **iSCSI** (LAB) | YES | All sections applicable, including iSCSI-specific troubleshooting |
| **Fibre Channel (FC)** | YES | iSCSI-specific sections (Solution 2 STEP 3) can be skipped |
| **SAN Storage** (Dell EMC, NetApp, Pure) | YES | iSCSI-specific sections can be skipped |
| **Storage Spaces Direct (S2D)** | YES | iSCSI-specific sections can be skipped |
| **Azure Shared Disks** | YES | iSCSI-specific sections can be skipped |

**Key Concept:** Cluster disk resource management (`Add-ClusterDisk`, `Start-ClusterResource`) is **identical** for all storage types. Only the **underlying connectivity method** differs (iSCSI vs FC vs S2D).

**iSCSI-specific Sections:**
- Solution 2 → STEP 3: Improving iSCSI Session Persistence
- Diagnostic STEP 4: Checking iSCSI Session Persistence

**For Fibre Channel / SAN environments**, replace the iSCSI diagnostics with:
- Check that HBA (Host Bus Adapter) drivers are loaded
- Check FC switch zoning configuration
- Check storage array LUN masking
- Check multipath I/O (MPIO) configuration

---

### Symptoms

**Symptom 1: SQL Server FCI Installation Shows "Available Storage Reserved" Error**

```
TITLE: SQL Server Failover Cluster Installation

The cluster group 'Available Storage' is reserved by the Windows Failover Cluster
and cannot be used as a SQL Server group.
```

- Cluster is running
- Nodes are in Up state
- SQL installation does not see the disks
- "Cluster Disk Selection" screen is empty

**Symptom 2: Cluster Disks Missing from Failover Cluster Manager**

```
Failover Cluster Manager
  → Cluster Name
    → Storage
      → Disks  <- EMPTY (no disks visible)
```

**Symptom 3: Disks Visible Locally but Not in Cluster**

```powershell
# Disks visible locally (Windows Disk Management):
Get-Disk | Where-Object { $_.BusType -in @('iSCSI', 'Fibre Channel', 'SAS') }

Number FriendlyName      OperationalStatus PartitionStyle BusType
------ ------------      ----------------- -------------- -------
2      MSFT Virtual HD   Offline           GPT            iSCSI
3      MSFT Virtual HD   Offline           GPT            iSCSI
4      MSFT Virtual HD   Offline           GPT            iSCSI

# For Fibre Channel SAN you may see:
# 2      DGC VRAID        Offline           GPT            Fibre Channel

# BUT the cluster has no disk resources:
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }
# (Returns nothing)
```

**Symptom 4: Shared Disks Offline in Server Manager**

```
Server Manager → File and Storage Services → Disks
Status: OFFLINE (red)

# Applies to: iSCSI, Fibre Channel, SAN storage
```

---

### Root Cause Analysis

This issue typically occurs when:

| Scenario | Description | When It Happens | Applicable To |
|----------|-------------|-----------------|---------------|
| **A) Disks Were Never Added to Cluster** | `06-AddSharedDisks.ps1` script **was never run** | Initial installation | **ALL storage types** |
| **B) Snapshot Rollback** | VM snapshot restored to a point **before** disks were added to cluster | LAB testing | **ALL storage types** |
| **C) Storage Connectivity Lost** | Storage connection was not persistent or failed to reconnect after reboot | After server reboot | **iSCSI**: Non-persistent session<br>**FC/SAN**: HBA driver issue, zoning problem<br>**S2D**: Node communication issue |
| **D) Cluster Service Failure** | Cluster service did not start or disks did not come online | After maintenance | **ALL storage types** |

---

### Diagnostic Steps

**STEP 1: Check Cluster State**

```powershell
# Check if cluster is running
Get-Cluster

# Check cluster nodes
Get-ClusterNode

# Expected:
# Name       State
# ----       -----
# NODE1      Up
# NODE2      Up
```

**STEP 2: Check Cluster Disk Resources**

```powershell
# List cluster disk resources
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

# Expected (if disks are in cluster):
# Name           State   OwnerNode   OwnerGroup
# ----           -----   ---------   ----------
# Cluster Disk 1 Online  NODE1       Available Storage
# Cluster Disk 2 Online  NODE1       Available Storage
# Cluster Disk 3 Online  NODE1       Available Storage

# If output is EMPTY → Disks are NOT in cluster (Root Cause A or B)
```

**STEP 3: Check Local Disk Visibility**

```powershell
# Check if shared disks are visible locally (all storage types)
Get-Disk | Where-Object { $_.BusType -in @('iSCSI', 'Fibre Channel', 'SAS') } |
    Format-Table Number, FriendlyName, OperationalStatus, PartitionStyle, BusType, @{Label="Size(GB)"; Expression={[math]::Round($_.Size / 1GB, 2)}}

# Expected (iSCSI LAB):
# Number FriendlyName      OperationalStatus PartitionStyle BusType Size(GB)
# ------ ------------      ----------------- -------------- ------- --------
# 2      MSFT Virtual HD   Online            GPT            iSCSI   11
# 3      MSFT Virtual HD   Online            GPT            iSCSI   12
# 4      MSFT Virtual HD   Online            GPT            iSCSI   13

# Expected (Fibre Channel SAN):
# Number FriendlyName      OperationalStatus PartitionStyle BusType         Size(GB)
# ------ ------------      ----------------- -------------- -------         --------
# 2      DGC VRAID         Online            GPT            Fibre Channel   5120
# 3      DGC VRAID         Online            GPT            Fibre Channel   1024
# 4      DGC VRAID         Online            GPT            Fibre Channel   2048

# If OperationalStatus = Offline → Root Cause C or D
```

**STEP 4: Check Storage Connectivity (Storage-Type Specific)**

**For iSCSI (LAB):**

```powershell
# Check iSCSI session state
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent

# Expected:
# TargetNodeAddress                                IsConnected IsPersistent
# -----------------                                ----------- ------------
# iqn.1991-05.com.microsoft:lab-dc-sqlnode-target True        True

# If IsPersistent = False → Root Cause C (iSCSI)
# If IsConnected = False → iSCSI connection lost
```

**For Fibre Channel / SAN (Production):**

```powershell
# Check HBA (Host Bus Adapter) state
Get-InitiatorPort | Format-Table NodeAddress, PortAddress, ConnectionType, OperationalStatus

# Expected:
# NodeAddress         PortAddress         ConnectionType OperationalStatus
# -----------         -----------         -------------- -----------------
# 20:00:00:25:b5:...  21:00:00:25:b5:...  Fibre Channel  Online

# Check storage targets
Get-StorageTarget | Format-Table FriendlyName, OperationalStatus

# Check MPIO configuration (if used)
Get-MSDSMSupportedHW
mpclaim -s -d  # Shows multipath disk configuration
```

**STEP 5: Run Diagnostic Script**

```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\DIAGNOSTIC-CheckClusterDisks.ps1

# This script checks all of the above and provides specific fix recommendations
```

---

### Solution 1: Disks Not Added to Cluster (Root Cause A or B)

**When to use:** The cluster has no disk resources, but disks are visible locally.

```powershell
# Run on the PRIMARY NODE ONLY (NODE1)
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\06-AddSharedDisks.ps1

# This script:
# 1. Identifies the shared disks (D:, L:, M:)
# 2. Adds them to the cluster (Add-ClusterDisk)
# 3. Brings them online (Start-ClusterResource)
# 4. Places them in the "Available Storage" group
```

**Verification:**

```powershell
# Check Failover Cluster Manager:
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode, OwnerGroup

# Expected:
# Name           State   OwnerNode   OwnerGroup
# ----           -----   ---------   ----------
# Cluster Disk 1 Online  NODE1       Available Storage
# Cluster Disk 2 Online  NODE1       Available Storage
# Cluster Disk 3 Online  NODE1       Available Storage
```

**Result:** The SQL Server installation will now see the disks on the "Cluster Disk Selection" screen.

---

### Solution 2: Shared Disks Offline (Root Cause C)

**When to use:** Cluster disk resources exist but are offline after a reboot.

**Applicable to:** ALL storage types (iSCSI, Fibre Channel, SAN)

**STEP 1: Bring Shared Disks Online**

```powershell
# Run on the PRIMARY NODE (current owner node)

# Identify offline shared disks (works for all storage types)
$offlineDisks = Get-Disk | Where-Object {
    $_.BusType -in @('iSCSI', 'Fibre Channel', 'SAS') -and $_.OperationalStatus -eq 'Offline'
}

Write-Host "$($offlineDisks.Count) offline disk(s) found" -ForegroundColor Yellow

# Bring each disk online
foreach ($disk in $offlineDisks) {
    Write-Host "Bringing disk $($disk.Number) online..." -ForegroundColor Cyan
    Write-Host "  FriendlyName: $($disk.FriendlyName)" -ForegroundColor Gray
    Write-Host "  BusType:      $($disk.BusType)" -ForegroundColor Gray

    Set-Disk -Number $disk.Number -IsOffline $false
    Set-Disk -Number $disk.Number -IsReadOnly $false
}

# Verification (all storage types)
Get-Disk | Where-Object { $_.BusType -in @('iSCSI', 'Fibre Channel', 'SAS') } |
    Format-Table Number, FriendlyName, BusType, OperationalStatus
```

**STEP 2: Bring Cluster Disk Resources Online**

```powershell
# Check cluster disk resource state
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode

# Bring offline cluster disk resources online
$offlineClusterDisks = Get-ClusterResource |
    Where-Object { $_.ResourceType -eq 'Physical Disk' -and $_.State -ne 'Online' }

foreach ($clusterDisk in $offlineClusterDisks) {
    Write-Host "Starting cluster resource: $($clusterDisk.Name)..." -ForegroundColor Cyan
    Start-ClusterResource -Name $clusterDisk.Name
}

# Verification
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode
```

**STEP 3: Improve Storage Connectivity Persistence (Prevent Future Issues)**

**⚠️ Storage-Type Specific — Choose the appropriate section below:**

---

**For iSCSI (LAB environments):**

```powershell
# Run on EVERY NODE (NODE1 and NODE2)

# Check current iSCSI session
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent

# If IsPersistent = False, reconnect with persistence:

# 1. Disconnect current session
Get-IscsiSession | Disconnect-IscsiSession -Confirm:$false

# 2. Reconnect with persistence flag
$target = Get-IscsiTarget
Connect-IscsiTarget -NodeAddress $target.NodeAddress -IsPersistent $true

# 3. Verify
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent

# Expected:
# TargetNodeAddress                                IsConnected IsPersistent
# -----------------                                ----------- ------------
# iqn.1991-05.com.microsoft:lab-dc-sqlnode-target True        True
```

**Alternative: Use Installation Script (iSCSI only)**

```powershell
# The 03a-ConnectISCSI.ps1 script already sets IsPersistent = True
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\03a-ConnectISCSI.ps1

# This ensures:
# 1. iSCSI Initiator service is running
# 2. Target portal is registered
# 3. Connection is PERSISTENT (survives reboot)
```

---

**For Fibre Channel / SAN (Production environments):**

Fibre Channel connections are **always persistent by design**. If disks are offline after a reboot, check:

```powershell
# Run on EVERY NODE

# 1. Check if HBA drivers are loaded
Get-InitiatorPort | Format-Table NodeAddress, OperationalStatus, ConnectionType

# If OperationalStatus != Online:
# - Check HBA firmware version
# - Update HBA drivers (Emulex, QLogic, etc.)
# - Contact storage vendor support

# 2. Check FC switch zoning (requires switch access)
# - Verify that server HBA WWPNs are zoned to storage array ports
# - Check if zoning was changed during maintenance

# 3. Check storage array LUN masking
# - Verify LUNs are still masked to the correct server
# - Contact storage admin if LUNs are missing

# 4. Check MPIO configuration (if multipath is used)
Get-MSDSMSupportedHW
mpclaim -s -d

# Check that each disk has multiple paths
Get-Disk | Where-Object { $_.BusType -eq 'Fibre Channel' } | ForEach-Object {
    $disk = $_
    Write-Host "Disk $($disk.Number): $($disk.FriendlyName)" -ForegroundColor Cyan
    Get-Disk -Number $disk.Number | Get-StorageSubSystem |
        Get-PhysicalDisk | Select-Object FriendlyName, OperationalStatus, PathCount
}

# 5. Rescan storage (safe operation)
Update-HostStorageCache
```

**Common Fibre Channel Issues:**

| Issue | Symptom | Solution |
|-------|---------|----------|
| Outdated HBA driver | Disks disappear after reboot | HBA firmware/driver update |
| FC switch zoning changed | Disks not visible | Restore zoning configuration |
| LUN masking changed | Some disks missing | Contact storage admin |
| Multipath failover | Disks briefly offline | Check MPIO policy (Least Queue Depth recommended) |

---

---

### Solution 3: Cluster Service Did Not Start

**When to use:** Cluster service does not start after reboot.

```powershell
# Check cluster service state
Get-Service ClusSvc

# If Status = Stopped:
Start-Service ClusSvc

# Wait for cluster to stabilize
Start-Sleep -Seconds 15

# Check nodes
Get-ClusterNode

# Check disk resources
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode
```

---

### Prevention: Post-Reboot Checklist

**After any VM restart or server reboot, verify:**

```powershell
# === Run on the PRIMARY NODE (NODE1) ===

# 1. Is the storage service running? (storage-type specific)
# For iSCSI:
Get-Service MSiSCSI  # Expected: Status = Running, StartType = Automatic
# For Fibre Channel: HBA drivers load at boot (no service to check)

# 2. Has storage connectivity been established? (storage-type specific)
# For iSCSI:
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent
# Expected: IsConnected = True, IsPersistent = True
# For Fibre Channel:
Get-InitiatorPort | Format-Table NodeAddress, OperationalStatus, ConnectionType
# Expected: OperationalStatus = Online

# 3. Are shared disks online? (ALL storage types)
Get-Disk | Where-Object { $_.BusType -in @('iSCSI', 'Fibre Channel', 'SAS') } |
    Format-Table Number, FriendlyName, BusType, OperationalStatus
# Expected: OperationalStatus = Online

# 4. Is the cluster service running?
Get-Service ClusSvc
# Expected: Status = Running

# 5. Are cluster nodes Up?
Get-ClusterNode
# Expected: State = Up (for all nodes)

# 6. Are cluster disk resources online?
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode
# Expected: State = Online, OwnerNode = NODE1 (or current owner)

# 7. Are drive letters accessible?
Get-Volume | Where-Object { $_.DriveLetter -in @('D','L','M') } |
    Format-Table DriveLetter, FileSystemLabel, HealthStatus
# Expected: HealthStatus = Healthy
```

**If all checks pass → The system is ready for SQL Server operations.**

---

### Why This Happens: Technical Deep Dive

#### Cluster Disk Resource Persistence

Windows Failover Clustering stores disk resource configuration in:

| Storage Location | What It Contains | Persistence |
|------------------|------------------|-------------|
| **Cluster Database** | `C:\Windows\Cluster\CLUSDB` (on each node) | Survives reboot |
| **Active Directory** | CNO, VCO computer objects | Survives reboot |
| **Cluster Registry** | `HKLM\Cluster` (synchronized between nodes) | Survives reboot |

**When `Add-ClusterDisk` is run:**
1. The disk GUID is saved to the cluster database (persistent)
2. A cluster resource is created in the "Available Storage" group (persistent)
3. The configuration is replicated to all nodes (persistent)

**After reboot:**
- The cluster **REMEMBERS** the disk configuration
- The cluster **EXPECTS** the disk to be available
- **IF the iSCSI session is not persistent** → disk not visible → cluster resource stays offline

#### iSCSI Session Persistence

| Connection Method | Persistence | Survives Reboot |
|-------------------|-------------|-----------------|
| `Connect-IscsiTarget -IsPersistent $false` | Non-persistent | NO |
| `Connect-IscsiTarget -IsPersistent $true` | Persistent | YES |

**Non-persistent session:**
- Connection drops on reboot
- Disks disappear from Disk Management
- Cluster disk resources cannot come online

**Persistent session:**
- Automatically reconnects on startup
- iSCSI Initiator service restores the session
- Disks appear in Disk Management
- Cluster disk resources come online automatically

**Best practice:** ALWAYS use `-IsPersistent $true` in production!

---

### Production Scenarios

#### Scenario 1: Planned Maintenance (Server Reboot)

**Before reboot:**
```powershell
# Check storage connectivity on EVERY node

# For iSCSI:
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected, IsPersistent
# If IsPersistent = False → FIX BEFORE REBOOTING!

# For Fibre Channel:
Get-InitiatorPort | Format-Table NodeAddress, OperationalStatus
# Expected: OperationalStatus = Online

# Check cluster disk resources are online
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode
# Expected: State = Online
```

**After reboot:**
```powershell
# Run the post-reboot checklist (see above)
# If anything fails → Use Solution 2 or Solution 3
```

#### Scenario 2: Unplanned Power Outage

**After power is restored:**
```powershell
# 1. Check storage infrastructure is online (storage-type specific)
# For iSCSI:
ping 192.168.48.10  # iSCSI target IP
# For Fibre Channel:
# - Check FC switches are online (requires switch access)
# - Check storage array is online (check array management interface)

# 2. Check cluster nodes have started
Get-ClusterNode
# Expected: All nodes State = Up

# 3. Check storage connectivity
# For iSCSI:
Get-IscsiSession | Format-Table TargetNodeAddress, IsConnected
# For Fibre Channel:
Get-InitiatorPort | Format-Table NodeAddress, OperationalStatus

# 4. Check disk resources
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' } |
    Format-Table Name, State, OwnerNode

# If disks are offline → Use Solution 2
```

#### Scenario 3: SQL Server FCI Installation

**If SQL installation shows "Available Storage reserved" error:**

```powershell
# 1. Run diagnostics
.\DIAGNOSTIC-CheckClusterDisks.ps1

# 2. If disks are missing from cluster → Use Solution 1
# 3. If disks are offline → Use Solution 2

# 4. Retry SQL installation
# Disks will now appear on the "Cluster Disk Selection" screen
```

---

### Related Documentation

**Scripts (Universal - All Storage Types):**
- **06-AddSharedDisks.ps1** - Add disks to cluster (works with iSCSI, FC, SAN, S2D)
- **DIAGNOSTIC-CheckClusterDisks.ps1** - Comprehensive diagnostic tool (all storage types)

**Scripts (iSCSI-specific - LAB ONLY):**
- **03a-ConnectISCSI.ps1** - Configure persistent iSCSI sessions (LAB environment)
- **DIAGNOSTIC-iSCSI-Troubleshoot.ps1** - iSCSI connectivity diagnostics (LAB environment)

**Microsoft Documentation:**
- [Multipath I/O (MPIO) Configuration](https://learn.microsoft.com/en-us/windows-server/storage/multipath-io/multipath-io)
- [Windows Failover Clustering with Fibre Channel](https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-cluster-overview)
- [Storage Spaces Direct Overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-overview)

---
