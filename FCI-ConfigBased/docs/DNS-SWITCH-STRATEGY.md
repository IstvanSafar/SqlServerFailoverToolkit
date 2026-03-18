# DNS Switch Strategy - FCI Migration

**Connection string does NOT change. No configuration on 100-200 machines. No new name.**

---

## Environment Details

| Parameter | Source (old) | Target (new) |
|-----------|--------------|-------------|
| **FCI name** | OLDSQLFCI | SQLCLUSTER01 |
| **FCI IP** | x.x.x.54 | x.x.x.103 |
| **Domain** | corp.local | corp.local |
| **Service Account** | CORP\svc_sql_old | CORP\svc_sql |
| **DNS Server** | x.x.x.32 | x.x.x.32 |
| **Domain Controller** | FCIDC01 | FCIDC01 |

---

## The Problem

- 100-200 client machines
- Connection string: `Server=OLDSQLFCI;Database=...`
- **Cannot change** connection strings
- **Cannot** install SQL Client Alias on 100-200 machines
- **Parallel testing is needed** (old + new FCI side by side)

---

## THE SOLUTION: DNS A Record Switch

**Principle:** The **DNS silently redirects** the old name to the new IP.

### How It Works?

```
CLIENT APPLICATION (unchanged!)
  |
  Server=OLDSQLFCI;Database=ProductionDB;...
  |
DNS LOOKUP
  |
  OLDSQLFCI --> IP address?
  |
+-------------------------------------------+
|         DNS A RECORD (FCIDC01)            |
|                                           |
|  DURING PARALLEL RUNNING:                 |
|  OLDSQLFCI --> x.x.x.54 (old FCI IP)     |
|                                           |
|  AFTER CUTOVER:                           |
|  OLDSQLFCI --> x.x.x.103 (NEW IP!)       |
+-------------------------------------------+
  |
SQL SERVER FCI
  (old IP --> new IP switch)
```

---

## Implementation Steps

### PHASE 1: Check Current State

**Verify the current DNS configuration:**

```powershell
# On the Domain Controller (FCIDC01)
# Query source FCI IP
nslookup OLDSQLFCI.corp.local x.x.x.32

# Or with PowerShell:
Resolve-DnsName -Name "OLDSQLFCI.corp.local" -Server x.x.x.32
```

**Output:**
```
Name:    OLDSQLFCI.corp.local
Address: x.x.x.54
```

---

### PHASE 2: Parallel Running Setup

**Current state (Production):**

```
DNS Configuration:
  OLDSQLFCI.corp.local    --> x.x.x.54  (old FCI IP)
  SQLCLUSTER01.corp.local  --> x.x.x.103 (new FCI IP)

FCI Servers:
  x.x.x.54   - Old FCI (OLDSQLFCI, production)
  x.x.x.103  - New FCI (SQLCLUSTER01, test)

Client Connection:
  Server=OLDSQLFCI;...
    | DNS lookup
  x.x.x.54 (old FCI - PRODUCTION traffic)

Testing:
  Server=SQLCLUSTER01;... (direct, test connection string)
    | DNS lookup
  x.x.x.103 (new FCI - TEST traffic)
```

**Advantages:**
- Production traffic: OLDSQLFCI --> old IP (uninterrupted)
- Test traffic: SQLCLUSTER01 --> new IP (independent testing)
- No changes on client side

---

### PHASE 3: Cutover - DNS Switch

**When you are ready to cut over:**

```powershell
# On the Domain Controller (FCIDC01), with Domain Admin rights
# PowerShell DNS Server module

# 1. Delete old record
Remove-DnsServerResourceRecord -ZoneName "corp.local" `
    -Name "OLDSQLFCI" -RRType A -Force

# 2. Create new record with new IP
Add-DnsServerResourceRecordA -ZoneName "corp.local" `
    -Name "OLDSQLFCI" `
    -IPv4Address "x.x.x.103" `
    -TimeToLive 00:05:00

# 3. Verify
Get-DnsServerResourceRecord -ZoneName "corp.local" -Name "OLDSQLFCI"
```

**Result:**

```
DNS Configuration (MODIFIED!):
  OLDSQLFCI.corp.local    --> x.x.x.103 (NEW FCI IP!)
  SQLCLUSTER01.corp.local  --> x.x.x.103 (same)

Client Connection (UNCHANGED!):
  Server=OLDSQLFCI;...
    | DNS lookup
  x.x.x.103 (NEW FCI!)

Application:
  - Connection string: UNCHANGED
  - Changes on client machines: NONE
  - Configuration: NONE
```

---

### PHASE 4: DNS Cache Flush (Optional, Speeds Up Propagation)

**DNS cache propagation:**

```powershell
# On client machines (optional, speeds up):
ipconfig /flushdns

# Or push via Group Policy:
# Computer Configuration --> Policies --> Windows Settings --> Scripts
# --> Startup --> ipconfig /flushdns
```

**Timing:**
- DNS server: **immediate** (change takes effect instantly)
- Client DNS cache: **1-5 minutes** (depends on TTL)
- Application connection pool: **varies** (depends on pool timeout)

**Speed-up options:**
1. DNS cache flush on client machines
2. Application restart (connection pool refresh)

---

## Kerberos Authentication

**Potential issue:** Integrated Security (Windows Auth) with Kerberos tickets.

### Problem

```
Client requests a Kerberos ticket for:
  SPN: MSSQLSvc/OLDSQLFCI.corp.local:1433

But the SPN registered on the new FCI is:
  MSSQLSvc/SQLCLUSTER01.corp.local:1433

--> SPN mismatch --> Kerberos auth failure!
```

### Solution: SPN Duplication (Recommended)

```cmd
# On the Domain Controller or with Domain Admin rights:

# Register the OLDSQLFCI SPN on the NEW FCI service account:
setspn -S MSSQLSvc/OLDSQLFCI.corp.local:1433 CORP\svc_sql
setspn -S MSSQLSvc/OLDSQLFCI.corp.local CORP\svc_sql

# Verify:
setspn -L CORP\svc_sql

# Output:
#   Registered ServicePrincipalNames for CN=svc_sql,...:
#     MSSQLSvc/SQLCLUSTER01.corp.local:1433
#     MSSQLSvc/SQLCLUSTER01.corp.local
#     MSSQLSvc/OLDSQLFCI.corp.local:1433  <-- ADDED!
#     MSSQLSvc/OLDSQLFCI.corp.local       <-- ADDED!
```

**With this, Kerberos auth works with both names:**
- `Server=OLDSQLFCI` --> Kerberos ticket for OLDSQLFCI SPN --> works
- `Server=SQLCLUSTER01` --> Kerberos ticket for SQLCLUSTER01 SPN --> works

### NTLM Fallback (Not Recommended)

If you don't register the SPNs, Kerberos will fail but **NTLM fallback** will work.

**Disadvantages:**
- Slower (extra roundtrip)
- Less secure
- Double-hop scenarios do not work

**Do not use in production!**

---

## Rollback Plan

### If Issues Arise:

```powershell
# On the Domain Controller (FCIDC01) - Immediate rollback:

# 1. Delete new record
Remove-DnsServerResourceRecord -ZoneName "corp.local" `
    -Name "OLDSQLFCI" -RRType A -Force

# 2. Restore old IP
Add-DnsServerResourceRecordA -ZoneName "corp.local" `
    -Name "OLDSQLFCI" `
    -IPv4Address "x.x.x.54" `
    -TimeToLive 00:05:00

# OLDSQLFCI --> old IP (restored!)
```

**Duration:** < 1 minute

**Client impact:**
- DNS cache flush (optional, speeds up)
- Application reconnection happens automatically

---

## Comparison - Why Is This the Best?

| Solution | Conn. String Change | Client Config | Centralized | Rollback | 100-200 Machines |
|----------|---------------------|---------------|-------------|----------|-----------------|
| SQL Client Alias | 1x (to alias) | Everywhere | No | Difficult | Impossible |
| DNS CNAME (new name) | 1x (to alias) | None | Yes | Moderate | Moderate |
| **DNS A Record Switch** | **NONE!** | **None** | **Yes** | **< 1 min** | **Best** |

**DNS A Record Switch advantages:**
- **NO connection string change** (at all!)
- **NO client configuration** (100-200 machine problem solved)
- Centralized management (FCIDC01 only)
- Fast cutover (< 1 minute)
- Simple rollback (< 1 minute)
- Parallel running support

---

## Complete Migration Example

### Initial State

```
Production FCI:
  Name: OLDSQLFCI
  IP: x.x.x.54
  DNS: OLDSQLFCI.corp.local --> x.x.x.54

Application:
  Server=OLDSQLFCI;Database=ProductionDB;Integrated Security=true;

Client machines: ~150
```

### New FCI Deployment

```
New FCI deployment:
  Name: SQLCLUSTER01
  IP: x.x.x.103
  Cluster: SQLFCI01
  Nodes: SQLNODE01 (x.x.x.100), SQLNODE02 (x.x.x.101)
```

### Log Shipping Setup

```
Log shipping: OLDSQLFCI --> SQLCLUSTER01
Continuous sync: 2-4 weeks
```

### Parallel Running (2-4 weeks)

```
Production:
  Server=OLDSQLFCI --> x.x.x.54 (old)

Test:
  Server=SQLCLUSTER01 --> x.x.x.103 (new, test)
```

### Cutover (45-60 minutes downtime)

```powershell
# 1. Stop applications
# 2. Close DBs (SINGLE_USER, OFFLINE)
# 3. Final tail-log backup + restore
# 4. Server objects import

# 5. DNS SWITCH (< 1 minute) - on FCIDC01:
Remove-DnsServerResourceRecord -ZoneName "corp.local" -Name "OLDSQLFCI" -RRType A -Force
Add-DnsServerResourceRecordA -ZoneName "corp.local" -Name "OLDSQLFCI" -IPv4Address "x.x.x.103"

# 6. SPN registration
setspn -S MSSQLSvc/OLDSQLFCI.corp.local:1433 CORP\svc_sql
setspn -S MSSQLSvc/OLDSQLFCI.corp.local CORP\svc_sql

# 7. Validation
# 8. Start applications
```

### Result

```
Application: UNCHANGED!
  Server=OLDSQLFCI;Database=ProductionDB;...

DNS (MODIFIED):
  OLDSQLFCI.corp.local --> x.x.x.103 (new IP!)

Connection:
  OLDSQLFCI --> x.x.x.103 --> SQLCLUSTER01 FCI

Client machines: NO changes (~150 machines untouched!)
```

---

## Checklist

### Preparation
- [ ] New FCI deployed (SQLCLUSTER01)
- [ ] New FCI IP: x.x.x.103
- [ ] Domain Admin access (FCIDC01)
- [ ] Old FCI DNS name: OLDSQLFCI
- [x] Old FCI IP: x.x.x.54

### Parallel Running
- [ ] DNS: OLDSQLFCI --> old IP (production)
- [ ] DNS: SQLCLUSTER01 --> x.x.x.103 (test)
- [ ] Log shipping working
- [ ] Test connection working on new FCI

### Cutover
- [ ] Final tail-log backup + restore
- [ ] Server objects import
- [ ] DNS switch executed
- [ ] SPNs registered (CORP\svc_sql)
- [ ] DNS cache flush (optional)
- [ ] Validation successful
- [ ] Applications tested

### Post-Cutover
- [ ] Client machines working (~150 machines)
- [ ] No connection string errors
- [ ] Kerberos auth working
- [ ] Performance OK
- [ ] Rollback plan ready (30 days)

---

## Summary

**Simplest solution for 100-200 machines:**

1. **NO** SQL Client Alias needed (unmanageable)
2. **NO** new DNS name needed
3. **Connection string does NOT change** (at all!)
4. **Only DNS change** on Domain Controller (FCIDC01)
5. **Parallel running** works (2-4 weeks of testing)
6. **Cutover:** < 1 minute (DNS switch)
7. **Rollback:** < 1 minute (DNS switch back)

**Key:** DNS A Record manipulation + SPN registration

---

**PROJECT:** FCI Migration
**DOCUMENT:** DNS Switch Strategy
**VERSION:** 2.0
**DATE:** 2026-01-19

**This is the simplest production-grade solution for FCI migration without connection string changes.**

Sources:

https://port1433.com/2016/08/03/using-dns-aliases-to-manage-database-connections

https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/register-a-service-principal-name-for-kerberos-connections?view=sql-server-ver17

https://dba.stackexchange.com/questions/229387/are-cname-aliases-for-connection-strings-a-good-idea

https://techcommunity.microsoft.com/blog/azuresqlblog/minimize-the-downtime-when-migrating-sql-workloads-to-azure-sql-managed-instance/3944585

https://dba.stackexchange.com/questions/72466/migrating-sql-database-to-a-new-sql-server
