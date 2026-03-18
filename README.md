# SQL Server FCI Deployment & Migration Toolkit

A config-driven PowerShell automation toolkit for deploying and migrating SQL Server Failover Cluster Instances (FCI) on Windows Server 2019/2022.

This toolkit is actively used in **SQL Server consulting engagements** — not a theoretical exercise. Every script, runbook, and configuration pattern here has been validated in real production migrations. The repository includes **real-world examples**: actual source assessments, completed failover test reports, and deployment logs from live customer projects.

It covers the complete lifecycle: greenfield FCI deployment, FCI-to-FCI version upgrade migration, DNS cutover, and ongoing operational runbooks.

Every deployment script is designed to be run through [`Run-WithLogging.ps1`](#automatic-runbook-generation-with-run-withlogging), which automatically captures a full transcript of each session — turning every execution into a timestamped, as-built runbook with zero extra effort.

> **Before you start — check for certificate-mapped logins:**
> Any time databases are restored to a new SQL Server instance — whether that is a fresh FCI deployment, a migration, or a version upgrade — logins mapped to certificates (`CREATE LOGIN ... FROM CERTIFICATE ...`) must be handled manually. The standard Microsoft `sp_help_revlogin` script silently skips them. Databases restore successfully and look healthy, but certificate-signed modules fail at runtime with cryptic permission errors.
> Run this on the **source** before doing anything else:
> ```sql
> SELECT sp.name AS login_name, c.name AS certificate_name, c.subject, c.expiry_date
> FROM sys.server_principals sp
> JOIN sys.certificates c ON sp.sid = c.sid
> WHERE sp.type = 'C'
>   AND sp.name NOT LIKE '##%';
> ```
> If this returns rows, see the [certificate-mapped logins](#step-2--export-server-objects) section for the full procedure.

---

## Table of Contents

- [Overview](#overview)
- [When to Use This Toolkit](#when-to-use-this-toolkit)
- [Architecture](#architecture)
- [Project Structure](#project-structure)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Phase 0 – Domain Controller & Infrastructure Setup](#phase-0--domain-controller--infrastructure-setup)
- [Phase 1 – Node Preparation](#phase-1--node-preparation)
- [Phase 2 – Cluster & FCI Deployment](#phase-2--cluster--fci-deployment)
- [Phase 3 – Post-Install Configuration](#phase-3--post-install-configuration)
- [FCI-to-FCI Migration](#fci-to-fci-migration)
- [DNS Cutover Strategy](#dns-cutover-strategy)
- [Kerberos & SPN](#kerberos--spn)
- [Configuration Reference](#configuration-reference)
- [Utilities & Monitoring](#utilities--monitoring)
- [VMware Lab Setup](#vmware-lab-setup)
- [Optional Features](#optional-features)
- [Troubleshooting](#troubleshooting)

---

## Overview

This toolkit automates the deployment of a 2-node SQL Server FCI on shared storage and the migration from an older FCI (SQL 2014/2016/2017) to a new one (SQL 2019/2022).

**Key characteristics:**

| Property | Value |
|----------|-------|
| Downtime at cutover | 30–60 minutes |
| Client changes required | None (DNS A-record switch) |
| Storage model | Shared SAN (iSCSI or FC) |
| Networking mode | VNN (Virtual Network Name) |
| HA scope | Instance-level (logins, jobs, linked servers failover automatically) |
| Quorum options | Cloud Witness, Disk Witness, File Share Witness |
| Service accounts | Standard domain account or gMSA |

> **VNN vs DNN:** This toolkit uses VNN (Virtual Network Name), which is the standard on-premises FCI configuration. DNN (Distributed Network Name) is an Azure-specific optimization that eliminates the Azure Load Balancer requirement and is not needed on-premises.

---

## When to Use This Toolkit

**Use this toolkit when:**
- You have shared storage (SAN) available on the target environment
- VMware storage replication is not an option (licensing, vendor constraints)
- You prefer a simple, low-risk migration over Always On AG complexity
- Your applications connect via FCI virtual name (connection strings unchanged)
- Instance-level HA is sufficient — no automatic cross-site failover required

**Do not use this toolkit when:**
- You require automatic geo-failover across sites
- No shared storage is available on the target

**FCI vs Always On AG — the short version:**

| Aspect | FCI → FCI (this toolkit) | FCI → AG |
|--------|--------------------------|----------|
| Complexity | Low | High |
| Downtime at cutover | 30–60 min | 4–8 hours |
| Server object import | Once | Twice (per replica) |
| Ongoing sync scripts | Not needed | Required |
| Storage requirement | Shared SAN | Local disks |
| Cross-site DR | Manual | Automatic |

---

## Architecture

### Network Design

```mermaid
graph TB
    Clients["🖥️ Clients (100-200 machines)\nServer=SQLFCI01;Database=..."]

    subgraph FCI ["SQL Server Failover Cluster"]
        VIP["SQLFCI01\n(Virtual IP — client endpoint)"]

        subgraph N1 ["SQLNODE01"]
            N1_NIC1["NIC1: Client + iSCSI\n(IP + Gateway + DNS)"]
            N1_NIC2["NIC2: Cluster Heartbeat\n(IP only — no gateway)"]
        end

        subgraph N2 ["SQLNODE02"]
            N2_NIC1["NIC1: Client + iSCSI\n(IP + Gateway + DNS)"]
            N2_NIC2["NIC2: Cluster Heartbeat\n(IP only — no gateway)"]
        end
    end

    subgraph SAN ["Shared Storage (SAN — iSCSI / FC)"]
        D["D:\\ SQL Data"]
        L["L:\\ SQL Log"]
        M["M:\\ SQL Backup"]
    end

    Clients --> VIP
    VIP --> N1
    VIP --> N2
    N1_NIC2 <--> N2_NIC2
    N1_NIC1 --> SAN
    N2_NIC1 --> SAN
```

### Storage Layout

| Drive | Type | Purpose | Production size | Lab size |
|-------|------|---------|----------------|---------|
| `C:\` | Local | OS | 100 GB | 60 GB |
| `D:\` | Shared (cluster) | SQL data files | 5 TB | 10 GB |
| `L:\` | Shared (cluster) | SQL log files | 1 TB | 10 GB |
| `M:\` | Shared (cluster) | SQL backups | 2 TB | 10 GB |
| `T:\` | Local (per node) | TempDB | 500 GB | 50 GB |

TempDB on a **local disk per node** is a SQL Server best practice — it eliminates shared storage I/O contention and allows independent sizing.

### Dual NIC Configuration

```mermaid
graph LR
    subgraph SQLNODE ["SQLNODE01 / SQLNODE02"]
        NIC1["NIC1 — Ethernet0\nClient traffic + iSCSI\nIP + Gateway + DNS"]
        NIC2["NIC2 — Ethernet1\nCluster Heartbeat only\nIP only — no gateway, no DNS"]
    end

    ClientNet["Client Network\n+ iSCSI Storage"]
    HeartbeatNet["Cluster Heartbeat Network\n(node-to-node only)"]

    NIC1 <--> ClientNet
    NIC2 <--> HeartbeatNet
```

Two network adapters per node are required for cluster validation without warnings:

- **NIC1** (`Ethernet0`): Client traffic + iSCSI storage access. Has gateway and DNS.
- **NIC2** (`Ethernet1` / `Cluster-Heartbeat`): Cluster heartbeat only. No gateway, no DNS, static IP.

### Quorum Options

| Type | When to Use |
|------|-------------|
| `CloudWitness` | Azure subscription available — recommended for production |
| `NodeAndDiskMajority` | Dedicated witness disk on shared storage |
| `NodeAndFileShareMajority` | File share on DC — simple lab default |

---

## Project Structure

```
FCI-ConfigBased/
├── config.ini                        # Root configuration — edit this first
├── config-vmware.ini                 # VMware Workstation lab overrides
├── ConfigHelper.psm1                 # PowerShell INI file reader module
├── Run-NextStep.ps1                  # Interactive deployment orchestrator
├── Setup-RemoteExecution.ps1         # PSRemoting and deployment share setup
│
├── dc/                               # Domain Controller scripts
│   ├── DC-PrepareServer.ps1          # Install AD DS, DNS, iSCSI target
│   ├── 00-CreateOUStructure.ps1      # Create AD OU hierarchy
│   ├── 01-CreateADAccounts.ps1       # Create SQL service accounts / gMSA
│   ├── 02-PrepareSQLMedia.ps1        # Stage SQL Server media on share
│   ├── 03-CreateWitnessShare.ps1     # Create file share witness
│   ├── 04-SwitchDNSRecord.ps1        # DNS A-record cutover (migration)
│   ├── 05-RegisterSPNs.ps1           # Register SPNs for Kerberos auth
│   ├── 06-GrantCNO-CreateComputerObjects.ps1  # Grant CNO rights in AD
│   ├── 07-InstallWSUS.ps1            # Optional: install WSUS server
│   ├── Set-DNS-TTL.ps1               # Reduce DNS TTL before cutover
│   ├── VMware-Check-SCSI-Sharing.ps1 # Verify SCSI bus sharing mode
│   └── VMware-Fix-MultiWriter.ps1    # Fix VMware multi-writer disk setting
│
├── install/                          # FCI deployment scripts (ordered)
│   ├── config.ini                    # Deployment-specific config overrides
│   ├── 00-FirstBoot.ps1              # Rename computer, set static IP
│   ├── 00-VerifyDiskLayout.ps1       # Verify disk layout before proceeding
│   ├── 01-JoinDomain.ps1             # Join Active Directory domain
│   ├── 02-InitializeLocalDisks.ps1   # Format and label local disks (T:)
│   ├── 03-InstallFailoverClustering.ps1  # Install Windows Failover Clustering
│   ├── 03a-ConnectISCSI.ps1          # Connect to iSCSI target
│   ├── 03b-ResetDisksToRAW.ps1       # Reset disks to RAW (lab reset utility)
│   ├── 04-InitializeSharedStorage.ps1  # Format and label shared disks
│   ├── 05-CreateCluster.ps1          # Create Windows Failover Cluster
│   ├── 05a-ConfigureClusterNetworks.ps1  # Rename and configure cluster NICs
│   ├── 06-AddSharedDisks.ps1         # Add shared disks to cluster
│   ├── 07-InstallFCI.ps1             # Install SQL Server FCI (Phase CreateFCI / AddNode)
│   ├── 08-OpenFirewall.ps1           # Configure Windows Firewall rules
│   ├── 09-InstallSQLCU.ps1           # Install SQL Server Cumulative Update
│   ├── 10-ConfigureCAU.ps1           # Set up Cluster-Aware Updating
│   ├── 11-ConfigureSQLPerformance.ps1  # Apply SQL Server performance settings
│   └── diag/                         # Diagnostic and fix scripts
│
├── migration/                        # FCI-to-FCI migration scripts
│   ├── config.ini                    # Migration-specific overrides (source/target)
│   ├── 00-AssessSourceFCI-v2.ps1     # Assess source FCI before migration
│   ├── 02-ExportServerObjects.ps1    # Export logins, jobs, linked servers
│   ├── 03-ExportSSISPackages.ps1     # Export SSIS packages
│   ├── 04-CutoverToNewFCI.ps1        # Orchestrate production cutover
│   ├── 05-ImportServerObjects.ps1    # Import server objects to new FCI
│   ├── 06-ImportSSISPackages.ps1     # Import SSIS packages
│   └── 07-Validation.ps1             # Post-migration validation
│
├── optional/                         # Optional / situational scripts
│   ├── ConfigureQuorum.ps1           # Change quorum type post-deployment
│   ├── Setup-AzureCloudWitness.ps1   # Configure Azure Cloud Witness
│   ├── Migrate-ToCloudWitness.ps1    # Migrate from disk/fileshare to cloud witness
│   ├── Fix-SPNForDNSCutover.ps1      # Fix SPNs after DNS cutover
│   ├── Practice-DNSCutover.ps1       # Lab practice run of DNS cutover
│   ├── Test-DNSCutover-RealNames.ps1 # Verify DNS cutover with production names
│   ├── Quick-SPN-Check.ps1           # Fast SPN verification
│   ├── Generate-SQLServerCertificate.ps1  # Generate TLS certificate for SQL
│   ├── Install-SqlServerModule.ps1   # Install dbatools / SqlServer module
│   └── Remove-QuorumDisk.ps1         # Remove disk witness from cluster
│
├── utils/                            # Validation and utility scripts
│   ├── Validate-Config.ps1           # Validate config.ini before deployment
│   ├── Validate-FCI-Config.ps1       # Validate FCI-specific config values
│   ├── Validate-FCI-Server.ps1       # Validate server state post-deployment
│   ├── Check-ClusteringFeature.ps1   # Check Windows clustering feature status
│   ├── Check-DomainStatus.ps1        # Check domain join and DNS resolution
│   ├── Check-SQLVersion.ps1          # Report installed SQL Server version/CU
│   ├── Check-VirtualIPs.ps1          # Verify cluster and FCI virtual IPs
│   ├── Check-ReverseLinkedServers.ps1  # Find linked servers pointing at source FCI
│   ├── Edit-Config.ps1               # Interactive config.ini editor
│   ├── Fix-ClusterConnectivity.ps1   # Fix cluster network connectivity issues
│   ├── Fix-NetworkConfig.ps1         # Fix NIC configuration issues
│   ├── Test-ClusterConnectivity.ps1  # Test cluster node-to-node connectivity
│   ├── TEST-DiskPerformance-4k-vs-64k.ps1  # Disk I/O benchmark tool
│   ├── Test-DNSSwitch-HostsFile.ps1  # Simulate DNS cutover via hosts file
│   ├── Troubleshoot-Network.ps1      # Network diagnostics
│   └── monitoring/                   # Monitoring scripts
│       ├── Check-FCIHealth.ps1       # FCI health check
│       ├── Dashboard-FCIMonitoring.ps1  # Console monitoring dashboard
│       ├── Monitor-Backups.ps1       # Backup status monitoring
│       └── Monitor-Performance.ps1  # Performance counter monitoring
│
├── docs/                             # Documentation
│   ├── DNS-SWITCH-STRATEGY.md        # DNS cutover deep-dive
│   ├── STORAGE-ARCHITECTURE.md       # Storage design decisions
│   ├── QUORUM-WITNESS-TYPES.md       # Quorum configuration guide
│   ├── Dual-NIC-Cluster-Setup.md     # Dual NIC configuration guide
│   ├── CU-Installation-Guide.md      # SQL Server CU installation guide
│   ├── WSUS-CAU-TESTING-GUIDE.md     # WSUS and CAU testing guide
│   ├── NETWORK-CONFIG-MANUAL-FIX.md  # Manual network config fixes
│   ├── VNet-IP-Change-Guide.md       # Guide for changing cluster IPs
│   ├── Troubleshooting/              # Per-topic troubleshooting guides
│   └── templates/                    # Report and runbook templates
│
└── VmWare/                           # VMware lab setup (in public/VmWare/)
    ├── VMware-LabSetup.ps1           # Full lab VM provisioning
    ├── VMware-NetworkSetup.ps1       # Configure VMware virtual networks
    ├── VMware-Verify.ps1             # Verify lab VM configuration
    ├── VMware-Snapshot-All.ps1       # Snapshot all lab VMs
    ├── VMware-QUICK-START.md         # VMware lab quick start guide
    └── VMware-README.md              # VMware lab documentation
```

---

## Prerequisites

### Infrastructure

| Component | Requirement |
|-----------|-------------|
| Operating system | Windows Server 2019 or 2022 |
| SQL Server media | SQL Server 2019 or 2022 installation ISO |
| Shared storage | SAN accessible from both nodes (iSCSI or FC) |
| Active Directory | Existing domain (or DC set up via `dc/DC-PrepareServer.ps1` in lab) |
| Network | 2 NICs per node — NIC1 for client/iSCSI, NIC2 for heartbeat |

### Permissions

| Context | Required rights |
|---------|----------------|
| Domain Controller scripts | Domain Admin |
| Node installation scripts | Local Administrator + Domain Admin |
| SQL Server installation | Local Administrator on all nodes |
| Cluster creation | Domain Admin (for CNO creation in AD) |

### Software

- PowerShell 5.1 or later
- RSAT DNS and AD tools (on workstation running the scripts, optional)
- `dbatools` module (optional — some migration steps use it if available)

---

## Quick Start

### New FCI Deployment (Greenfield)

**1. Clone / copy this repository to a network share accessible from all nodes.**

**2. Edit `FCI-ConfigBased/config.ini`** — set your environment values:

> **Prefer a graphical editor?** Use the built-in GUI editor — opens config.ini in an interactive grid view (Windows only):
> ```powershell
> .\utils\Edit-Config.ps1
> # Edit migration config:
> .\utils\Edit-Config.ps1 -ConfigPath ".\migration\config.ini"
> ```

```ini
[General]
DomainName=corp.local
DomainNetBIOS=CORP

[Nodes]
Node1=SQLNODE01
Node1IP=192.168.1.11
Node2=SQLNODE02
Node2IP=192.168.1.12
PrimaryNode=SQLNODE01

[Cluster]
ClusterName=SQLCLUSTER01
ClusterIP=192.168.1.13

[FCI]
FCIName=SQLFCI01
FCIIP=192.168.1.14

[SQLInstallation]
SQLVersion=2019
SQLEdition=Enterprise
ProductKey=XXXXX-XXXXX-XXXXX-XXXXX-XXXXX
SQLMediaPath=\\FILE-SERVER\SQLMedia\2019
```

**3. Validate your config:**

```powershell
# Validate config values (IPs, passwords, SQL edition, best practices, network reachability)
.\utils\Validate-FCI-Config.ps1

# Validate server state on each node (disks, SCSI, NTFS 64K, Power Plan, LPIM, cluster)
# Run on EACH node after storage is configured
.\utils\Validate-FCI-Server.ps1
```

**4. Run phases in order** (see sections below for details).

> **Detailed step-by-step deployment guide:** [`install/README.md`](FCI-ConfigBased/install/README.md)

---

## Automatic Runbook Generation with Run-WithLogging

> **This is one of the most valuable features of the toolkit.**

Every deployment script in `install/` should be executed through `Run-WithLogging.ps1` instead of calling the script directly. The wrapper automatically captures a complete, timestamped transcript of everything that happens — every command, every output line, every user response — and saves it as a log file that becomes your deployment runbook.

```powershell
# Instead of this:
.\install\03-InstallFailoverClustering.ps1

# Always run like this:
.\install\Run-WithLogging.ps1 .\install\03-InstallFailoverClustering.ps1
```

**What gets created automatically:**

```
install\Logs\
  └── 20260115_143022_03-InstallFailoverClustering\
      ├── transcript.log          ← Complete session log (input + output)
      ├── screenshot_start.png    ← Screenshot at start
      ├── screenshot_end.png      ← Screenshot at end
      └── screenshot_error.png    ← Screenshot on error (if any)
```

**Why this matters:**
- Every step is recorded — no manual note-taking required
- The transcript becomes the **as-built runbook** for the deployment
- Screenshots provide visual evidence of each phase
- On failure: the log shows exactly where and why it stopped
- Audit trail for production deployments and customer handoff

All script arguments pass through transparently:

```powershell
.\install\Run-WithLogging.ps1 .\install\07-InstallFCI.ps1 -Phase CreateFCI
```

---

## Phase 0 – Domain Controller & Infrastructure Setup

> Skip this phase if deploying into an existing production domain. Run only in lab environments.

Run on the **Domain Controller**:

```powershell
# Full DC setup (AD DS, DNS, iSCSI target, WSUS)
.\dc\DC-PrepareServer.ps1

# Create AD OU structure and service accounts
.\dc\00-CreateOUStructure.ps1
.\dc\01-CreateADAccounts.ps1

# Stage SQL Server installation media on a shared folder
.\dc\02-PrepareSQLMedia.ps1

# Create file share witness (if using NodeAndFileShareMajority quorum)
.\dc\03-CreateWitnessShare.ps1
```

---

## Phase 1 – Node Preparation

Run on **both nodes** unless noted:

```powershell
# Rename computer, configure static IPs (run locally on each node)
.\install\00-FirstBoot.ps1

# Join Active Directory domain
.\install\01-JoinDomain.ps1

# Initialize local TempDB disk (T: drive)
.\install\02-InitializeLocalDisks.ps1

# Install Windows Failover Clustering feature
.\install\03-InstallFailoverClustering.ps1

# Connect to iSCSI target (both nodes)
.\install\03a-ConnectISCSI.ps1
```

After both nodes are prepared, verify disk layout:

```powershell
.\install\00-VerifyDiskLayout.ps1
```

---

## Phase 2 – Cluster & FCI Deployment

Run on the **primary node** (SQLNODE01) unless noted:

```powershell
# Initialize and format shared disks (D:, L:, M:) — primary node only
.\install\04-InitializeSharedStorage.ps1

# Create Windows Failover Cluster
.\install\05-CreateCluster.ps1

# Configure cluster network names (rename NICs for clarity)
.\install\05a-ConfigureClusterNetworks.ps1

# Add shared disks to cluster
.\install\06-AddSharedDisks.ps1

# Install SQL Server FCI on primary node
.\install\07-InstallFCI.ps1 -Phase CreateFCI

# Add secondary node to FCI
# (run on SQLNODE02, or remotely via PSRemoting)
.\install\07-InstallFCI.ps1 -Phase AddNode
```


After installation, verify the FCI is online:

```powershell
.\utils\Validate-FCI-Server.ps1
.\utils\Check-VirtualIPs.ps1
```

---

## Phase 3 – Post-Install Configuration

Run on the **primary node**:

```powershell
# Configure Windows Firewall rules for SQL Server and clustering
.\install\08-OpenFirewall.ps1

# Install SQL Server Cumulative Update
.\install\09-InstallSQLCU.ps1

# Configure Cluster-Aware Updating (CAU) for zero-downtime patching
.\install\10-ConfigureCAU.ps1

# Apply SQL Server performance settings (MaxDOP, Cost Threshold, Max Memory)
.\install\11-ConfigureSQLPerformance.ps1
```

---

## FCI-to-FCI Migration

This is the upgrade path from an older SQL Server FCI to the newly deployed one.

<!-- TODO: insert migration timeline diagram -->

### Strategy: Log Shipping

**Preparation phase (1–4 weeks, zero downtime):**

1. Full backup from source FCI
2. Restore to target FCI (`WITH NORECOVERY`)
3. Transaction log backups and restores every 15 minutes
4. Log shipping runs in the background while production continues

**Cutover phase (30–60 minutes downtime):**

1. Stop applications
2. Final transaction log backup and restore
3. `RESTORE DATABASE ... WITH RECOVERY`
4. Import server-level objects (logins, SQL Agent jobs, linked servers)
5. DNS A-record switch (redirects old FCI name to new FCI IP)
6. Register Kerberos SPNs on new service account
7. Validate and start applications

### Step 1 – Assess Source FCI

```powershell
cd .\migration\
.\00-AssessSourceFCI-v2.ps1 -SourceFCI OLDSQLFCI
```

Reports: SQL Server version, database sizes, server objects (logins, jobs, linked servers, SSIS packages), performance baseline.

### Step 2 – Export Server Objects

```powershell
.\02-ExportServerObjects.ps1
```

Exports: SQL logins (with SID and hashed passwords via `sp_help_revlogin`), server role memberships, SQL Agent jobs, linked server definitions.

> **FCI advantage:** You import server objects **once** to the FCI instance. After a cluster failover, all logins, jobs, and linked servers are automatically available on the other node — unlike Always On AG which requires import to each replica.

> **Known limitation — certificate-mapped logins:**
> The standard Microsoft `sp_help_revlogin` script does **not** export logins that are mapped to a certificate (`CREATE LOGIN ... FROM CERTIFICATE ...`). This is a real production issue — the script silently skips these logins with no warning.
>
> **This applies any time databases are restored to a new SQL Server instance** — migration, version upgrade, Always On replica setup, or simply restoring databases onto a freshly deployed FCI cluster (which is exactly what this toolkit does). The databases restore successfully and appear healthy, but objects that depend on certificate-signed modules will silently fail at runtime.
>
> Certificate-mapped logins are used for:
> - Module signing (stored procedures or modules signed with a certificate to grant elevated permissions without `EXECUTE AS`)
> - Service Broker security
> - Custom encryption/signing schemes
>
> SQL Server's own internal certificate logins (e.g., `##MS_PolicyEventProcessingLogin##`, `##MS_PolicyTsqlExecutionLogin##`) are re-created automatically on the new instance and do not need migration.
>
> **Step 1 — Detect them on the source server before any migration or move:**
> ```sql
> -- Find certificate-mapped logins (excludes internal SQL Server logins)
> SELECT sp.name AS login_name, c.name AS certificate_name, c.subject, c.expiry_date
> FROM sys.server_principals sp
> JOIN sys.certificates c ON sp.sid = c.sid
> WHERE sp.type = 'C'
>   AND sp.name NOT LIKE '##%';
> ```
> If this query returns rows, the certificates and logins must be migrated manually.
>
> **Step 2 — Back up the certificate with its private key on the source:**
> ```sql
> BACKUP CERTIFICATE [CertName]
> TO FILE = '\\BACKUP-SERVER\certs\CertName.cer'
> WITH PRIVATE KEY (
>     FILE = '\\BACKUP-SERVER\certs\CertName.pvk',
>     ENCRYPTION BY PASSWORD = 'StrongExportPassword123!'
> );
> ```
>
> **Step 3 — Restore the certificate on the target and re-create the login:**
> ```sql
> CREATE CERTIFICATE [CertName]
> FROM FILE = '\\BACKUP-SERVER\certs\CertName.cer'
> WITH PRIVATE KEY (
>     FILE = '\\BACKUP-SERVER\certs\CertName.pvk',
>     DECRYPTION BY PASSWORD = 'StrongExportPassword123!'
> );
>
> CREATE LOGIN [CertLoginName] FROM CERTIFICATE [CertName];
>
> -- Re-apply any server-level permissions the login had
> GRANT AUTHENTICATE SERVER TO [CertLoginName];  -- example, adjust as needed
> ```
>
> Do this **before** restoring databases or running application validation — otherwise certificate-signed modules will fail at runtime with a cryptic permissions error.

### Step 3 – Export SSIS Packages

```powershell
.\03-ExportSSISPackages.ps1
```

Handles three SSIS storage modes:
- **SSISDB (SQL 2012+):** Back up and restore the SSISDB database — recommended
- **MSDB (legacy):** Manual export via SSMS
- **File system:** Copy `.dtsx` files

### Step 4 – Set Up Log Shipping

Log shipping setup is performed manually or via SSMS. Minimum required:

```sql
-- On source FCI: full backup
BACKUP DATABASE [ProductionDB]
TO DISK = '\\BACKUP-SERVER\SQLBackup\ProductionDB_FULL.bak'
WITH COMPRESSION, STATS = 10;

-- On target FCI: restore with NORECOVERY
RESTORE DATABASE [ProductionDB]
FROM DISK = '\\BACKUP-SERVER\SQLBackup\ProductionDB_FULL.bak'
WITH NORECOVERY, STATS = 10,
  MOVE 'ProductionDB' TO 'D:\SQLData\ProductionDB.mdf',
  MOVE 'ProductionDB_log' TO 'L:\SQLLog\ProductionDB_log.ldf';

-- Then configure log shipping jobs (every 15 minutes backup + restore)
```

Monitor log shipping lag:

```sql
SELECT database_name, last_restored_date,
       DATEDIFF(MINUTE, last_restored_date, GETDATE()) AS lag_minutes
FROM msdb.dbo.log_shipping_monitor_secondary;
```

### Step 5 – Production Cutover

```powershell
.\04-CutoverToNewFCI.ps1
```

Interactive script with confirmation gates at critical steps:
- Pre-cutover validation (log shipping lag, connectivity check)
- Final tail-log backup and restore
- `RESTORE WITH RECOVERY`
- Post-cutover connectivity test

### Step 6 – Import Server Objects

```powershell
.\05-ImportServerObjects.ps1 -TargetFCI NEWSQLFCI
```

Imports: logins (with SID preservation), server roles, SQL Agent jobs, linked servers.

### Step 7 – Import SSIS Packages

```powershell
# Restore SSISDB database
.\06-ImportSSISPackages.ps1 -RestoreSSISDB -SSISDBBackupPath "\\BACKUP-SERVER\SSISDB.bak"

# Or import file system packages
.\06-ImportSSISPackages.ps1 -ImportFileSystem
```

### Step 8 – Validation

```powershell
.\07-Validation.ps1 -ValidateTables "orders,customers,products"
```

Checks: databases online, no orphaned users, server objects present, row count comparison, performance baseline delta.

---

## DNS Cutover Strategy

The DNS A-record switch is the key technique that allows 100–200 clients to be redirected to the new FCI **without any changes to connection strings or client machines**.

### How It Works

```mermaid
flowchart TD
    App["🖥️ Client Application\nServer=OLDSQLFCI;Database=ProductionDB;..."]
    DNS["🌐 DNS A Record on Domain Controller\nOLDSQLFCI"]

    subgraph Before ["Before Cutover"]
        OldFCI["Old SQL Server FCI\n(OLD IP)"]
    end

    subgraph After ["After Cutover — one command"]
        NewFCI["New SQL Server FCI\n(NEW IP)"]
    end

    App -->|DNS lookup| DNS
    DNS -->|"OLDSQLFCI → OLD IP"| OldFCI
    DNS -.->|"OLDSQLFCI → NEW IP\n.\dc\04-SwitchDNSRecord.ps1"| NewFCI
```

### Reduce TTL Before Cutover

Run on the Domain Controller **1–2 hours before cutover** to minimize DNS cache propagation time:

```powershell
.\dc\Set-DNS-TTL.ps1 -DNSName "OLDSQLFCI" -TTLSeconds 60
```

### Perform the DNS Switch

Run on the **Domain Controller** during the cutover maintenance window:

```powershell
.\dc\04-SwitchDNSRecord.ps1 -DNSName "OLDSQLFCI" -NewIPAddress "192.168.1.14"
```

Or manually:

```powershell
# Remove old record
Remove-DnsServerResourceRecord -ZoneName "corp.local" `
    -Name "OLDSQLFCI" -RRType A -Force

# Create new record pointing to new FCI IP
Add-DnsServerResourceRecordA -ZoneName "corp.local" `
    -Name "OLDSQLFCI" `
    -IPv4Address "192.168.1.14" `
    -TimeToLive 00:05:00

# Verify
Resolve-DnsName -Name "OLDSQLFCI.corp.local"
```

### Rollback

If issues arise, rollback is a single command and takes under 1 minute:

```powershell
# Rollback: redirect OLDSQLFCI back to old IP
Remove-DnsServerResourceRecord -ZoneName "corp.local" -Name "OLDSQLFCI" -RRType A -Force
Add-DnsServerResourceRecordA -ZoneName "corp.local" -Name "OLDSQLFCI" `
    -IPv4Address "OLD_FCI_IP" -TimeToLive 00:05:00
```

### DNS Method Comparison

| Method | Connection string change | Client config | Rollback |
|--------|--------------------------|---------------|----------|
| SQL Client Alias | Required (once) | On every machine | Difficult |
| DNS CNAME (new name) | Required (once) | None | Moderate |
| **DNS A-record switch** | **None** | **None** | **< 1 minute** |

---

## Kerberos & SPN

When using Windows Integrated Authentication (Kerberos), SPNs must be registered for the FCI name. After the DNS switch, the old FCI name (`OLDSQLFCI`) resolves to the new service account — but no SPN exists for it yet.

### Register SPNs Before Cutover

Run on the Domain Controller before the DNS switch:

```powershell
.\dc\05-RegisterSPNs.ps1
```

Or manually:

```cmd
setspn -S MSSQLSvc/OLDSQLFCI.corp.local:1433 CORP\svc_sql_new
setspn -S MSSQLSvc/OLDSQLFCI.corp.local      CORP\svc_sql_new
```

Verify:

```cmd
setspn -L CORP\svc_sql_new
```

Expected output includes both old and new names:
```
MSSQLSvc/SQLFCI01.corp.local:1433
MSSQLSvc/SQLFCI01.corp.local
MSSQLSvc/OLDSQLFCI.corp.local:1433    ← added for cutover
MSSQLSvc/OLDSQLFCI.corp.local         ← added for cutover
```

### Quick SPN Verification

```powershell
.\optional\Quick-SPN-Check.ps1 -FCIName OLDSQLFCI -ServiceAccount "CORP\svc_sql_new"
```

> Without correct SPNs, Windows Integrated Authentication falls back to NTLM. NTLM works for simple connections but fails for double-hop scenarios (e.g., linked servers, SSRS). Register SPNs before cutover.

---

## Configuration Reference

All settings live in `config.ini`. Scripts read this file automatically — no hardcoded values in scripts.

The config file uses a hierarchical override system:
- `FCI-ConfigBased/config.ini` — root, contains common values
- `install/config.ini` — deployment-specific overrides
- `migration/config.ini` — migration-specific overrides (source/target FCI)

### Key Sections

| Section | Description |
|---------|-------------|
| `[General]` | Domain name, NetBIOS name, OU path, remote execution settings |
| `[Environment]` | `Lab` or `Production` — controls which disk sizes are active |
| `[Network]` | Gateway, subnet mask, DNS server IP |
| `[Nodes]` | Node names, IPs, primary node designation |
| `[Cluster]` | Windows Failover Cluster name and IP |
| `[FCI]` | SQL FCI virtual name, virtual IP, instance name, port |
| `[SQLInstallation]` | SQL Server version, edition, product key, media path, target CU |
| `[ServiceAccounts]` | Account type (Standard or gMSA), account name, password |
| `[Storage]` | Drive letters, labels, expected disk sizes for verification |
| `[TempDB]` | File count, initial size, max size (separate lab / production values) |
| `[Performance]` | Max server memory, MaxDOP, cost threshold, backup compression |
| `[Quorum]` | Quorum type: CloudWitness / NodeAndDiskMajority / NodeAndFileShareMajority |
| `[CAU]` | Cluster-Aware Updating schedule, safety settings |
| `[Maintenance]` | Backup schedule, index maintenance window, retention days |
| `[Alerting]` | SMTP server, alert recipients |
| `[IPv6]` | Optional static IPv6 ULA addresses for firewall filtering |

### Lab vs Production

The config file has commented-out sections for each environment. Switch between them by uncommenting the appropriate block:

```ini
# ===== LAB (currently active) =====
DataDiskSizeGB=11
LogDiskSizeGB=12

# ===== PRODUCTION (uncomment for production) =====
#DataDiskSizeGB=5120
#LogDiskSizeGB=1024
```

---

## Utilities & Monitoring

### Configuration Editing

```powershell
# GUI grid-view editor — edit config.ini interactively without touching the file directly
.\utils\Edit-Config.ps1

# Edit migration config in GUI
.\utils\Edit-Config.ps1 -ConfigPath ".\migration\config.ini"
```

### Health and Validation

```powershell
# Validate config values — IPs, passwords, SQL edition, best practices, network reachability
.\utils\Validate-FCI-Config.ps1

# Validate server state on each node — disks, SCSI, NTFS 64K allocation, Power Plan, LPIM, IFI
# Run on EACH node after storage is configured (after 04-InitializeSharedStorage.ps1)
.\utils\Validate-FCI-Server.ps1

# Check FCI health (cluster resources, disk status, SQL connectivity)
.\utils\monitoring\Check-FCIHealth.ps1

# Live monitoring dashboard (console)
.\utils\monitoring\Dashboard-FCIMonitoring.ps1
```

### Disk Performance

Benchmark shared vs local disks before go-live:

```powershell
.\utils\TEST-DiskPerformance-4k-vs-64k.ps1 -DriveLetter D
```

Compares 4K random I/O (OLTP workload) against 64K sequential I/O (backup workload). Use results to validate SAN performance against SQL Server minimum requirements.

### Network Diagnostics

```powershell
# Test node-to-node cluster connectivity
.\utils\Test-ClusterConnectivity.ps1

# Simulate DNS cutover using hosts file (safe pre-test)
.\utils\Test-DNSSwitch-HostsFile.ps1 -FCIName OLDSQLFCI -NewIP 192.168.1.14

# Full network troubleshooting
.\utils\Troubleshoot-Network.ps1
```

### Monitoring

```powershell
# Backup status (last backup age per database)
.\utils\monitoring\Monitor-Backups.ps1

# Performance counters (CPU, memory, I/O waits)
.\utils\monitoring\Monitor-Performance.ps1
```

---

## VMware Lab Setup

The `VmWare/` folder contains scripts for setting up a complete lab environment in VMware Workstation or vSphere.


```powershell
# Full lab setup (creates VMs, configures networking, attaches disks)
.\VmWare\VMware-LabSetup.ps1

# Configure VMware virtual networks (host-only / NAT)
.\VmWare\VMware-NetworkSetup.ps1

# Snapshot all lab VMs (before major steps)
.\VmWare\VMware-Snapshot-All.ps1

# Verify lab VM configuration is correct
.\VmWare\VMware-Verify.ps1
```

See `VmWare/VMware-QUICK-START.md` for a step-by-step lab setup guide.

**VMware-specific notes:**

- Shared disks require SCSI controller set to **multi-writer** mode (`VMware-Fix-MultiWriter.ps1`)
- SCSI bus sharing must be set to **Physical** or **Virtual** on shared VMDKs (`VMware-Check-SCSI-Sharing.ps1`)
- Use `config-vmware.ini` instead of `config.ini` for VMware lab overrides

---

## Optional Features

### Azure Cloud Witness

Replace file share or disk witness with an Azure Storage Account:

```powershell
.\optional\Setup-AzureCloudWitness.ps1 -StorageAccountName mystorage -StorageKey "..."
.\optional\Test-CloudWitness.ps1
```

### gMSA Service Account

Set `AccountType=gMSA` in `config.ini` and configure:

```ini
[ServiceAccounts]
AccountType=gMSA
gMSAName=sqlsvc
gMSADNSHostName=sqlsvc.corp.local
CreateKDSRootKey=True
gMSARetrievalHosts=SQLNODE01,SQLNODE02
```

gMSA accounts have automatic password rotation managed by Active Directory. No password in config required.

### TLS Certificate for SQL Server

```powershell
.\optional\Generate-SQLServerCertificate.ps1 -FCIName SQLFCI01 -DomainName corp.local
```

### Practice DNS Cutover (Lab)

Run a rehearsal of the DNS cutover procedure in the lab before production:

```powershell
.\optional\Practice-DNSCutover.ps1
```

See `optional/Practice-DNSCutover-README.md` for a step-by-step rehearsal guide.

---

## Troubleshooting

Detailed troubleshooting guides are in `docs/Troubleshooting/`:

| Guide | Topic |
|-------|-------|
| `TROUBLESHOOTINGSharedDisks.md` | Shared disk not visible, iSCSI connectivity |
| `TROUBLESHOOTINGMultipleNetworkCard.md` | Cluster validation NIC warnings |
| `TROUBLESHOOTINGPageFile.md` | Page file configuration issues |
| `TROUBLESHOOTINGPublicProfile.md` | Windows Firewall public profile blocks cluster |
| `TROUBLESHOOTINGSlowConnection.md` | Slow SQL connection, NIC teaming, RSS |

Additional docs:

- `docs/NETWORK-CONFIG-MANUAL-FIX.md` — Manual network fixes when scripts can't be run
- `docs/VNet-IP-Change-Guide.md` — How to change cluster and FCI IPs after deployment
- `docs/QUORUM-WITNESS-TYPES.md` — Quorum configuration decision guide
- `docs/CU-Installation-Guide.md` — Safe SQL Server CU installation on FCI

### Common Issues

**Cluster validation fails with NIC warning:**
Both NICs must be static. NIC2 must not have a gateway or DNS configured. See `docs/Dual-NIC-Cluster-Setup.md`.

**iSCSI disks not visible on second node:**
Run `.\install\03a-ConnectISCSI.ps1` on the second node. Verify iSCSI initiator IPs match `[Nodes]` section in config.

**SQL FCI IP not coming online:**
Check that the FCI IP is not already in use (`ping FCIIP`). Verify cluster network is on the correct subnet. Run `.\utils\Check-VirtualIPs.ps1`.

**Orphaned users after database restore:**
```sql
USE [YourDatabase];
EXEC sp_change_users_login 'Auto_Fix', 'username';
-- Or for SQL logins:
ALTER USER [username] WITH LOGIN = [username];
```

**Kerberos auth fails after DNS cutover:**
SPNs for the old FCI name must be registered on the new service account. Run `.\optional\Fix-SPNForDNSCutover.ps1` or see the [Kerberos & SPN](#kerberos--spn) section above.

---

## Operational Runbooks

The toolkit includes a set of ready-to-use operational runbooks and a script that automatically executes failover test scenarios and generates a filled-in test report.

### Included Runbooks

| Runbook | Purpose |
|---------|---------|
| `docs/PHASE4-Runbooks/FAILOVER-RUNBOOK-Planned.md` | Planned failover procedure (maintenance window) |
| `docs/PHASE4-Runbooks/FAILOVER-RUNBOOK-Emergency.md` | Emergency failover procedure (unplanned failure) |
| `docs/PHASE4-Runbooks/MAINTENANCE-RUNBOOK-Patching.md` | Windows patching runbook using CAU |
| `docs/PHASE4-Runbooks/PERFORMANCE-BASELINE-Template.md` | Performance baseline template |
| `docs/PHASE4-Runbooks/TROUBLESHOOTING-GUIDE.md` | Troubleshooting decision tree |

Each runbook follows the same structure:
- **Prerequisites** — what to verify before starting
- **Pre-checks** — exact PowerShell/SQL commands with expected output
- **Step-by-step procedure** — numbered steps with commands, parameters, and screenshot placeholders
- **Timing table** — expected duration per step
- **Rollback** — how to reverse each step
- **Post-checks** — how to confirm success

### Automated Failover Test Report

`docs/Run-FailoverTests.ps1` executes four failover scenarios and generates a filled-in test report from templates:

```powershell
.\docs\Run-FailoverTests.ps1 -ConfigPath ".\config.ini" -OutputPath ".\failover-test-report.md"
```

**Scenario 1 — Planned failover** (`Move-ClusterGroup`):
Tests that a controlled failover completes within expected time and SQL becomes available on the secondary node.

**Scenario 2 — Unplanned failover** (Cluster Service stop):
Simulates a node crash. Validates automatic failover detection and recovery time.

**Scenario 3 — Storage maintenance** (backup disk offline/online):
Tests cluster behavior when a non-critical shared disk goes offline.

**Scenario 4 — SQL Server crash** (`sqlservr` process kill):
Simulates a SQL Server process crash. Validates restart and failover behavior.

The generated report fills in timing, results, and pass/fail status for each step — ready to attach to a change request or customer delivery.


### Runbook Format

Runbooks are in Markdown and can be converted to Word (.docx) using the included conversion script:

```cmd
docs\generate-docx.cmd
```

This requires [Pandoc](https://pandoc.org/) to be installed. The output `.docx` files are suitable for handover documentation or customer delivery.

---

## License

MIT License — see [LICENSE](LICENSE) for details.
