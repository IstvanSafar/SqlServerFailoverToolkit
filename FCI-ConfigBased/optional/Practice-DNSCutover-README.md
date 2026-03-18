# DNS Cutover Practice Lab - Documentation

**Location:** `f:\\FCI-ConfigBased\optional\Practice-DNSCutover.ps1`
**Purpose:** Safe LAB environment to practice DNS-based SQL Server migration cutover
**Created:** 2025-11-02

## Overview

This script provides a **realistic simulation** of the DNS cutover procedure that will be used in production during the FCI migration. It creates a safe LAB environment where you can practice the critical cutover steps **without affecting production systems**.

### Why Practice?

DNS cutover is the **most critical moment** in the migration:
- 🎯 **30-60 seconds of downtime** during DNS switch
- 🚨 **High-pressure situation** - must execute flawlessly
- 🔄 **Rollback must be instant** if issues occur
- 👥 **Team coordination** required (DBA + Network/AD specialist)

**Practice makes perfect!** Run this script 2-3 times before production cutover to ensure everyone knows their role.

---

## Simulation Environment

### What Gets Created

```mermaid
flowchart LR
    subgraph DNS ["DNS Aliases — Lab Simulation"]
        OLDSQL["OLDSQL"]
        NEWSQL["NEWSQL"]
        PROD["PROD\nproduction alias used by apps"]
    end

    Node1["Node1\n10.0.0.11\nOld standalone SQL Server"]
    FCI["SQLFCI01\n10.0.0.20\nNew clustered FCI"]

    OLDSQL -->|always| Node1
    NEWSQL -->|always| FCI
    PROD -->|"before cutover"| Node1
    PROD -.->|"after cutover — one command"| FCI
```

### Real Production Equivalent

```
In Production:
--------------
OLDSQL   = SQLNODE1 (current production, e.g. SQL 2016)
NEWSQL   = SQLFCI01 (new FCI, SQL 2019/2022)
PROD     = Actual production DNS name (e.g. SQLPROD or customer's name)

Connection strings:
Server=PROD.local;Database=...
```

**The connection string NEVER changes!** Only DNS record changes.

---

## Two Operating Modes

### 1. Interactive Mode (Default) - **RECOMMENDED FOR LEARNING**

Step-by-step guided practice with explanations at each stage.

```powershell
.\Practice-DNSCutover.ps1
```

**What happens:**
- ✅ Creates test environment automatically
- ✅ Pauses at each critical step
- ✅ Shows command to run manually
- ✅ Explains expected output
- ✅ Waits for user confirmation before continuing
- ✅ Validates each step

**Best for:**
- First-time users
- Training sessions
- Understanding the full process
- Team walkthroughs

### 2. Automated Mode - **FOR TESTING ONLY**

Runs full cutover simulation automatically without user interaction.

```powershell
.\Practice-DNSCutover.ps1 -AutoTest
```

**What happens:**
- ✅ Creates test environment
- ✅ Runs all validation steps
- ✅ Performs DNS cutover
- ✅ Validates post-cutover
- ✅ Practices rollback
- ✅ Cleans up
- ❌ **NO user interaction**

**Best for:**
- Quick validation that everything works
- Automated testing
- After you've already practiced interactively

---

## Prerequisites

### System Requirements

1. **Run on:**
   - LAB-DC (Domain Controller) - **RECOMMENDED**
   - OR any cluster node with remote access to DC

2. **DNS Server:**
   - Must have permissions to create/modify DNS records
   - DnsServer PowerShell module available

3. **SQL Server:**
   - SQL FCI installed and online (SQLFCI01)
   - Both cluster nodes online (Node1, Node2)
   - sqlcmd available

4. **Configuration:**
   - `config.ini` must be properly configured
   - Domain name, node IPs, FCI IP must be correct

### Permissions Required

```
✅ DNS Administrator (to create/modify DNS records)
✅ SQL Server access (to test connections)
✅ Local Administrator (to flush DNS cache)
```

---

## Step-by-Step Walkthrough

### PHASE 1: Setup

**What it does:**
1. Creates 3 DNS aliases:
   - `OLDSQL` → Node1 IP (simulates old SQL)
   - `NEWSQL` → FCI IP (simulates new SQL)
   - `PROD` → Node1 IP (simulates production alias)
2. Creates test database on Node1
3. Inserts test data

**Interactive mode:** Setup runs automatically, then pauses.
**Automated mode:** Setup runs automatically, continues immediately.

---

### PHASE 2: Pre-Cutover Validation

**Critical checks BEFORE cutover:**

#### Step 1: Verify DNS Resolution

```powershell
nslookup PROD.local
```

**Expected:** Should resolve to Node1 IP (old SQL)

**Why this matters:**
In production, you must verify DNS resolves correctly BEFORE changing anything. If DNS is already wrong, fix it first!

#### Step 2: Test SQL Connection to OLD SQL

```powershell
sqlcmd -S PROD.local -Q "SELECT @@SERVERNAME"
```

**Expected:** Returns `NODE1` (old SQL server name)

**Why this matters:**
Confirm production alias currently points to old SQL. This is your baseline.

#### Step 3: Test SQL Connection to NEW FCI

```powershell
sqlcmd -S NEWSQL.local -Q "SELECT @@SERVERNAME"
```

**Expected:** Returns `SQLFCI01` (new FCI name)

**Why this matters:**
Confirm new FCI is accessible and working BEFORE cutover. Never cut over to a broken target!

---

### PHASE 3: DNS Cutover (THE CRITICAL MOMENT!)

**What happens:**

In **Interactive Mode**:
```
Script shows you the exact command to run:

  .\04-SwitchDNSRecord.ps1 -DNSName 'PROD' -NewIPAddress '10.0.0.20'

You run it manually to practice the real procedure.
```

In **Automated Mode**:
```
Script runs the DNS switch automatically.
```

**This is the cutover!**
- ⏱️ Takes 10-30 seconds
- 🔄 DNS record changes from Node1 IP → FCI IP
- 📡 No client changes needed
- ✅ Connection strings unchanged

**Production equivalent:**
```powershell
cd f:\\FCI-ConfigBased\dc
.\04-SwitchDNSRecord.ps1 -DNSName 'SQLPROD' -NewIPAddress '10.10.10.20'
```

---

### PHASE 4: Post-Cutover Validation

**Critical checks AFTER cutover:**

#### Step 1: Flush DNS Cache

```powershell
ipconfig /flushdns
```

**Why this matters:**
Windows caches DNS records for 15-60 minutes. Must flush cache to see immediate effect!

#### Step 2: Verify DNS Resolution After Cutover

```powershell
nslookup PROD.local
```

**Expected:** Now resolves to FCI IP (new SQL)

**Why this matters:**
Confirm DNS switch worked. If still shows old IP, something went wrong!

#### Step 3: Test SQL Connection After Cutover

```powershell
sqlcmd -S PROD.local -Q "SELECT @@SERVERNAME"
```

**Expected:** Returns `SQLFCI01` (new FCI name)

**Why this matters:**
🎉 **CONNECTION STRING UNCHANGED!** Same `Server=PROD` now connects to new FCI!

This is the **magic** of DNS cutover:
- ✅ No application changes
- ✅ No connection string changes
- ✅ No client reconfiguration
- ✅ Works for 100-200 clients instantly

---

### PHASE 5: Rollback Practice

**What if something goes wrong?**

Practice rolling back to old SQL:

```powershell
.\04-SwitchDNSRecord.ps1 -DNSName 'PROD' -NewIPAddress '10.0.0.11'
```

**Rollback is equally fast:**
- ⏱️ Takes 10-30 seconds
- 🔄 DNS record changes back to Node1 IP
- ✅ Applications reconnect to old SQL
- 🚨 Zero data loss (databases still on old server)

**When to rollback in production:**
- SQL Server not responding
- Application errors
- Performance issues
- Any unexpected behavior

**KEY POINT:** Always have rollback plan ready BEFORE cutover!

---

### PHASE 6: Cleanup

**Removes test environment:**
- Deletes DNS aliases (OLDSQL, NEWSQL, PROD)
- Drops test database
- Returns to clean state

**Skip cleanup if you want to experiment:**
```powershell
.\Practice-DNSCutover.ps1 -SkipCleanup
```

This leaves aliases in place for manual testing.

---

## Usage Examples

### Example 1: First Time Practice (Recommended)

```powershell
# Interactive mode - step by step
.\Practice-DNSCutover.ps1
```

- Read each step carefully
- Run commands manually when prompted
- Understand what each step does
- Practice DNS switch command
- Practice rollback command

**Duration:** 10-15 minutes
**Best for:** Learning and training

---

### Example 2: Quick Validation

```powershell
# Automated mode - full simulation
.\Practice-DNSCutover.ps1 -AutoTest
```

- Runs everything automatically
- Validates all steps
- Shows you the complete flow
- No user interaction

**Duration:** 2-3 minutes
**Best for:** Quick validation after script changes

---

### Example 3: Skip Setup (Already Created)

```powershell
# Skip setup, practice cutover only
.\Practice-DNSCutover.ps1 -SkipSetup
```

Use when:
- DNS aliases already exist from previous run
- Want to practice cutover multiple times
- Don't need to recreate test environment

---

### Example 4: Manual Testing (No Cleanup)

```powershell
# Leave environment for manual testing
.\Practice-DNSCutover.ps1 -SkipCleanup
```

Use when:
- Want to manually test DNS resolution
- Need to troubleshoot issues
- Want to run custom tests

**Remember to clean up manually later!**

---

## Production Cutover Checklist

### Pre-Cutover (1-2 weeks before)

- [ ] Practice with this script 2-3 times
- [ ] All team members trained
- [ ] DNS/Network specialist identified
- [ ] Rollback plan documented
- [ ] Communication plan ready
- [ ] Maintenance window scheduled

### Day Before Cutover

- [ ] Final practice run
- [ ] Verify new FCI is fully operational
- [ ] All logins/jobs imported to new FCI
- [ ] Final backup completed
- [ ] Business approval obtained
- [ ] Team on standby

### Cutover Day (30-60 minutes)

#### Pre-Cutover
- [ ] **T-15min:** Stop application / enable maintenance mode
- [ ] **T-10min:** Verify no active connections to old SQL
- [ ] **T-5min:** Final validation of new FCI
- [ ] **T-2min:** DNS resolution verification (old IP)
- [ ] **T-1min:** Team ready, rollback plan at hand

#### Cutover
- [ ] **T=0:** Run `.\04-SwitchDNSRecord.ps1 -DNSName 'SQLPROD' -NewIPAddress 'NEW_IP'`
- [ ] **T+30sec:** Flush DNS cache (`ipconfig /flushdns`)
- [ ] **T+1min:** Verify DNS resolution (new IP)
- [ ] **T+2min:** Test SQL connection (should hit new FCI)

#### Post-Cutover
- [ ] **T+5min:** Start application / disable maintenance mode
- [ ] **T+10min:** Verify application connectivity
- [ ] **T+15min:** Check application logs for errors
- [ ] **T+30min:** Monitor performance
- [ ] **T+60min:** Confirm stable operation

#### If Issues Occur
- [ ] **ROLLBACK:** Run `.\04-SwitchDNSRecord.ps1 -DNSName 'SQLPROD' -NewIPAddress 'OLD_IP'`
- [ ] **VERIFY:** Flush DNS, test connection, restart application
- [ ] **INVESTIGATE:** Analyze root cause before retry

---

## Troubleshooting

### Issue 1: DNS Resolution Not Working

**Symptoms:**
```
nslookup PROD.local
Server failed or No such host
```

**Solution:**
1. Check DNS Server is running
2. Verify you have DNS admin permissions
3. Check config.ini has correct domain name
4. Try running from Domain Controller

---

### Issue 2: DNS Cache Not Clearing

**Symptoms:**
```
nslookup still shows old IP after cutover
```

**Solution:**
```powershell
# Flush DNS cache (requires local admin)
ipconfig /flushdns

# Restart DNS client service (if flush doesn't work)
Restart-Service DnsCache

# Wait 30-60 seconds for propagation
Start-Sleep -Seconds 60
```

---

### Issue 3: SQL Connection Fails

**Symptoms:**
```
sqlcmd: Error connecting to SQL Server
```

**Solution:**
1. Verify FCI is online: `Get-ClusterResource | Where-Object {$_.ResourceType -eq "SQL Server"}`
2. Check SQL Server service: `Get-Service MSSQLSERVER`
3. Test direct connection: `sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"`
4. Check firewall: `Test-NetConnection -ComputerName SQLFCI01 -Port 1433`

---

### Issue 4: Permission Denied

**Symptoms:**
```
Access denied when creating DNS records
```

**Solution:**
1. Run PowerShell as Administrator
2. Verify you are member of DNSAdmins group
3. Run script from Domain Controller
4. Check DNS Server permissions

---

### Issue 5: Script Can't Find ConfigHelper.psm1

**Symptoms:**
```
Import-Module: Could not find ConfigHelper.psm1
```

**Solution:**
```powershell
# Verify script location
cd f:\\FCI-ConfigBased\optional

# ConfigHelper.psm1 should be in parent directory
Test-Path ..\ConfigHelper.psm1

# If missing, copy from root
Copy-Item f:\\ConfigHelper.psm1 f:\\FCI-ConfigBased\
```

---

## Key Learnings

### 1. Connection Strings Do NOT Change

```
BEFORE cutover:
Server=PROD.local;Database=MyDB;...
    ↓ resolves to Node1 (10.0.0.11)

AFTER cutover:
Server=PROD.local;Database=MyDB;...
    ↓ resolves to SQLFCI01 (10.0.0.20)

SAME CONNECTION STRING!
```

**This is why DNS cutover is powerful:**
- No application changes needed
- No connection string updates
- No client reconfiguration
- Works for 100-200 clients instantly

---

### 2. DNS Switch is Instant

**Timeline:**
- 🔧 **10 seconds:** Run DNS switch command
- 🔄 **30-60 seconds:** DNS propagation + cache flush
- ✅ **Total downtime:** 1-2 minutes

**Compare to alternatives:**
- Always On AG synchronization: Hours to days
- Backup/Restore: Hours (depending on DB size)
- Detach/Attach: 30-60 minutes
- Replication: Days to weeks

DNS cutover = **Fastest possible cutover method!**

---

### 3. Central Management via DNS

**Traditional approach (updating clients):**
```
Client 1: Server=SQLNODE1 → Update to SQLFCI01
Client 2: Server=SQLNODE1 → Update to SQLFCI01
Client 3: Server=SQLNODE1 → Update to SQLFCI01
...
Client 200: Server=SQLNODE1 → Update to SQLFCI01

❌ 200 changes required
❌ High risk of mistakes
❌ Cannot rollback easily
```

**DNS approach:**
```
All clients: Server=SQLPROD
    ↓
Domain Controller: SQLPROD = SQLNODE1 → SQLFCI01
    ↓
All clients now use SQLFCI01

✅ 1 change on DC
✅ Zero client changes
✅ Instant rollback possible
```

**This is the power of DNS cutover!**

---

### 4. Rollback is Equally Fast

**If issues occur:**
```powershell
# Instant rollback (30 seconds)
.\04-SwitchDNSRecord.ps1 -DNSName 'PROD' -NewIPAddress 'OLD_IP'
ipconfig /flushdns
# Done! Back to old SQL
```

**Compare to alternatives:**
- Always On AG failback: 5-10 minutes
- Restore from backup: Hours
- Rebuild AG: Hours
- Replication reversal: Days

**DNS rollback = Instant!**

---

## Production Considerations

### DNS TTL (Time To Live)

**Before cutover:**
1. Lower DNS TTL to 60 seconds (1-2 days before cutover)
2. This ensures faster DNS propagation
3. Default TTL is often 15-60 minutes

**How to check current TTL:**
```powershell
Resolve-DnsName SQLPROD.local | Select-Object Name, TTL
```

**How to set TTL:**
```powershell
# On Domain Controller
Set-DnsServerResourceRecord -ZoneName "PROD.local" -Name "SQLPROD" `
    -NewTimeToLive (New-TimeSpan -Seconds 60)
```

---

### DNS Cache Management

**Client-side cache:**
- Windows caches DNS for 15-60 minutes by default
- Must flush cache on application servers: `ipconfig /flushdns`
- Consider restarting application pool/service for immediate effect

**DNS Server cache:**
- DNS servers also cache records
- Propagation typically takes 30-60 seconds
- Lower TTL helps minimize this

**Best practice:**
1. Set TTL to 60 seconds (day before cutover)
2. Flush cache on all application servers during cutover
3. Restart critical applications if needed

---

### SPN (Service Principal Name) Considerations

**What are SPNs?**
- Required for Kerberos authentication
- Must be registered for SQL Server service account
- Format: `MSSQLSvc/SQLPROD.local:1433`

**After DNS cutover:**
```powershell
# Old SPN (on old SQL service account)
MSSQLSvc/SQLPROD.local:1433 → points to old SQL

# New SPN (on new FCI service account)
MSSQLSvc/SQLPROD.local:1433 → must point to new FCI

# IMPORTANT: Cannot test SPNs until DNS points to new FCI!
```

**SPN Registration (during cutover):**
```powershell
# Remove old SPN (if still registered)
setspn -D MSSQLSvc/SQLPROD.local:1433 OLD_SERVICE_ACCOUNT

# Register new SPN on FCI service account
setspn -A MSSQLSvc/SQLPROD.local:1433 NEW_SERVICE_ACCOUNT

# Verify
setspn -L NEW_SERVICE_ACCOUNT
```

**Why this matters:**
- Without correct SPNs, Kerberos auth fails
- Applications fall back to NTLM (slower, less secure)
- Must have AD specialist on standby during cutover

**See also:** `PROJEKT-TERV-FCI.md` FÁZIS 5 for detailed SPN procedures

---

## Related Documentation

### Primary Documents

- **Migration Plan:** `PROJEKT-TERV-FCI.md` (full project plan in Hungarian)
- **Production Scripts:** `f:\\FCI-ConfigBased\migration\` (actual migration scripts)
- **DNS Switch Script:** `f:\\FCI-ConfigBased\dc\04-SwitchDNSRecord.ps1` (production DNS switch)

### Phase-Specific Documentation

- **Assessment:** `00-AssessSourceFCI.ps1` (inventory source FCI)
- **Export:** `02-ExportServerObjects.ps1` (logins, jobs, etc.)
- **Cutover:** `04-CutoverToNewFCI.ps1` (cutover procedure)
- **Validation:** `07-Validation.ps1` (post-cutover validation)

---

## FAQ

### Q: How many times should I practice before production?

**A:** Minimum 2-3 times, ideally with full team:
1. **First run:** Learn the steps (interactive mode)
2. **Second run:** Practice team coordination (interactive mode)
3. **Third run:** Full simulation with timing (automated mode to verify, then interactive)

### Q: Can I run this in production?

**A:** ❌ **NO!** This script is **LAB ONLY!**

It creates test DNS aliases that would conflict with production names. For production, use:
- `04-SwitchDNSRecord.ps1` (DNS switch)
- `04-CutoverToNewFCI.ps1` (full cutover procedure)

### Q: What if DNS switch fails?

**A:** The script validates DNS switch completed successfully. If validation fails:
1. Check DNS Server is accessible
2. Verify DNS admin permissions
3. Check for DNS replication issues
4. Try running command manually
5. Contact AD/Network specialist

### Q: How long does cutover take in production?

**A:** Typical timeline:
- **DNS switch:** 30 seconds
- **DNS propagation:** 30-60 seconds
- **Cache flush + validation:** 1-2 minutes
- **Total downtime:** 2-5 minutes

With preparation, cutover is **very fast**!

### Q: What if I forget to flush DNS cache?

**A:** Applications may continue connecting to old SQL for 15-60 minutes (default TTL).

**Solution:**
- Flush cache manually: `ipconfig /flushdns`
- Restart application pool/service
- Or wait for TTL to expire

This is why we practice!

### Q: Can I practice without Domain Controller access?

**A:** Not fully. DNS modifications require DC access or DNS admin permissions.

**Partial practice:**
- Run pre-cutover validation steps
- Practice SQL connection testing
- Review DNS switch commands
- Skip actual DNS modifications

### Q: What if rollback doesn't work?

**A:** Rollback is the same command in reverse:

```powershell
# Cutover
.\04-SwitchDNSRecord.ps1 -DNSName 'PROD' -NewIPAddress 'NEW_IP'

# Rollback
.\04-SwitchDNSRecord.ps1 -DNSName 'PROD' -NewIPAddress 'OLD_IP'
```

If rollback fails:
1. Manual DNS record modification via DNS Manager GUI
2. Delete PROD record, recreate with old IP
3. Flush DNS cache on all clients
4. Restart application

**This is why we practice!** Identify issues in LAB, not production.

---

## Summary

### What This Script Provides

✅ **Realistic simulation** of production DNS cutover
✅ **Safe LAB environment** with no production impact
✅ **Step-by-step guidance** for learning
✅ **Automated validation** of each step
✅ **Rollback practice** for emergency scenarios
✅ **Team coordination** practice

### Key Takeaways

1. **DNS cutover is FAST** - 30-60 seconds downtime
2. **Connection strings NEVER change** - central management via DNS
3. **Rollback is instant** - same command in reverse
4. **Practice makes perfect** - run 2-3 times before production
5. **Team coordination matters** - DBA + AD/Network specialist

### Production Readiness

After practicing with this script, you will:
- ✅ Understand DNS cutover procedure
- ✅ Know how to validate each step
- ✅ Be confident in rollback procedure
- ✅ Understand timing and coordination
- ✅ Be ready for production cutover

---

**Good luck with your cutover practice!**

**Questions or issues?** Review `PROJEKT-TERV-FCI.md` or contact István Sáfár.
