# Quorum Witness Types - Configuration Guide

**Last Updated**: 2025-12-23
**Version**: 1.1 (Clarification of Microsoft recommendations)

---

## Overview

The Windows Failover Cluster quorum mechanism ensures that the cluster is always in a consistent state and avoids "split-brain" scenarios. In a 2-node cluster, a **witness** resource provides the tie-breaking vote.

This document presents the **3 supported witness types** and their configuration within the toolkit.

---

## Comparison of Witness Types

| Feature | File Share Witness | Disk Witness | Cloud Witness |
|------------|-------------------|--------------|---------------|
| **Type** | SMB file share | Cluster disk | Azure Storage |
| **Location** | Domain Controller | iSCSI LUN 3 | Azure Cloud |
| **Size** | ~10 MB | 1 GB | Cloud-based |
| **Setup complexity** | Simple | Medium | Medium |
| **Network dependency** | Yes (SMB) | No | Yes (internet) |
| **Cost** | Free | Free | Minimal |
| **Recommended for LAB** | Yes (simpler) | Optional | No |
| **Recommended for Production** | Suitable | Recommended (with shared storage) | For Cloud |
| **VMware Workstation** | Works | Works | Not available |

---

## 1. File Share Witness (Default LAB Configuration)

### Overview
- **UNC Path**: `\\LAB-DC\SQLCLUSTER01-Witness`
- **Creation**: Automatic (`dc\03-CreateWitnessShare.ps1`)
- **QuorumType**: `NodeAndFileShareMajority`

### Pros
Simple setup (no extra disk required)
Fast configuration (ready in 5 minutes)
Perfect for LAB/test environments
**Fully suitable for production environments as well** (Microsoft supported)

### Cons
⚠️ DC/File Server availability required
⚠️ Dependency on SMB protocol

### Configuration (config.ini)

```ini
[Quorum]
QuorumType=NodeAndFileShareMajority
WitnessShare=\\LAB-DC\SQLCLUSTER01-Witness
```

### Usage

```powershell
# 1. Creation (on Domain Controller)
cd C:\SQLFCIToolkit\FCI-ConfigBased\dc
.\03-CreateWitnessShare.ps1

# 2. Set cluster quorum (on Node1)
cd ..\install
.\05-CreateCluster.ps1   # Automatically configures file share witness
```

---

## 2. Disk Witness (OPTIONAL - Microsoft recommendation for shared storage)

### Overview
- **iSCSI LUN**: LUN 3 (Data=LUN0, Log=LUN1, Backup=LUN2, Witness=LUN3)
- **Size**: 1 GB (default)
- **Creation**: Automatic (`dc\DC-PrepareServer.ps1`)
- **QuorumType**: `NodeAndDiskMajority`

### Pros
**Microsoft recommendation for shared storage (SAN/iSCSI)**
"Most resilient quorum option" (Microsoft)
Faster (no network dependency on SMB)
No DC/File Server dependency

### Cons
Extra disk required (~1 GB)
More complex VMware setup (4th iSCSI disk)

### VMware Workstation Pro Setup

**Automatic creation**: The `DC-PrepareServer.ps1` script automatically creates the witness disk if `QuorumType=NodeAndDiskMajority` is set!

```
LAB-DC (iSCSI Target):
  - C:\iSCSIVirtualDisks\Data.vhdx    (LUN 0, 11 GB)
  - C:\iSCSIVirtualDisks\Log.vhdx     (LUN 1, 12 GB)
  - C:\iSCSIVirtualDisks\Backup.vhdx  (LUN 2, 13 GB)
  - C:\iSCSIVirtualDisks\Witness.vhdx (LUN 3, 1 GB)  ← CREATED AUTOMATICALLY!
```

### Configuration (config.ini)

#### 1. Comment out the File Share Witness setting

```ini
[Quorum]
# ============================================================================
# OPTION 1: File Share Witness (default - simpler setup)
# ============================================================================
# QuorumType=NodeAndFileShareMajority
# WitnessShare=\\LAB-DC\SQLCLUSTER01-Witness

# ============================================================================
# OPTION 2: Disk Witness (optional - Microsoft recommendation for shared storage)
# ============================================================================
QuorumType=NodeAndDiskMajority
```

#### 2. (Optional) Customizable iSCSI settings

```ini
[iSCSI]
# ... existing settings ...

# OPTIONAL: Witness Disk (default values can be used)
WitnessDiskName=Witness.vhdx
WitnessDiskSizeGB=1
```

> **Note**: If `WitnessDiskName` and `WitnessDiskSizeGB` are not specified, default values (Witness.vhdx, 1 GB) will be used.

### Usage

```powershell
# 1. Modify config.ini (see above)

# 2. Run DC-PrepareServer.ps1 (on Domain Controller)
cd C:\SQLFCIToolkit\FCI-ConfigBased\dc
.\DC-PrepareServer.ps1
# The script automatically:
# - Creates Witness.vhdx (1 GB)
# - Adds it to LUN 3

# 3. Create cluster (on Node1)
cd ..\install
.\05-CreateCluster.ps1   # Starts with file share witness

# 4. Switch to disk witness (on Node1)
cd ..\optional
.\ConfigureQuorum.ps1    # Automatically configures disk witness
```

### Verification (PowerShell)

```powershell
# Query cluster quorum state
Get-ClusterQuorum

# Output (for Disk Witness):
# Cluster              : SQLCLUSTER01
# QuorumResource       : Cluster Disk 4  ← Witness disk (LUN 3)
# QuorumType           : NodeAndDiskMajority

# List cluster disks
Get-ClusterResource | Where-Object ResourceType -eq 'Physical Disk'

# Output:
# Name           State      OwnerNode
# ----           -----      ---------
# Cluster Disk 1 Online     SQLNODE01   (Data - LUN 0)
# Cluster Disk 2 Online     SQLNODE01   (Log - LUN 1)
# Cluster Disk 3 Online     SQLNODE01   (Backup - LUN 2)
# Cluster Disk 4 Online     SQLNODE01   (Witness - LUN 3) ← Quorum witness!
```

---

## 3. Cloud Witness

### Overview
- **Storage**: Azure Storage Account
- **QuorumType**: `CloudWitness`
- **Cost**: Minimal (blob storage usage)

### Pros
No local infrastructure required
Geo-redundant (Azure RA-GRS)
Ideal for Azure VMs

### Cons
Internet connection required
Azure subscription needed
Not available on VMware Workstation Pro (local LAB)

### Configuration (config.ini)

```ini
[Quorum]
QuorumType=CloudWitness
CloudWitnessAccountName=yourstorageaccount
CloudWitnessKey=XXXXXXXXXX...
```

### Usage

```powershell
# Create Azure Storage Account (on Azure Portal)
# ...

# Set cluster quorum
cd C:\SQLFCIToolkit\FCI-ConfigBased\optional
.\ConfigureQuorum.ps1
```

---

## ⚙️ Switching between File Share → Disk Witness

### Steps

#### 1. **Modify config.ini**

```ini
[Quorum]
# Disable File Share Witness
# QuorumType=NodeAndFileShareMajority
# WitnessShare=\\LAB-DC\SQLCLUSTER01-Witness

# Enable Disk Witness
QuorumType=NodeAndDiskMajority
```

#### 2. **Run DC-PrepareServer.ps1** (if not already done)

```powershell
# On Domain Controller
cd C:\SQLFCIToolkit\FCI-ConfigBased\dc
.\DC-PrepareServer.ps1
# Automatically creates Witness.vhdx (LUN 3)
```

#### 3. **Restart cluster nodes** (detect iSCSI disk)

```powershell
# Restart Node1 and Node2
Restart-Computer -Force
```

#### 4. **Add witness disk to the cluster** (on Node1)

```powershell
# Log in to Node1
cd C:\SQLFCIToolkit\FCI-ConfigBased\install

# Add witness disk
Get-Disk | Where-Object { $_.Size -eq 1GB -and $_.PartitionStyle -eq 'RAW' } |
    Initialize-Disk -PartitionStyle GPT -PassThru |
    New-Partition -UseMaximumSize |
    Format-Volume -FileSystem NTFS -NewFileSystemLabel "Witness" -Confirm:$false

# Add disk to cluster
$witnessDisk = Get-Disk | Where-Object { $_.FriendlyName -like "*Witness*" }
Add-ClusterDisk -InputObject "Disk $($witnessDisk.Number)"
```

#### 5. **Change Quorum** (on Node1)

```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\optional
.\ConfigureQuorum.ps1
# Automatically configures disk witness
```

#### 6. **Verification**

```powershell
Get-ClusterQuorum

# Output:
# Cluster              : SQLCLUSTER01
# QuorumResource       : Cluster Disk 4
# QuorumType           : NodeAndDiskMajority
```

---

## Troubleshooting

### Witness disk not visible in cluster

```powershell
# 1. Check iSCSI connection
Get-IscsiSession

# 2. Check disks
Get-Disk

# 3. iSCSI reconnection
Update-StorageProviderCache
Rescan-Disk
```

### File Share Witness errors

```powershell
# 1. Check share availability
Test-Path \\LAB-DC\SQLCLUSTER01-Witness

# 2. Check CNO permissions
Get-SmbShareAccess -Name SQLCLUSTER01-Witness
```

---

## Microsoft Official Recommendations (2025)

### Disk Witness
**Microsoft's stance:**
> "The disk witness is the **most resilient quorum option**. The disk witness is the **recommended quorum option when used with a shared storage high availability solution**, such as the failover cluster instance with Azure shared disks."

**Use case:**
- **Shared storage (SAN/iSCSI) environment** (like this project)
- Most reliable solution
- No external dependency (DC/File Server)

### File Share Witness
**Microsoft's stance:**
> "A file share witness is appropriate when a cloud witness can't be used... **or a disk witness can't be used because there aren't any shared drives** (for example, Storage Spaces Direct clusters, SQL Server Always On Availability Groups, or Exchange Database Availability Groups)."

**Use case:**
- **Storage Spaces Direct** (no shared storage)
- **SQL Always On Availability Groups** (nodes don't share disks)
- **Multisite clusters** (replicated storage)
- **Simpler setup** (faster configuration)

### Practical Considerations

**Both solutions are suitable for 2-node FCI:**
- **File Share Witness**: Simpler, faster setup, fully stable
- **Disk Witness**: More robust, Microsoft recommendation for shared storage

**Toolkit default:** `NodeAndFileShareMajority` (File Share Witness)
- Simpler setup (5 min vs 15 min)
- Less VMware configuration (3 disks vs 4 disks)
- Fully suitable for both LAB and production environments

**Optional switch:** `NodeAndDiskMajority` (Disk Witness) - follow the steps above if you want to follow the Microsoft recommendation for shared storage.

---

## Microsoft Documentation

### Official sources (2025):
- [Deploy a quorum witness for a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness)
- [What is a failover cluster quorum witness?](https://learn.microsoft.com/en-us/windows-server/failover-clustering/what-is-quorum-witness)
- [Configure a file share witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/file-share-witness)
- [Configure Cluster Quorum](https://learn.microsoft.com/en-us/windows-server/failover-clustering/manage-cluster-quorum)
- [Cloud Witness for Failover Cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-cloud-witness)

---

## Summary

| Environment | Recommended Witness Type | Reason |
|----------|----------------------|----------|
| **LAB (VMware Workstation)** | File Share Witness | Simple, fast setup, no extra disk required |
| **Production (on-premises, shared storage)** | File Share Witness OR Disk Witness | Both solutions are suitable; File Share is simpler, Disk is more robust (Microsoft recommendation) |
| **Production (no shared storage)** | File Share Witness | Disk witness is not an option (e.g., Storage Spaces Direct, Always On AG) |
| **Production (Azure)** | Cloud Witness | Geo-redundant, no local infrastructure required |

**Current toolkit configuration**: `NodeAndFileShareMajority` (File Share Witness)
- Fully suitable for both LAB and production environments
- Simpler setup, fewer steps
- **Optional switch**: `NodeAndDiskMajority` (Disk Witness) - if you want to follow the Microsoft recommendation for shared storage (see steps above)

---

**Author**: István Sáfár
**Original version**: 2025-11-05
**Update**: 2025-12-23 (Clarification of Microsoft recommendations)
**Project**: SQL FCI Migration Toolkit
