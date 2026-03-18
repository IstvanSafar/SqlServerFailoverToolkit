# SQL Server FCI Deployment Scripts

**Building a NEW SQL Server 2019 FCI from scratch**

This folder contains scripts for deploying a **brand new SQL Server Failover Cluster Instance (FCI)** in a lab or production environment.

---

## What's This For?

These scripts are for building a **completely new FCI cluster**, not for migration. Use this when:
- Setting up a new FCI in lab environment
- Building FCI infrastructure before migration
- Learning FCI deployment process
- Testing FCI configurations

**For migration scripts** (FCI → FCI), see: `../migration/`

---

## Prerequisites

Before you start:

### Hardware/Virtual Machines:
- **2 nodes** (SQLNODE1, SQLNODE2)
  - Windows Server 2016/2019/2022
  - Minimum 8GB RAM per node (16GB recommended)
  - 4 CPU cores per node
- **Shared storage** accessible from both nodes:
  - 2 shared disks (Data + Log) via iSCSI/SAN
  - 1 local disk per node (TempDB) - optional but recommended
- **Network**:
  - All nodes on same subnet
  - DNS resolution working
  - Static IP addresses for nodes

### Software:
- Windows Server installation media
- SQL Server 2019/2022 installation media
- SQL Server Cumulative Update (optional but recommended)

### Active Directory:
- Domain Controller available
- Domain accounts for SQL services will be created by scripts
- DNS configured

---

## Configuration

### 1. Edit `config.ini`

**ROOT config.ini** is at `f:\\FCI-ConfigBased\config.ini`

**LOCAL config.ini** is at `f:\\FCI-ConfigBased\install\config.ini`

The scripts use **hierarchical config merge**: Local config.ini overrides root config.ini values.

Key sections to configure:

```ini
[General]
DomainName=lab.local
DomainNetBIOS=LABDC

[Network]
Gateway=172.18.160.1
SubnetMask=255.255.240.0
DNS=172.18.171.53

[DomainController]
DCName=LAB-DC
DCIP=172.18.171.53

[Nodes]
Node1=SQLNODE1
Node1IP=172.18.171.54
Node2=SQLNODE2
Node2IP=172.18.171.55

[Cluster]
ClusterName=SQLFCI-CLUSTER
ClusterIP=172.18.171.56

[FCI]
FCIName=SQLFCI01
FCIIP=172.18.171.58
InstanceName=MSSQLSERVER

[Storage]
# 2 Shared Disks (iSCSI/SAN) + 1 Local Disk (per node)
SharedDataDrive=D
SharedLogDrive=L
LocalTempDBDrive=T

[SQLInstallation]
SQLVersion=2019
SQLEdition=Developer
SQLMediaPath=\\LAB-DC\SQLMedia\2019

[ServiceAccounts]
SQLServiceAccount=LAB\sqlsvc
SQLServicePassword=YourPasswordHere
```

**IMPORTANT:**
- `ClusterName` = Windows Failover Cluster name (CNO)
- `FCIName` = SQL Server FCI virtual network name (VCO) - **clients connect here**
- `ClusterIP` = Virtual IP for cluster
- `FCIIP` = Virtual IP for SQL FCI (**client connection endpoint**)
- `InstanceName` = MSSQLSERVER (default) or named instance

---

## Run Scripts with Automatic Logging — Generates Your Runbook

> **Always run deployment scripts through `Run-WithLogging.ps1`.**
> This is one of the most valuable features of the toolkit — it turns every execution into a permanent, timestamped runbook automatically.

Instead of calling scripts directly, wrap them:

```powershell
# Instead of:
.\03-InstallFailoverClustering.ps1

# Always use:
.\Run-WithLogging.ps1 .\03-InstallFailoverClustering.ps1
```

Arguments pass through transparently:

```powershell
.\Run-WithLogging.ps1 .\07-InstallFCI.ps1 -Phase CreateFCI
```

Each run creates a folder under `Logs\`:

```
Logs\
  └── 20260115_143022_03-InstallFailoverClustering\
      ├── transcript.log          ← Full session: every command, output, and user input
      ├── screenshot_start.png    ← Screenshot at start
      ├── screenshot_end.png      ← Screenshot at end
      └── screenshot_error.png    ← Screenshot on error (if any)
```

The `transcript.log` is your **as-built deployment runbook** — no manual documentation needed. It captures everything, including Read-Host prompts and your answers, so the full decision trail is preserved.

---

## Deployment Steps

### Phase 0: Domain Controller Preparation (LAB-DC)

Run on **LAB-DC** FIRST, before any node configuration:

```powershell
cd f:\\FCI-ConfigBased\dc

# Step 0: Configure Domain Controller (AD DS, DNS, iSCSI Target Server)
.\DC-PrepareServer.ps1
# This creates:
# - Active Directory domain (lab.local)
# - DNS Server
# - iSCSI Target Server with 2 virtual disks (Data, Log)
# - iSCSI targets for SQLNODE1 and SQLNODE2
# Reboot required after AD promotion

# Step 1: Create AD accounts (after DC setup and reboot)
.\01-CreateADAccounts.ps1
# Creates:
# - CNO (Cluster Name Object): SQLFCI-CLUSTER$
# - VCO (Virtual Computer Object): SQLFCI01$
# - Service accounts (sqlsvc, sqlagent)

# Step 2: Prepare SQL installation media share
.\02-PrepareSQLMedia.ps1

# Step 3: Create file share witness
.\03-CreateWitnessShare.ps1
```

---

### Phase 1: Node Preparation (Both Nodes)

Run on **BOTH SQLNODE1 and SQLNODE2**:

```powershell
cd f:\\FCI-ConfigBased\install

# Step 1: Configure node (network, hostname, firewall)
.\00-FirstBoot.ps1
# Reboot if required

# Step 2: Join domain
.\01-JoinDomain.ps1
# Reboot required

# Step 3: Initialize local disks (C:, T: for TempDB)
.\02-InitializeLocalDisks.ps1

# Step 4: Install Failover Clustering feature
.\03-InstallFailoverClustering.ps1
# Reboot if required

# Step 5: Connect to iSCSI shared storage
.\03a-ConnectISCSI.ps1
# ⚠️ CRITICAL: Run on BOTH nodes!
# Connects to iSCSI target on LAB-DC
```

**Note:** Steps 00-05 (including 03a) must be run on **BOTH nodes**!

---

### Phase 2: Shared Storage Setup (Node1 Only)

Run on **SQLNODE1 only**:

```powershell
# Initialize 2 shared storage disks (D: Data, L: Log)
.\04-InitializeSharedStorage.ps1

# This will:
# - Detect 2 RAW shared disks (iSCSI LUNs)
# - Initialize as GPT
# - Create partitions and format (NTFS, 64KB allocation)
# - Assign D: (Data) and L: (Log) drive letters
# - Create SQL folder structure:
#   D:\SQLData, D:\SQLTempDB, D:\SQLBackup
#   L:\SQLLog
```

**Verify from SQLNODE2:**
```powershell
# On SQLNODE2, verify shared disks are visible:
Get-Disk | Format-Table Number, FriendlyName, PartitionStyle, Size
Get-Volume | Where-Object {$_.DriveLetter -in 'D','L'}
dir D:\  # Should see SQLData, SQLTempDB, SQLBackup
dir L:\  # Should see SQLLog
```

**IMPORTANT:** Both nodes must see D: and L: drives!

**NOTE:** The script automatically creates the required SQL Server directories:
- `D:\SQLData`
- `D:\SQLTempDB`
- `D:\SQLBackup`
- `L:\SQLLog`

If you manually initialize disks instead of using this script, ensure these directories exist before running `07-InstallFCI.ps1`!

---

### Phase 3: Windows Cluster Creation (Node1 Only)

Run on **SQLNODE1** as **Domain Administrator**:

```powershell
cd F:\FCI-ConfigBased\install

# Create Windows Failover Cluster
.\05-CreateCluster.ps1

# This will:
# - Create cluster with both nodes
# - Assign cluster IP
# - Configure file share witness for quorum
#   (\\LAB-DC\SQLFCI-CLUSTER-Witness)
```

**Verify:**
```powershell
Get-Cluster
Get-ClusterNode
Get-ClusterQuorum
```

Expected output:
- Cluster: SQLFCI-CLUSTER
- Nodes: SQLNODE1, SQLNODE2 (both "Up")
- Quorum: FileShareWitness (\\LAB-DC\SQLFCI-CLUSTER-Witness)

**Verify in GUI:**
- Open Failover Cluster Manager (cluadmin.msc)
- Connect to SQLFCI-CLUSTER
- Verify both nodes are "Up"

---

### Phase 4: Add Shared Disks to Cluster (Node1 Only)

Run on **SQLNODE1**:

```powershell
# Add D: and L: drives to cluster
.\06-AddSharedDisks.ps1

# This will:
# - Find D: (Data) and L: (Log) shared disks
# - Add them as cluster resources
# - Bring them online
```

**Verify:**
```powershell
Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Physical Disk'}
```

Expected: 2 cluster disks (D: and L:) in "Online" state

**Verify in GUI:**
- Failover Cluster Manager → SQLFCI-CLUSTER → Storage → Disks
- Should see 2 disks: Cluster Disk 1 (D:), Cluster Disk 2 (L:)

---

### Phase 5: SQL Server FCI Installation

**IMPORTANT:** SQL FCI must be installed in **cluster-aware mode** using setup.exe!

#### 5a. Install SQL FCI on Node1 (Creates FCI)

Run on **SQLNODE1**:

```powershell
# Create SQL Server FCI on Node1
.\07-InstallFCI.ps1 -Phase CreateFCI

# This runs:
# setup.exe /ACTION=InstallFailoverCluster
# - Creates FCI named SQLFCI01
# - Assigns IP 172.18.171.58
# - Uses D: for data, L: for logs, T: for TempDB
# - Installs SQL Engine only
# - Takes 20-40 minutes
```

**Verify:**
```powershell
Get-ClusterGroup | Where-Object {$_.Name -like '*SQL*'}
# Should see "SQL Server (MSSQLSERVER)" group

# Test connection:
sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"
# Should return: SQLFCI01
```

#### 5b. Add Node2 to SQL FCI

Run on **SQLNODE2**:

```powershell
# Add Node2 to existing FCI
.\07-InstallFCI.ps1 -Phase AddNode

# This runs:
# setup.exe /ACTION=AddNode
# - Adds SQLNODE2 to existing FCI
# - Takes 10-20 minutes
```

**Verify:**
```powershell
Get-ClusterNode
# Both nodes should be "Up"

# Test failover:
Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node SQLNODE2
# FCI should move to Node2

# Verify connection still works:
sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"
# Should still return: SQLFCI01 (not SQLNODE2!)
```

---

### Phase 6: Firewall Configuration (Both Nodes)

Run on **BOTH SQLNODE1 and SQLNODE2**:

```powershell
# Open firewall ports for SQL Server FCI
.\08-OpenFirewall.ps1

# This will open:
# - 1433 (TCP) - SQL Server Engine
# - 1434 (UDP) - SQL Browser Service
# - 1434 (TCP) - Dedicated Admin Connection (DAC)
# - 135 (TCP) - RPC Endpoint Mapper
# - 445 (TCP) - SMB (File Sharing)
# - Cluster communication ports
```

**Test connectivity from client:**
```powershell
Test-NetConnection -ComputerName SQLFCI01 -Port 1433
sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"
```

---

### Phase 7: SQL Cumulative Update (Optional)

Run on **CURRENT FCI OWNER NODE**:

```powershell
# Apply latest CU
.\09-InstallSQLCU.ps1

# This will:
# - Install CU on current node
# - Automatically fail over to other node
# - Install CU on other node
# - Fail back to original owner
```

---

## Complete Deployment Order

### Phase 0 - On LAB-DC (Domain Controller):
```powershell
cd f:\\FCI-ConfigBased\dc
.\DC-PrepareServer.ps1              # AD DS, DNS, iSCSI Target Server
# Reboot after AD promotion
.\01-CreateADAccounts.ps1          # CNO, VCO, service accounts
.\02-PrepareSQLMedia.ps1           # SQL installation media share
.\03-CreateWitnessShare.ps1        # File share witness
```

### Phase 1 - On BOTH Nodes (SQLNODE1 + SQLNODE2):
```powershell
cd f:\\FCI-ConfigBased\install
.\00-FirstBoot.ps1                 # Network, hostname, basic config
.\01-JoinDomain.ps1                # Domain join (reboot required)
.\02-InitializeLocalDisks.ps1      # F: for TempDB (local per-node)
.\03-InstallFailoverClustering.ps1 # Failover Clustering feature
.\03a-ConnectISCSI.ps1             # Connect to iSCSI target (CRITICAL!)
```

### Phase 2 - On SQLNODE1 Only:
```powershell
.\04-InitializeSharedStorage.ps1   # Format D: and L: shared disks
.\05-CreateCluster.ps1             # Create Windows Failover Cluster
.\06-AddSharedDisks.ps1            # Add D: and L: to cluster resources
.\07-InstallFCI.ps1 -Phase CreateFCI  # Install SQL FCI on Node1
```

### Phase 3 - On BOTH Nodes (SQLNODE1 + SQLNODE2):
```powershell
.\08-OpenFirewall.ps1              # Open SQL Server firewall ports
```

### Phase 4 - On SQLNODE2 Only:
```powershell
.\07-InstallFCI.ps1 -Phase AddNode # Add Node2 to existing FCI
```

### Phase 5 - On Current FCI Owner (Either Node):
```powershell
.\09-InstallSQLCU.ps1              # SQL Cumulative Update (optional)
.\10-ConfigureCAU.ps1              # Cluster-Aware Updating (optional)
```

### Post-Installation - On LAB-DC (After SQL FCI Installed):
```powershell
cd f:\\FCI-ConfigBased\dc
.\05-RegisterSPNs.ps1              # Register SPNs for Kerberos authentication
```

---

## Troubleshooting

### Shared disks not visible on Node2
```powershell
# Bring disks online:
Get-Disk | Where-Object {$_.OperationalStatus -eq 'Offline'} | Set-Disk -IsOffline $false
```

### Cluster validation fails
```powershell
# Run cluster validation test:
Test-Cluster -Node SQLNODE1,SQLNODE2

# Check results:
# C:\Windows\Cluster\Reports\Validation Report*.html
```

### SQL FCI setup fails
- Check: `C:\Program Files\Microsoft SQL Server\*\Setup Bootstrap\Log\Summary.txt`
- Verify cluster disks are online
- **CRITICAL:** Verify all cluster disks are owned by current node:
  ```powershell
  Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Physical Disk'} | Format-Table Name, OwnerNode
  # If disks are on wrong node:
  Move-ClusterResource -Name "Cluster Disk X" -Node SQLNODE1
  ```
- Verify service account has permissions on D:, L:, T: drives
- Check firewall allows SQL ports (1433, 1434)

### Quorum issues
```powershell
# Check quorum:
Get-ClusterQuorum

# Manually set file share witness:
Set-ClusterQuorum -FileShareWitness "\\LAB-DC\SQLFCI-CLUSTER-Witness"
```

---

## Optional: Change Quorum Type

If you want to use **Disk Witness** instead of File Share Witness:

```powershell
# Edit config.ini:
[Quorum]
QuorumType=NodeAndDiskMajority

# Run optional script:
..\optional\ConfigureQuorum.ps1

# This will:
# - Use first cluster disk as witness
# - Configure Node and Disk Majority quorum
```

**Note:** Only run this if you want to change from the default File Share Witness!

---

## Post-Installation

After FCI is deployed:

1. **Create test database:**
   ```sql
   CREATE DATABASE TestDB;
   GO
   ```

2. **Test failover:**
   ```powershell
   Move-ClusterGroup "SQL Server (MSSQLSERVER)" -Node SQLNODE2
   ```

3. **Verify connection after failover:**
   ```powershell
   sqlcmd -S SQLFCI01 -Q "SELECT DB_NAME()"
   # Should still connect and show TestDB
   ```

4. **Configure SQL Server:**
   - Max server memory
   - Cost threshold for parallelism
   - Backup compression
   - See: `..\migration\README.md` for post-config scripts

5. **Setup monitoring/alerting**
6. **Document IP addresses and accounts**
7. **Test disaster recovery procedures**

---

## Next Steps

Once FCI is deployed, you can:

1. **Migrate databases** from old FCI using `../migration/` scripts
2. **Setup maintenance plans** (backups, index maintenance)
3. **Configure alerts** and monitoring
4. **Test failover scenarios**
5. **Document runbooks**

---

## Related Documentation

- `../migration/README.md` - FCI → FCI migration scripts
- `../docs/CONFIG-TEMPLATES.md` - Configuration examples
- `../docs/DNS-SWITCH-STRATEGY.md` - Migration cutover strategy
- `../utils/` - Troubleshooting and validation tools

---

## Support

For issues or questions, check:
- Script comments (each script has detailed header)
- Troubleshooting section above
- SQL Server setup logs: `C:\Program Files\Microsoft SQL Server\*\Setup Bootstrap\Log\`

---

**Last Updated:** 2025-11-01
**Author:** István Sáfár
