# SQL Server FCI Storage Architecture
## LAB vs PRODUCTION Environment Comparison

**Date:** 2025-11-03
**Project:** SQL Server FCI Deployment

---

## Storage Requirements Overview

SQL Server FCI requires **TWO types of storage:**

1. **LOCAL Storage** (per-node, NOT shared)
   - Operating System (C:)
   - TempDB (T: - best practice!)

2. **SHARED Storage** (cluster disks, accessible from both nodes)
   - SQL Data files (D:)
   - SQL Log files (L:)
   - SQL Backups (D:\SQLBackup)

---

## LAB Environment Storage Architecture

### Physical/Virtual Infrastructure

```mermaid
graph TD
    DC["LAB-DC\nDomain Controller + iSCSI Target Server"]
    C["C:\\ — Operating System"]
    AD["Active Directory Domain Services"]
    DNS["DNS Server"]
    iSCSI["iSCSI Target Server"]
    Data["C:\\iSCSIVirtualDisks\\Data.vhdx\n10 GB"]
    Log["C:\\iSCSIVirtualDisks\\Log.vhdx\n10 GB"]

    DC --> C
    DC --> AD
    DC --> DNS
    DC --> iSCSI
    iSCSI --> Data
    iSCSI --> Log
```

### SQL Cluster Nodes (SQLNODE1, SQLNODE2)

```mermaid
graph TD
    subgraph Nodes ["SQLNODE1 / SQLNODE2 — VMware VMs"]
        subgraph SCSI0 ["SCSI Controller 0 — VMware Paravirtual"]
            C["SCSI 0:0 → C:\\ — Operating System\n~80 GB — LOCAL"]
            T["SCSI 0:1 → T:\\ — TempDB\n~50 GB — LOCAL per-node"]
        end
        iSCSI["iSCSI Initiator\niqn.1991-05.com.microsoft:lab-dc-sqlnode"]
    end

    subgraph Shared ["Shared Storage via iSCSI — LAB-DC"]
        D["LUN 0 → D:\\ — SQL Data + Backup\n~10 GB — SHARED"]
        L["LUN 1 → L:\\ — SQL Log\n~10 GB — SHARED"]
    end

    iSCSI --> D
    iSCSI --> L
```

**Key Points:**
- C: and T: are **LOCAL** (each node has its own)
- D: and L: are **SHARED** (both nodes see the SAME disks via iSCSI)
- iSCSI connection is over **network** (Ethernet)
- NO separate SCSI controller for shared disks (iSCSI presents as regular disk)

### LAB Deployment Steps

```powershell
# On LAB-DC:
cd f:\\FCI-ConfigBased\dc
.\DC-PrepareServer.ps1  # Creates iSCSI Target Server + virtual disks

# On BOTH SQLNODE1 and SQLNODE2:
cd f:\\FCI-ConfigBased\install
.\02-InitializeLocalDisks.ps1  # Initializes T: (TempDB, local)
.\03-InstallFailoverClustering.ps1
.\03a-ConnectISCSI.ps1  # ⚠️ Connects to iSCSI target on LAB-DC

# On SQLNODE1 ONLY:
.\04-InitializeSharedStorage.ps1  # Formats D: and L: (shared, ONCE!)
.\05-CreateCluster.ps1
.\06-AddSharedDisks.ps1  # Adds D: and L: to cluster resources
.\07-InstallFCI.ps1
```

---

## PRODUCTION Environment Storage Architecture

### Physical/Virtual Infrastructure

**Infrastructure Team Responsibilities:**
- VMware vSphere cluster with vSAN or shared VMFS datastore
- Sufficient storage capacity for SQL workload
- SSD storage for TempDB (recommended)
- Active Directory domain already configured

### SQL Cluster Nodes (SQLPROD01, SQLPROD02)

```mermaid
graph TD
    subgraph Nodes ["SQLPROD01 / SQLPROD02 — VMware VMs"]
        subgraph SCSI0 ["SCSI Controller 0 — VMware Paravirtual"]
            C["SCSI 0:0 → C:\\ — Operating System\n~200 GB — LOCAL"]
            T["SCSI 0:1 → T:\\ — TempDB\n~500 GB SSD — LOCAL per-node"]
        end
        subgraph SCSI1 ["SCSI Controller 1 — VMware Paravirtual\nSHARED — Multi-Writer Enabled"]
            D["SCSI 1:0 → D:\\ — SQL Data + Backup\n~4 TB — SHARED"]
            L["SCSI 1:1 → L:\\ — SQL Log\n~1 TB — SHARED"]
        end
    end
```

**Key Points:**
- SCSI Controller 0: LOCAL disks (C: OS, T: TempDB)
- SCSI Controller 1: SHARED disks (D: Data, L: Log)
- Multi-Writer flag MUST be enabled on shared VMDK files
- Both VMs attached to SAME VMDK files (shared storage)
- NO iSCSI needed (VMware datastore provides shared storage)

### PRODUCTION Deployment Steps

**Infrastructure Team Preparation (before Vendor deployment):**
1. Create 2 Windows Server 2019 VMs (SQLPROD01, SQLPROD02)
2. Add SCSI Controller 0 (local disks):
   - SCSI 0:0: C: (200 GB) - OS installed
   - SCSI 0:1: T: (500 GB) - TempDB (local, each VM has its own)
3. Add SCSI Controller 1 (shared disks):
   - Create shared VMDK: Data.vmdk (4 TB)
   - Create shared VMDK: Log.vmdk (1 TB)
   - Enable Multi-Writer on BOTH VMDK files
   - Attach BOTH VMDKs to BOTH VMs (SCSI 1:0 and SCSI 1:1)

**Vendor Deployment:**
```powershell
# On BOTH SQLPROD01 and SQLPROD02:
cd f:\\FCI-ConfigBased\install
.\00-FirstBoot.ps1
.\01-JoinDomain.ps1
.\02-InitializeLocalDisks.ps1  # Initializes T: (TempDB, local)
.\03-InstallFailoverClustering.ps1
# SKIP 03a-ConnectISCSI.ps1 (no iSCSI in production!)

# On SQLPROD01 ONLY:
.\04-InitializeSharedStorage.ps1  # Formats D: and L: (shared, ONCE!)
.\05-CreateCluster.ps1
.\06-AddSharedDisks.ps1  # Adds D: and L: to cluster resources
.\07-InstallFCI.ps1
.\08-OpenFirewall.ps1
.\09-InstallSQLCU.ps1  # (optional)
.\10-ConfigureCAU.ps1  # (optional)
```

---

## Storage Layout Comparison

| Component | LAB | PRODUCTION |
|-----------|-----|------------|
| **OS Disk** | C: (SCSI 0:0, 80 GB) | C: (SCSI 0:0, 200 GB) |
| **TempDB** | T: (SCSI 0:1, 50 GB) | T: (SCSI 0:1, 500 GB SSD) |
| **Data Disk** | D: (iSCSI LUN 0, 10 GB) | D: (SCSI 1:0, 4 TB shared VMDK) |
| **Log Disk** | L: (iSCSI LUN 1, 10 GB) | L: (SCSI 1:1, 1 TB shared VMDK) |
| **Shared Storage Backend** | iSCSI Target (LAB-DC) | VMware vSAN/VMFS datastore |
| **Connection Method** | iSCSI Initiator (network) | Direct SCSI attachment (virtual) |
| **Multi-Writer** | N/A (iSCSI handles it) | Required on VMDK files |

---

## Why TempDB Must Be Local (Best Practice)

**Problem with Shared TempDB:**
- Slower performance (network latency if iSCSI, or shared storage contention)
- Single point of failure (shared storage outage = both nodes down)
- Higher storage I/O on shared SAN

**Benefits of Local TempDB:**
- Faster performance (local SSD, no network overhead)
- Isolated failures (if Node1 TempDB disk fails, Node2 unaffected)
- Lower cost (can use cheaper local SSD vs expensive SAN)
- Microsoft best practice since SQL Server 2016+

**How it works in FCI:**
- Each node has its own T: drive with TempDB files
- When SQL FCI fails over to Node2, SQL Server automatically recreates TempDB on Node2's T: drive
- **No data loss risk** (TempDB is always temporary!)

---

## Common Misconceptions

### WRONG: "All FCI disks must be shared"

**Reality:** Only DATA and LOG disks must be shared. TempDB should be LOCAL.

### WRONG: "SCSI 1 is for iSCSI"

**Reality:**
- LAB: No separate SCSI controller for iSCSI (appears as regular disk)
- PRODUCTION: SCSI 1 is for shared VMDK (not iSCSI)

### WRONG: "iSCSI is used in production"

**Reality:**
- LAB: iSCSI simulates shared storage
- PRODUCTION: VMware shared VMDK (no iSCSI)

### WRONG: "Shared disks go on SCSI 0"

**Reality:**
- SCSI 0: Local disks (C: OS, T: TempDB)
- SCSI 1: Shared disks (D: Data, L: Log) - **PRODUCTION ONLY**
- LAB: Shared disks come via iSCSI (no separate SCSI controller)

---

## VMware Shared VMDK Configuration (PRODUCTION)

### Step 1: Create Shared VMDK Files

On vSphere host or via vCenter:

```bash
# Create Data disk (4 TB, thick provisioned eager zeroed for performance)
vmkfstools -c 4T -d eagerzeroedthick /vmfs/volumes/datastore1/SharedSQL/Data.vmdk

# Create Log disk (1 TB, thick provisioned eager zeroed)
vmkfstools -c 1T -d eagerzeroedthick /vmfs/volumes/datastore1/SharedSQL/Log.vmdk
```

### Step 2: Enable Multi-Writer on VMDK

Edit each VMDK's descriptor file (Data.vmdk, Log.vmdk):

```
# Add this line to each .vmdk descriptor file
scsi0:1.sharing = "multi-writer"
```

Or via PowerCLI:

```powershell
# Get VMs
$vm1 = Get-VM -Name "SQLPROD01"
$vm2 = Get-VM -Name "SQLPROD02"

# Get shared disk
$sharedDisk = Get-HardDisk -VM $vm1 | Where-Object {$_.Filename -like "*Data.vmdk"}

# Set multi-writer
$spec = New-Object VMware.Vim.VirtualMachineConfigSpec
$spec.extraConfig += New-Object VMware.Vim.OptionValue
$spec.extraConfig[0].key = "scsi1:0.sharing"
$spec.extraConfig[0].value = "multi-writer"
$vm1.ExtensionData.ReconfigVM($spec)
$vm2.ExtensionData.ReconfigVM($spec)
```

### Step 3: Attach to Both VMs

1. Add SCSI Controller 1 to both VMs (Paravirtual)
2. Add existing hard disk → select Data.vmdk
3. Add existing hard disk → select Log.vmdk
4. Verify Multi-Writer is enabled
5. Power on VMs

---

## Disk Sizing Recommendations

### LAB Environment

| Disk | Size | Purpose |
|------|------|---------|
| C: | 80 GB | OS + SQL binaries |
| T: | 50 GB | TempDB (local) |
| D: | 10 GB | SQL Data + Backup (shared) |
| L: | 10 GB | SQL Log (shared) |

**Total per node:** ~140 GB (80 + 50 local) + 20 GB shared (10 + 10)

### PRODUCTION Environment

| Disk | Size | Purpose | Storage Type |
|------|------|---------|--------------|
| C: | 200 GB | OS + SQL binaries + page file | Standard |
| T: | 500 GB | TempDB (local) | **SSD** |
| D: | 4 TB | SQL Data + Backup (shared) | SAN/vSAN |
| L: | 1 TB | SQL Log (shared) | SAN/vSAN |

**Total per node:** ~700 GB local (200 + 500) + 5 TB shared (4 + 1)

**Note:** Sizes vary based on database size, growth projections, and backup retention.

---

## Verification Commands

### Check Local Disks

```powershell
# List all volumes
Get-Volume | Format-Table DriveLetter, FileSystemLabel, Size, DriveType

# Expected output (PRODUCTION):
# DriveLetter FileSystemLabel  Size        DriveType
# C           OS               200 GB      Fixed
# T           SQL_TempDB       500 GB      Fixed (local SSD)
```

### Check Shared Cluster Disks

```powershell
# List cluster resources
Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

# Expected output:
# Name              State   OwnerNode   ResourceType
# Cluster Disk 1    Online  SQLPROD01   Physical Disk  (D: Data)
# Cluster Disk 2    Online  SQLPROD01   Physical Disk  (L: Log)
```

### Check Disk Ownership

```powershell
# From any cluster node
Get-ClusterSharedVolume

# Or for non-CSV disks
Get-ClusterResource -Name "Cluster Disk 1" | Get-ClusterParameter DiskIdGuid
```

---

## Summary

### LAB Environment

Uses **iSCSI** to simulate shared storage
Simpler setup (no VMware Multi-Writer configuration)
Good for learning and testing
Not production-ready (performance, reliability)

### PRODUCTION Environment

Uses **VMware shared VMDK** for true shared storage
Better performance (no iSCSI overhead)
Better reliability (SAN/vSAN redundancy)
Scalable to large databases

### Key Difference

| Aspect | LAB | PRODUCTION |
|--------|-----|------------|
| Shared Storage | iSCSI (network) | VMware shared VMDK (virtual SCSI) |
| Setup Complexity | Lower | Higher (Multi-Writer config) |
| Performance | Moderate | High |
| Connection Script | 03a-ConnectISCSI.ps1 | Not needed (VMware handles it) |

---

**Both environments use the SAME deployment scripts** - only the storage connection method differs!

