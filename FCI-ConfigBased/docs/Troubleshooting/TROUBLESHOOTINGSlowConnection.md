**Environment:** LAB - SQL Server 2022 FCI (FCIDB02)
**Author:** István Sáfár
**Date:** 2026-01-03

> **Note:** These are real LAB experiences. Can be incorporated into the main TROUBLESHOOTING.md later.

---

## 1. FIREWALL: Slow SQL Connection with Domain Firewall Enabled

### Problem

**Symptom:**
- Firewall **DISABLED**: SQL connection fast (65-70 ms)
- Firewall **ENABLED**: SQL connection slow (or timeout)
- Test-NetConnection: 1230-1684 ms (slow)

**Environment:**
- Windows Server 2022
- SQL Server 2022 FCI
- Domain-joined cluster
- VMware LAB environment

### Root Cause

**SQL Server installer did NOT create the firewall rules** (or they were deleted).

With Windows Firewall enabled:
- SQL port (1433) has **no explicit Allow rule**
- Windows tries to pass traffic using "best-effort" (implicit rules)
- **Overhead** → slow connection or timeout

### Diagnostics

```powershell
# 1. Check if SQL firewall rules exist:
Get-NetFirewallRule -DisplayName "*SQL*"

# If NO output → No SQL rule! (this is the problem)
```

**Expected result:**
```
(No output)
```

### Solution

#### MINIMAL solution (RECOMMENDED for LAB/Production):

```powershell
# SQL Server Engine port only (1433 TCP):
New-NetFirewallRule `
    -DisplayName "SQL Server - Engine Port 1433" `
    -Direction Inbound `
    -Protocol TCP `
    -LocalPort 1433 `
    -Action Allow `
    -Enabled True `
    -Profile Domain `
    -Description "SQL Server FCI Engine"

# SQL Browser (1434 UDP):
New-NetFirewallRule `
    -DisplayName "SQL Server - Browser Service (UDP)" `
    -Direction Inbound `
    -Protocol UDP `
    -LocalPort 1434 `
    -Action Allow `
    -Enabled True `
    -Profile Domain `
    -Description "SQL Browser service for instance discovery"

# DAC - Dedicated Admin Connection (1434 TCP):
New-NetFirewallRule `
    -DisplayName "SQL Server - DAC (TCP)" `
    -Direction Inbound `
    -Protocol TCP `
    -LocalPort 1434 `
    -Action Allow `
    -Enabled True `
    -Profile Domain `
    -Description "Dedicated Admin Connection (DAC)"
```

**OR use the simplified script:**

```powershell
# Run on BOTH nodes:
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\08-OpenFirewall.ps1
```

**Why the minimal solution is better:**
- Only 3 rules (not 10+)
- Domain profile ONLY (secure)
- Does NOT touch cluster rules (they are automatic)
- Simple, easy to debug

### Result

**Before:**
- Firewall enabled: Slow or timeout
- Firewall disabled: 65-70 ms

**After:**
- Firewall enabled + SQL rules: **65-70 ms**
- No performance loss!

### Key Findings

1. **Cluster rules are automatic:**
   - Failover Clusters: 22 rules (auto-enabled)
   - File and Printer Sharing: 16 rules (auto-enabled)
   - **NO manual configuration needed!**

2. **Profile: Domain vs Any:**
   - `Profile Domain` = Secure, domain environment only
   - `Profile Any` = Domain + Private + Public (too broad!)
   - **LAB/Production: Domain profile ONLY!**

3. **08-OpenFirewall.ps1 was too complex:**
   - Old version: 345 lines, 10+ rules, Profile Any
   - New version: 171 lines, 3 rules, Profile Domain
   - **Simplicity = reliability**

---

## 2. DAC (Dedicated Admin Connection) Not Working on FCI

### Problem

**Symptom:**
```powershell
sqlcmd -S ADMIN:127.0.0.1 -E
# Error: Could not establish dedicated administrator connection (DAC) on default port.
# Make sure that DAC is enabled [258].
```

**Environment:**
- SQL Server 2022 FCI
- DAC enabled (remote admin connections = 1)
- Error log shows: "listening remotely on port 1434"
- But local connection (127.0.0.1) does NOT work!

### Root Cause

**SQL Server FCI ONLY listens on the VNN (Virtual Network Name) IP, NOT on localhost!**

**Error log:**
```
Dedicated admin connection support was established for listening remotely on port 1434.
Server is listening on [ 192.168.48.24 <ipv4> 1434].  <- VNN IP!
Started listening on listener network name 'FCIDB02' (VNN).
```

**FCI behavior:**

| IP address | Standalone SQL | FCI SQL |
|------------|----------------|---------|
| `127.0.0.1` (localhost) | Works | **Does NOT work** |
| `192.168.48.24` (VNN IP) | N/A | **Works** |
| `FCIDB02` (VNN Name) | N/A | **Works** |

**This is NORMAL and EXPECTED FCI behavior!**

The FCI is a clustered resource (not a local service), so it is only accessible via the cluster VNN IP/Name.

### Diagnostics

```powershell
# 1. Check remote admin connections setting:
sqlcmd -S FCIDB02 -E -Q "SELECT name, value_in_use FROM sys.configurations WHERE name = 'remote admin connections'"

# Expected: value_in_use = 1

# 2. Check SQL Server error log:
$errorLog = "C:\Program Files\Microsoft SQL Server\MSSQL16.MSSQLSERVER\MSSQL\Log\ERRORLOG"
Get-Content $errorLog | Select-String -Pattern "Dedicated admin"

# Expected:
# Dedicated admin connection support was established for listening remotely on port 1434.
# Server is listening on [ 192.168.48.24 <ipv4> 1434].
```

### Solution

#### Does NOT work (on FCI):
```powershell
sqlcmd -S ADMIN:127.0.0.1 -E
sqlcmd -S localhost,1434 -A -E
```

#### Works (on FCI):
```powershell
# 1. ADMIN prefix + VNN Name (RECOMMENDED):
sqlcmd -S ADMIN:FCIDB02 -E

# 2. ADMIN prefix + VNN IP:
sqlcmd -S ADMIN:192.168.48.24 -E

# 3. Explicit port + -A flag + VNN IP:
sqlcmd -S 192.168.48.24,1434 -A -E
```

### Enable Remote Admin Connections

If not yet enabled:

```powershell
sqlcmd -S FCIDB02 -E -Q "EXEC sp_configure 'show advanced options', 1; RECONFIGURE; EXEC sp_configure 'remote admin connections', 1; RECONFIGURE;"
```

**IMPORTANT:** Sometimes an SQL Server restart is needed for the setting to take effect!

```powershell
# FCI restart:
Stop-ClusterGroup "SQL Server (MSSQLSERVER)"
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
```

### Result

```powershell
sqlcmd -S ADMIN:FCIDB02 -E -Q "SELECT @@SERVERNAME AS Server"
# Output: FCIDB02
# [OK] DAC works!
```

---

## 3. Test-NetConnection Slow (1200-1700 ms) - But SQL Connection Is Fast!

### Problem

**Symptom:**
```powershell
.\TEST-SQL-Connection-Speed.ps1

# Output:
[TEST 2] TCP Port 1433 Connection
  Attempt 1 : 1357 ms
  Attempt 2 : 1203 ms
  Port 1433 Average: 1230 ms  <- SLOW!

[TEST 3] SQL Connection (Windows Auth)
  Attempt 1 : 207 ms
  Attempt 2 : 67 ms
  Attempt 3 : 65 ms
  SQL Connection Average: 66 ms  <- FAST!
```

**Misleading warning:**
```
[ISSUE] TCP connection is very slow! Firewall or network issue.
```

### Root Cause

**Test-NetConnection PowerShell overhead in VMware environment!**

The `Test-NetConnection` command involves:
- Windows TCP/IP stack API calls
- Firewall API queries (even when disabled)
- Port scanning logic
- VMware virtual switch overhead
- **INHERENTLY SLOW BY NATURE!**

**The ACTUAL SQL connection (TEST 3) is FAST (65-70 ms)!**

### Diagnosis

**Test-NetConnection ≠ SQL Connection speed!**

| Test | LAB VMware | Production VMware | Physical |
|------|------------|-------------------|---------|
| `Test-NetConnection` | **1000-2000 ms** | 200-800 ms | 50-200 ms |
| **Actual SQL connection** | **65-70 ms** | 100-300 ms | 50-150 ms |

**`Test-NetConnection` is ALWAYS slower than actual SQL connection!**

### Solution

**IGNORE the Test-NetConnection result!**

**ONLY the SQL Connection (TEST 3) matters:**
- 65-70 ms in LAB VMware = **EXCELLENT!**
- First connection (cold start): 200 ms = Normal (Kerberos ticket cache)
- Subsequent connections: 65-70 ms = Cached, optimal

**Script update needed:**
- Add a warning that Test-NetConnection is irrelevant
- Or use PowerShell SQL connection test instead of `Test-NetConnection`

### Expected Values in LAB

```
DNS Resolution:       1-5 ms        Excellent
Test-NetConnection:   1000-2000 ms  Irrelevant (PowerShell overhead)
SQL Connection:       65-70 ms      EXCELLENT! (this is what matters!)
```

**If SQL Connection < 100 ms in LAB → EVERYTHING IS FINE!**

---

## 4. "DISTRIBUTED_NETWORK_NAME is NOT defined" Message in SQL Error Log

### Problem

**Symptom:**

SQL Server error log shows:
```
DISTRIBUTED_NETWORK_NAME is NOT defined for FCI, listen to VNN IP address.
No user action is required.
```

**Question:** Is this an error? Does something need to be done?

### Root Cause

**This is NOT AN ERROR! It is an informational message!**

**Explanation:**

SQL Server FCI can operate in two network naming modes:

1. **VNN (Virtual Network Name)** - Standard on-premises FCI
   - Uses cluster VNN IP
   - Default port: 1433
   - Client connection: `Server=FCIDB02;Database=myDB`
   - **THIS IS NORMAL FOR ON-PREMISES FCI!**

2. **DNN (Distributed Network Name)** - Azure SQL FCI optimization
   - Eliminates Azure Load Balancer
   - Faster failover in Azure
   - Client connection: `Server=FCIDB02-DNN;MultiSubnetFailover=True`
   - **ONLY USEFUL IN AZURE!**

**The message means:**
> "DNN is not configured, using VNN mode (on-premises standard)"

### Solution

**NO ACTION REQUIRED!**

This is an **informational message**, NOT an error or warning!

**On-premises FCI:** VNN mode = CORRECT configuration
**Azure FCI:** DNN mode = Optional optimization

**Reference:**
- See: `CLAUDE.md` - Technical Architecture: VNN vs DNN section
- Microsoft documentation: VNN = default on-premises mode

### Summary

```
VNN mode:  Standard, RECOMMENDED for on-premises FCI
DNN mode:  Azure-specific optimization (not needed on-premises)
```

**If you see this message → EVERYTHING IS FINE!**

---

## 5. Cluster Network - 1 NIC vs 2 NIC Confusion

### Problem

**Common question:**
> "How many NICs does a cluster need? If I use only 1 NIC, cluster validation writes an ERROR!"

**Symptom:**
- Cluster validation report: **WARNING** (not ERROR!)
- "The network should not have single points of failure"
- "Consider using multiple network adapters or network adapter teaming"

**Source of confusion:**
- Old guidance (before Windows Server 2003/2008): "2 NICs are mandatory!"
- Modern practice (Windows Server 2008+): "1 NIC works, 2 NICs recommended!"

### Historical Context (Brent Ozar's explanation)

#### **BEFORE (Windows Server 2003 era):**

**Separate heartbeat network was REQUIRED:**
- Crossover cable between the two nodes (physically separate)
- ONLY cluster heartbeat traffic (nothing else!)
- **Complicated configuration** (KB 258750 - legendary article, almost everyone got it wrong)
- If heartbeat network went down → cluster panic → failover

**Brent Ozar:**
> "Cluster nodes used to keep tabs on each other, and if they couldn't reach a node, they'd freak out. To minimize the freakiness, we used a separate heartbeat network that didn't handle any other traffic than just cluster chatter. This was a giant pain, and almost nobody got the configuration quite right."

#### **TODAY (Windows Server 2008+ and 2022):**

**"Less freaky and more friendly":**
- Cluster **uses ANY available network** for heartbeat
- **NO separate heartbeat network needed!**
- 1 NIC = works (cluster communicates over it)
- 2 NICs = better (if one fails, continues on the other)

**Brent Ozar:**
> "Windows Server 2008's failover cluster networking is less freaky and more friendly: it'll use whatever networks it can to reach the other nodes. We need to make sure that all of our networks are highly available. That highly available part is key – preferably we've got **two network cards in a teamed pair**, and we **test before go-live** to make sure the cluster stays up if a patch cable goes down."

### Microsoft Official Documentation

**Source:** [Failover clustering hardware requirements and storage options](https://learn.microsoft.com/en-us/windows-server/failover-clustering/clustering-requirements)

> "If you connect cluster nodes with a single network, the network **should pass the redundancy requirement** in Validate a Configuration. However, you should also **see a message in the report that says that the network shouldn't have single points of failure**."

**Best practice:**
> "In the network infrastructure that connects your cluster nodes, **avoid having single points of failure**. For example, you can connect your cluster nodes by **multiple, distinct networks**. You can also connect your cluster nodes using a network with **teamed network adapters, redundant switches, redundant routers**, or similar hardware that removes single points of failure."

### 1 NIC vs 2 NIC Comparison

| Configuration | Microsoft Support | Cluster Validation | LAB | Production |
|---------------|-------------------|-------------------|-----|------------|
| **1 NIC** | Supported | **WARNING** ("single point of failure") | **Fine** | Risky |
| **2 NICs (separate)** | Supported | PASS | Too complex | Better (redundancy) |
| **NIC Teaming** | Supported | PASS | Overkill | **BEST** (highly available) |

### Diagnostics

```powershell
# 1. Check how many NICs:
Get-NetAdapter | Where-Object {$_.Status -eq 'Up'} | Format-Table Name, InterfaceDescription, Status, LinkSpeed -AutoSize

# 2. Cluster networks:
Get-ClusterNetwork | Format-Table Name, Role, Address, AutoMetric -AutoSize

# 3. Cluster validation (network only):
Test-Cluster -Node Node1, Node2 -Include "Network"

# 4. Validation report location:
# C:\Windows\Cluster\Reports\Validation Report ...
```

**Expected result (1 NIC):**
```
Get-ClusterNetwork output:
Name              Role                Address          AutoMetric
Cluster Network 1 ClusterAndClient    192.168.48.0/20  True

1 network = "ClusterAndClient" role
Heartbeat + Management + Client traffic ALL on this
THIS IS FINE in modern clusters (since 2008)!

Validation report:
[WARNING] Network - Validate Network Communication
  "The network should not have single points of failure."
  → This is a WARNING, NOT an ERROR!
  → Cluster functions normally!
```

### Solution / Recommendation

#### **LAB/TEST Environment:**

```
1 NIC IS PERFECTLY FINE
Cluster works
SQL Server FCI works
⚠️ Validation WARNING: IGNORE IT
No separate heartbeat network needed (old requirement!)
No NIC teaming needed
```

**Configuration:**
```powershell
# Node1:
#   - NIC1: 192.168.48.11 (Management + Heartbeat + Client + iSCSI)

# Node2:
#   - NIC1: 192.168.48.12 (Management + Heartbeat + Client + iSCSI)

# Cluster network:
#   - Cluster Network 1: Role = ClusterAndClient
```

#### **PRODUCTION Environment:**

**OPTION A: 2 NICs (separate management + heartbeat):**
```
Redundancy (1 NIC failure → cluster continues)
Validation: PASS
More complex configuration (network metrics!)
No separate heartbeat network needed logically (cluster uses both)
```

**Configuration:**
```powershell
# Node1:
#   - NIC1: 192.168.48.11 (Management + Client + iSCSI, Metric 10)
#   - NIC2: 10.0.0.11 (Backup path, Metric 20)

# Node2:
#   - NIC1: 192.168.48.12 (Management + Client + iSCSI, Metric 10)
#   - NIC2: 10.0.0.12 (Backup path, Metric 20)

# Cluster networks:
#   - Cluster Network 1: Role = ClusterAndClient (192.168.48.0/20)
#   - Cluster Network 2: Role = ClusterOnly (10.0.0.0/24, backup path)
```

**IMPORTANT:** If you use 2 NICs, **network metrics configuration is CRITICAL!**
- See: TROUBLESHOOTING guide - Network Interface Metrics Misconfiguration

**OPTION B: NIC Teaming (RECOMMENDED per Brent Ozar):**
```
2 physical NICs → 1 logical teamed interface
1 physical NIC fails → other takes over
Cluster sees 1 network (simple!)
Validation: PASS
"Highly available networks" <- Brent Ozar's recommendation
```

**Configuration:**
```powershell
# Node1 + Node2:
New-NetLbfoTeam -Name "Team1" -TeamMembers "Ethernet", "Ethernet 2" -TeamingMode SwitchIndependent -LoadBalancingAlgorithm Dynamic

# Cluster sees:
Get-ClusterNetwork
# Output:
# Name              Role                Address
# Cluster Network 1 ClusterAndClient    192.168.48.0/20

# 1 logical network
# 2 physical NIC redundancy (one fails → other takes over)
# Simple configuration (no metric issues!)
```

### Testing (Before Production Go-Live)

**Brent Ozar's recommendation:**
> "Test before go-live to make sure the cluster stays up if a patch cable goes down."

```powershell
# Test 1: Unplug one network cable (physically!)
# Expected: Cluster continues (NO failover)

# Test 2: Re-run cluster validation
Test-Cluster -Node Node1, Node2 -Include "Network"

# Test 3: Check cluster heartbeat
Get-ClusterNetwork | Format-Table Name, State, Role -AutoSize

# Expected: State = Up (even after 1 NIC/cable goes down)
```

### Conclusion

**Modern Windows Server cluster (since 2008):**
- **NO separate heartbeat network needed** (old requirement!)
- **1 NIC works** (acceptable for LAB/TEST)
- **2 NICs or teaming recommended** (production redundancy)
- **Validation WARNING ≠ ERROR** (1 NIC warning is normal)

**Key concept (Brent Ozar):**
> "Highly available networks" = NIC teaming or multiple NICs

**References:**
- [Microsoft Learn - Failover clustering requirements](https://learn.microsoft.com/en-us/windows-server/failover-clustering/clustering-requirements)
- [Brent Ozar - Cluster Heartbeat Networks](https://www.brentozar.com/) (SQL Server clustering best practices)

### Script Changes (for 1 NIC configuration)

**NO script changes needed!**

**Installation sequence with 1 NIC configuration:**
```
01-CheckPrerequisites.ps1
02-InitializeLocalDisks.ps1
03-InstallFeatures.ps1
04-ConfigureServices.ps1
05-CreateCluster.ps1
05a-ConfigureClusterNetworks.ps1  <- SKIP! (only needed for 2 NICs)
06-AddSharedDisks.ps1
07-InstallFCI.ps1
08-OpenFirewall.ps1
```

**Why skip the 05a script:**
- Designed for 2 NIC configuration (network role, metrics)
- With 1 NIC: Windows automatically configures correctly
- Cluster Network 1 = ClusterAndClient role (heartbeat + management)
- Network metrics: automatically optimal

**Diagnostic scripts with 1 NIC:**
- `DIAGNOSTIC-Network-Metrics.ps1` - Can be run (WARNING expected, normal)
- `FIX-Network-Metrics.ps1` - Not needed (nothing to fix with 1 NIC)

**Cluster validation expected output (1 NIC):**
```
[WARNING] Network - Validate Network Communication
  "The network should not have single points of failure.
   Consider using multiple network adapters or network adapter teaming."

Result: WARNING (not ERROR!)
Impact: Cluster will function normally.
Action: No action required in LAB environment.
```

---

## 6. TempDB Drive Not Visible / Temp Drive Issues

### Problem

**Symptom:**
- TempDB drive/path not visible in SQL Server Configuration Manager
- Cluster disk not visible from one or both nodes
- TempDB initialization error

**TODO:** Need to document the exact error and solution!

### Possible Causes

1. **Cluster disk not added to SQL Server dependencies**
2. **Disk offline on one node**
3. **NTFS permissions missing for SQL service account**
4. **Drive letter conflict**

### Diagnostics

```powershell
# 1. Cluster disk state:
Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Physical Disk'} | Format-Table Name, State, OwnerNode -AutoSize

# 2. SQL Server dependencies:
Get-ClusterResource | Where-Object {$_.Name -like '*SQL*'} | Get-ClusterResourceDependency

# 3. Disk visibility (local):
Get-Disk | Format-Table Number, FriendlyName, OperationalStatus, Size -AutoSize
Get-Volume | Format-Table DriveLetter, FileSystemLabel, Size, SizeRemaining -AutoSize
```

### Solution

**TODO:** Add detailed solution based on actual problem!

---

## Conclusions and Best Practices

### Firewall

1. **Minimal firewall rules:** Only SQL ports (1433, 1434), nothing more
2. **Domain profile ONLY:** Secure, not Any/Public
3. **Cluster rules are automatic:** Do NOT modify them!
4. **Do NOT delete existing rules:** Use skip-if-exists logic

### DAC (Dedicated Admin Connection)

1. **NOT localhost on FCI:** Use VNN Name/IP (`ADMIN:FCIDB02`)
2. **Remote admin connections:** Enable in production as well
3. **Firewall:** DAC port (1434 TCP) must be open
4. **Active node only:** DAC only works on the owner node!

### Performance Testing

1. **Test-NetConnection is irrelevant:** PowerShell/VMware overhead
2. **Actual SQL connection matters:** sqlcmd/ADO.NET connection
3. **Acceptable LAB value:** < 100 ms SQL connection (excellent!)
4. **First connection is slower:** Cold start (Kerberos, DNS cache)

### General

1. **Error log = gold:** SQL Server ERRORLOG always contains the answer
2. **Informational ≠ Error:** "No user action required" = can be ignored
3. **VNN mode on-premises:** Standard, correct configuration
4. **Simplicity:** Minimal configuration > complex automation
