# SQL Server FCI Migration Scripts

**SQL Server 2014/2016/2017 FCI → SQL Server 2019/2022 FCI Migration**

Config-based PowerShell scripts for automating SQL Server FCI to FCI migration using log shipping methodology.

---

## Migration Strategy: Log Shipping

**Preparation Phase (1-2 weeks, zero downtime):**
1. FULL backup from source FCI
2. Restore to target FCI (WITH NORECOVERY)
3. Continuous transaction log backup/restore (every 15 minutes)
4. Log shipping runs in background while production continues

**Cutover Phase (30-60 minutes downtime):**
1. Stop application
2. Final transaction log backup/restore
3. RESTORE DATABASE WITH RECOVERY
4. Import server-level objects (logins, jobs, linked servers)
5. Import SSIS packages (SSISDB restore or manual)
6. DNS/Alias update
7. Application testing and validation
8. Go-Live

**FCI ADVANTAGE:** Much simpler than AG migration!
- No AG setup needed
- No sync scripts between nodes
- Instance-level HA (logins/jobs automatic after failover)
- Faster cutover (30-60 min vs 4-8 hours for AG)

---

## Scripts

### **00-AssessSourceFCI.ps1**
Assesses source FCI environment:
- SQL Server version and edition
- Database sizes and growth
- Server-level objects (logins, jobs, linked servers, SSIS)
- Performance baseline

### **02-ExportServerObjects.ps1**
Exports server-level objects from source FCI:
- SQL Logins (with SID and hashed passwords via `sp_help_revlogin`)
- Server role memberships
- SQL Agent jobs
- Linked servers

**IMPORTANT:** FCI is instance-level, so import to target once (not twice like AG!)

### **03-ExportSSISPackages.ps1**
Handles SSIS package migration:
- **SSISDB (SQL 2012+):** Backup/restore SSISDB database ✅ RECOMMENDED
- **MSDB (legacy):** Manual export via SSMS
- **File System:** Copy .dtsx files

### **04-CutoverToNewFCI.ps1**
Production cutover orchestration:
- Pre-cutover validation (log shipping lag, connectivity)
- Final log backup/restore
- RESTORE WITH RECOVERY
- Post-cutover validation
- Confirmation gates at critical steps

### **05-ImportServerObjects.ps1**
Imports server-level objects to target FCI:
- Logins (SID preservation)
- Server roles
- Jobs (manual or via dbatools)
- Linked servers

**FCI ADVANTAGE:** Import ONCE - available after failover automatically!

### **06-ImportSSISPackages.ps1**
Imports SSIS packages:
- SSISDB database restore
- MSDB packages (manual)
- File System packages copy

### **07-Validation.ps1**
Post-migration validation:
- Database online check
- Orphaned users check
- Server objects verification
- Table row count validation
- Performance baseline comparison

---

## Configuration

### **migration/config.ini**

Key sections:
- `[Source]` - Source FCI settings (FCIName, not node names!)
- `[Target]` - Target FCI settings
- `[LogShipping]` - Backup/restore job configuration
- `[ServerObjects]` - Export/import paths
- `[SSIS]` - SSIS package locations
- `[Validation]` - Post-migration checks

**Example:**
```ini
[Source]
FCIName=OLDSQLFCI          # Virtual network name!
InstanceName=MSSQLSERVER
DatabaseName=ProductionDB

[Target]
FCIName=NEWSQLFCI
InstanceName=MSSQLSERVER
DataRestorePath=S:\SQLData  # Shared storage path!

[SSIS]
ExportSSIS=Yes
# SSISDB is a database - use backup/restore!
```

---

## Usage

### 1. Assessment
```powershell
cd f:\\FCI-ConfigBased\migration
.\00-AssessSourceFCI.ps1 -SourceFCI OLDSQLFCI
```

### 2. Export Server Objects
```powershell
.\02-ExportServerObjects.ps1
```

### 3. Export SSIS Packages
```powershell
.\03-ExportSSISPackages.ps1

# For SSISDB (SQL 2012+):
# Backup SSISDB database manually:
BACKUP DATABASE SSISDB TO DISK = '\\BackupServer\SSISDB.bak'
```

### 4. Setup Log Shipping
```powershell
# (Manual setup or use SQL Server Management Studio)
# 1. Full backup + restore WITH NORECOVERY
# 2. Transaction log backup job (every 15 min)
# 3. Transaction log restore job (every 15 min)
```

### 5. Production Cutover
```powershell
.\04-CutoverToNewFCI.ps1
# Includes confirmation gates - interactive
```

### 6. Import Server Objects
```powershell
.\05-ImportServerObjects.ps1 -TargetFCI NEWSQLFCI
# Import ONCE (not twice like AG!)
```

### 7. Import SSIS Packages
```powershell
# Restore SSISDB database:
.\06-ImportSSISPackages.ps1 -RestoreSSISDB -SSISDBBackupPath "\\BackupServer\SSISDB.bak"

# Or import File System packages:
.\06-ImportSSISPackages.ps1 -ImportFileSystem
```

### 8. Validation
```powershell
.\07-Validation.ps1 -ValidateTables "orders,customers,products"
```

---

## FCI vs AG Migration Comparison

| Aspect | FCI → FCI | FCI → AG (other project) |
|--------|-----------|--------------------------|
| **Complexity** | Simple | Complex |
| **Downtime** | 30-60 min | 4-8 hours (AG seeding!) |
| **Server Objects** | Import ONCE | Import TWICE (both nodes) |
| **Sync Scripts** | ❌ Not needed | ✅ Required (Sync-ServerObjects.ps1) |
| **Storage** | Shared storage (SAN) | Local disks (VMDK) |
| **DR** | Manual failover or VMware replication | Automatic DR failover |

**Use FCI → FCI when:**
- VMware storage replication NOT available
- Shared storage (SAN) available on target
- Simple migration preferred
- Instance-level HA sufficient

**Use FCI → AG when:**
- Need automatic DR failover
- Multi-site replication required
- No shared storage available

---

## Prerequisites

- Source and target FCI accessible
- Sysadmin permissions on both
- Network share for backups
- SQL Server Agent running
- Database recovery model = FULL
- Target FCI with shared storage configured

---

## Troubleshooting

### Log Shipping Lag Increasing
```sql
-- Check log shipping status:
SELECT database_name, last_restored_date,
       DATEDIFF(MINUTE, last_restored_date, GETDATE()) AS lag_minutes
FROM msdb.dbo.log_shipping_monitor_secondary;
```

### Orphaned Users After Restore
```sql
-- Fix orphaned users:
USE ProductionDB;
ALTER USER [username] WITH LOGIN = [username];

-- Or use sp_change_users_login:
EXEC sp_change_users_login 'Auto_Fix', 'username';
```

### SSISDB Restore Issues
```sql
-- Check SSISDB exists:
SELECT DB_ID('SSISDB');

-- Verify SSIS service running:
-- Services.msc -> SQL Server Integration Services
```

---

## Next Steps After Migration

1. Update DNS/Alias to point to new FCI
2. Update backup jobs
3. Test FCI failover
4. Monitor performance baseline
5. Update documentation
6. Decommission old FCI (after 30-day rollback window)

---

## Parallel Running - Connection String Preservation

When running old and new FCI side by side and connection strings **must not change**, use a DNS A-record switch.

### Recommended: DNS A Record Switch (100–200 clients)

The simplest solution — no SQL Client Alias, no new name, no client changes.

```powershell
# On the Domain Controller — during cutover:
cd f:\\FCI-ConfigBased\dc

# Values from config.ini:
#   [Source]  ServerName  = OLDSQLFCI
#   [FCI]     FCIIP       = <new FCI IP>
.\04-SwitchDNSRecord.ps1 -DNSName "<Source.ServerName>" -NewIPAddress "<FCI.FCIIP>"

# This redirects the old FCI name to the new FCI IP address.
```

**Connection string — unchanged on all clients:**
```
Server=<Source.ServerName>;Database=<Source.DatabaseName>;...
# This stays exactly as-is. No modifications needed on any client machine.
```

**How it works:**
- During parallel running: `<Source.ServerName>` (DNS) → old IP (production still running)
- At cutover: `<Source.ServerName>` (DNS) → new IP (one command, ~30 seconds)
- On client machines: **no changes required** — works for 100–200 machines

**Important — Kerberos SPN:**

Register the SPN for the new service account on the Domain Controller **before cutover**:

```cmd
# Values from config.ini:
#   [General]         DomainName     = <domain>
#   [Source]          ServerName     = OLDSQLFCI
#   [ServiceAccounts] SQLServiceAccount = <DOMAIN>\<account>
setspn -S MSSQLSvc/<Source.ServerName>.<General.DomainName>:1433 <ServiceAccounts.SQLServiceAccount>
setspn -S MSSQLSvc/<Source.ServerName>.<General.DomainName> <ServiceAccounts.SQLServiceAccount>
```

**Detailed guide:** `../docs/DNS-SWITCH-STRATEGY.md`

---

## Contact

**István Sáfár**

For detailed documentation: `docs/` folder

---

**PROJECT:** FCI-ConfigBased
**VERSION:** 1.0
**DATE:** 2025-10-31
