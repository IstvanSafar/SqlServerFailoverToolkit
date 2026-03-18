## IMPORTANT: Network Interface Metrics Misconfiguration

### Problem: Cluster Communication Slow or Dropping

**Symptoms:**
- Communication between cluster nodes is occasionally slow or drops
- iSCSI connection occasionally drops or is slow
- Cluster failover is slow or fails
- Different network behavior between Node1 and Node2

### Root Cause

**Windows automatically configures network interface metrics**, but **if they differ between Node1 and Node2**, the cluster does NOT work correctly!

**Expected (SAME on both nodes):**
- **NIC1 (Management + iSCSI)**: Lower metric (e.g. 10) ← Has Gateway + DNS
- **NIC2 (Cluster Heartbeat)**: Higher metric (e.g. 20) ← NO Gateway, NO DNS

**Problem example:**
```
Node1:
  - NIC1 (192.168.48.11): Metric 10 (Gateway: YES)
  - NIC2 (10.0.0.11):     Metric 20 (Gateway: NO)

Node2:
  - NIC1 (192.168.48.12): Metric 20 (Gateway: YES) <- WRONG!
  - NIC2 (10.0.0.12):     Metric 10 (Gateway: NO)  <- WRONG!
```

**Consequences:**
- Cluster communication travels over the wrong network
- iSCSI traffic goes through the wrong interface
- Cluster heartbeat does not function correctly

### DIAGNOSTICS

#### 1. Check current metrics (on BOTH nodes!)

```powershell
# Run on Node1 AND Node2!
cd C:\SQLFCIToolkit\FCI-ConfigBased\install\diag
.\DIAGNOSTIC-Network-Metrics.ps1

# Example output:
# [STEP 2] Network Adapters (Physical Only)
# ============================================================
#
# InterfaceIndex Name       IPAddress       InterfaceMetric Gateway DNS
# -------------- ----       ---------       --------------- ------- ---
# 4              Ethernet   192.168.48.11   10              YES     YES
# 8              Ethernet 2 10.0.0.11       20              NO      NO
```

The script **automatically exports a TXT file**:
```
Network-Metrics-SQLNODE01-20251225-143022.txt
```

#### 2. Compare output from both nodes!

**Key checks:**
- **Same order?** (NIC1 = Management, NIC2 = Heartbeat)
- **Same metrics?** (10 vs 20)
- **Same gateway configuration?** (NIC1: YES, NIC2: NO)

**If there is a DIFFERENCE** → **FIX REQUIRED!**

### SOLUTION

#### Automatic fix (RECOMMENDED)

```powershell
# Run on BOTH nodes (Node1 AND Node2)!
cd C:\SQLFCIToolkit\FCI-ConfigBased\install\diag

# Preview (what it will do):
.\FIX-Network-Metrics.ps1 -WhatIf

# Apply the fix:
.\FIX-Network-Metrics.ps1
```

**What the script does:**
- Finds the network interfaces
- NIC with Gateway: Metric 10
- NIC without Gateway: Metric 20
- Automatically applies to both nodes

**Example output:**
```
[STEP 4] Applying Changes...

  Changing Ethernet 2 metric:
    From: 10
    To:   20
    [OK] Metric changed successfully!

[CRITICAL] You MUST run this script on the OTHER cluster node too!
```

#### Manual fix

To set values manually:

```powershell
# On Node1 AND Node2 with THE SAME values!

# NIC1 (Management + iSCSI, has Gateway):
netsh interface ipv4 set interface 4 metric=10

# NIC2 (Cluster Heartbeat, NO Gateway):
netsh interface ipv4 set interface 8 metric=20

# Verify:
Get-NetAdapter | Select InterfaceIndex, Name, InterfaceMetric | Format-Table
```

### VERIFICATION

#### 1. Verify same metrics on both nodes

```powershell
# On Node1:
Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.Virtual -eq $false } |
    Select InterfaceIndex, Name, InterfaceMetric | Format-Table

# Output (Node1):
# InterfaceIndex Name       InterfaceMetric
# -------------- ----       ---------------
# 4              Ethernet   10              <- Management + iSCSI
# 8              Ethernet 2 20              <- Cluster Heartbeat

# On Node2 (MUST BE THE SAME!):
Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.Virtual -eq $false } |
    Select InterfaceIndex, Name, InterfaceMetric | Format-Table

# Output (Node2):
# InterfaceIndex Name       InterfaceMetric
# -------------- ----       ---------------
# 4              Ethernet   10              <- SAME! ✅
# 8              Ethernet 2 20              <- SAME! ✅
```

#### 2. Check cluster network configuration

```powershell
# Cluster network metrics:
Get-ClusterNetwork | Select Name, Address, Role, Metric | Format-Table

# Output:
# Name            Address         Role              Metric
# ----            -------         ----              ------
# Cluster Network 1  192.168.48.0   ClusterAndClient  10    <- Lower
# Cluster Network 2  10.0.0.0       ClusterOnly       20    <- Higher
```

### COMMON ERRORS

#### Error 1: Fix script only run on Node1, not on Node2!

**Problem:** Inconsistent metric configuration remains between nodes.

**Solution:**
```powershell
# Run on BOTH nodes!
# Node1:
.\FIX-Network-Metrics.ps1

# Node2:
.\FIX-Network-Metrics.ps1
```

#### Error 2: NIC order differs between the two machines

**Problem:**
- Node1: NIC1 = Ethernet (Management), NIC2 = Ethernet 2 (Heartbeat)
- Node2: NIC1 = Ethernet 2 (Heartbeat), NIC2 = Ethernet (Management) <- WRONG!

**Solution:**
Unfortunately this is a hardware/BIOS order issue. **Best solution:**
1. When creating the VM, add NICs in the same order
2. Or: Rename adapters first, then run the fix script

**Ideal boot sequence (VMware):**
- 1. Boot VM with only 1 NIC (Management)
- 2. OS install, configuration
- 3. Shutdown
- 4. Add 2nd NIC (Heartbeat)
- 5. Boot, configure

#### Error 3: Windows automatically resets the metric

**Problem:** If switching from DHCP to Static IP, Windows recalculates the metric.

**Solution:**
```powershell
# Re-run fix script on both nodes:
.\FIX-Network-Metrics.ps1
```

### PREVENTION

**Best Practice:**
1. **When creating VMs:** Boot with only 1 NIC first, then add the 2nd NIC
2. **After installation:** Run the diagnostic script on both nodes
3. **Regular checks:** Verify metrics during monthly maintenance

---

## CRITICAL: Windows Firewall Issues

### Symptom 1: Cluster Node is "Down"

```powershell
Get-ClusterNode

Name       State
----       -----
SQLNODE01 Up
SQLNODE02 Down    # <- Node2 in "Down" state!
```

### Symptom 2: Cluster Network Interfaces "Unavailable"

```powershell
Get-ClusterNetworkInterface

Name                    State
----                    -----
SQLNODE01 - Ethernet   Up
SQLNODE02 - Ethernet   Unavailable  # <- Unavailable!
SQLNODE01 - Ethernet 2 Up
SQLNODE02 - Ethernet 2 Unavailable  # <- Unavailable!
```

### Symptom 3: Add-ClusterNode Stuck "Waiting for notification"

```
Add-ClusterNode -Name SQLNODE02 -NoStorage
Waiting for notification that node 'SQLNODE02.corp.local' has joined the cluster...
# <- Hangs, never completes!
```

### Symptom 4: SQL FCI AddNode Fails

```
Error: The cluster resource with type 'Network Name' and property 'Name' = 'SQLFCI01'
could not be found on the cluster.
```

---

## ROOT CAUSE: Windows Firewall Blocking Cluster Communication

**Windows Failover Cluster** requires these ports for inter-node communication:

| Port | Protocol | Purpose |
|------|----------|---------|
| **135** | TCP | RPC Endpoint Mapper |
| **445** | TCP | SMB (File Sharing) |
| **3343** | UDP | Cluster Network Communication |
| **5985** | TCP | WinRM (HTTP) |
| **5986** | TCP | WinRM (HTTPS) |
| **Dynamic RPC** | TCP | 49152-65535 (Windows Server 2012+) |

**If Windows Firewall is enabled but cluster rules are not configured**, nodes cannot communicate!

---

## SOLUTION 1: Disable Firewall (LAB ONLY!)

**WARNING:** Only use in LAB environments! NOT for production!

```powershell
# Run on BOTH nodes (SQLNODE01 and SQLNODE02):
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False

# Verify:
Get-NetFirewallProfile | Select Name, Enabled

# Expected output:
# Name    Enabled
# ----    -------
# Domain  False
# Public  False
# Private False
```

**After disabling firewall:**

```powershell
# Restart Cluster Service on BOTH nodes:
Restart-Service ClusSvc

# Wait 15 seconds:
Start-Sleep -Seconds 15

# Verify cluster nodes are "Up":
Get-ClusterNode

# Verify network interfaces are "Up":
Get-ClusterNetworkInterface
```

---

## SOLUTION 2: Configure Firewall Rules (PRODUCTION)

**For production environments, configure proper firewall rules instead of disabling!**

### Option A: Use Built-in Cluster Rules

```powershell
# Run on BOTH nodes:

# Enable Failover Clustering predefined rules:
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"

# Verify:
Get-NetFirewallRule -DisplayGroup "Failover Clusters" | Where-Object { $_.Enabled -eq $true }
```

### Option B: Use 08-OpenFirewall.ps1 Script

```powershell
# Run on BOTH nodes (after SQL FCI installation):
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\08-OpenFirewall.ps1
```

This script creates firewall rules for:
- SQL Server port (default 1433)
- SQL Browser (1434 UDP)
- Dedicated Administrative Connection (1434 TCP)
- Cluster communication ports (135, 445, 3343)
- RPC dynamic ports (49152-65535)

---

## SOLUTION 3: Check Firewall State Before Creating Cluster

**BEST PRACTICE:** Check firewall state BEFORE running 05-CreateCluster.ps1!

```powershell
# Run on BOTH nodes BEFORE CREATING CLUSTER:
Get-NetFirewallProfile | Select Name, Enabled

# If Enabled = True:
# Option 1: Disable firewall (LAB only)
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False

# Option 2: Enable cluster firewall rules (PRODUCTION)
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"
```

---

## VERIFICATION STEPS

### After Fixing Firewall Issues:

```powershell
# 1. Check cluster nodes (from any node):
Get-ClusterNode

# Expected output:
# Name       State
# ----       -----
# SQLNODE01 Up
# SQLNODE02 Up

# 2. Check cluster network interfaces:
Get-ClusterNetworkInterface

# Expected output (ALL interfaces "Up"):
# Name                    State
# ----                    -----
# SQLNODE01 - Ethernet   Up
# SQLNODE02 - Ethernet   Up
# SQLNODE01 - Ethernet 2 Up
# SQLNODE02 - Ethernet 2 Up

# 3. Check cluster networks:
Get-ClusterNetwork

# Expected output:
# Name              State Metric             Role
# ----              ----- ------             ----
# Cluster Network 1    Up  70240 ClusterAndClient
# Cluster Network 2    Up  30240          Cluster

# 4. Ping test between nodes:
Test-NetConnection -ComputerName SQLNODE01
Test-NetConnection -ComputerName SQLNODE02

# 5. WinRM test:
Test-WSMan -ComputerName SQLNODE01
Test-WSMan -ComputerName SQLNODE02
```

---

## DIAGNOSTIC COMMANDS

### Check Firewall State

```powershell
# Current firewall profile state:
Get-NetFirewallProfile | Select Name, Enabled

# Check if cluster rules exist:
Get-NetFirewallRule -DisplayGroup "Failover Clusters"

# Check specific ports:
Get-NetFirewallRule | Where-Object { $_.LocalPort -eq 3343 }
Get-NetFirewallRule | Where-Object { $_.LocalPort -eq 445 }
Get-NetFirewallRule | Where-Object { $_.LocalPort -eq 135 }
```

### Test Network Connectivity

```powershell
# Test cluster communication ports:
Test-NetConnection -ComputerName SQLNODE02 -Port 135   # RPC
Test-NetConnection -ComputerName SQLNODE02 -Port 445   # SMB
Test-NetConnection -ComputerName SQLNODE02 -Port 3343  # Cluster
Test-NetConnection -ComputerName SQLNODE02 -Port 5985  # WinRM

# All ports should show: TcpTestSucceeded = True
```

### Check Cluster Service

```powershell
# Cluster service state:
Get-Service ClusSvc

# Cluster event log (last 10 errors):
Get-WinEvent -LogName "Microsoft-Windows-FailoverClustering/Operational" -MaxEvents 10 | Where-Object { $_.LevelDisplayName -eq "Error" }
```

---

## WHEN TO DISABLE THE FIREWALL

### LAB Environment:
**Disable firewall** - faster, simpler, no security concerns

```powershell
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False
```

### PRODUCTION Environment:
**NEVER disable the firewall** - configure proper rules instead!

```powershell
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"
```

---

## COMMON ERRORS

### Error 1: Firewall Enabled on Domain Profile

**Problem:** Domain profile firewall is enabled but no cluster rules are configured.

**Fix:**
```powershell
# Check Domain profile:
Get-NetFirewallProfile -Name Domain

# If Enabled = True:
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"
```

### Error 2: Firewall Disabled on Node1, Enabled on Node2

**Problem:** Inconsistent firewall configuration between nodes.

**Fix:** Ensure BOTH nodes have the same firewall configuration!

```powershell
# Run on BOTH nodes:
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False
```

### Error 3: Cluster Created Before Firewall Was Configured

**Problem:** Cluster was created with firewall blocking communication.

**Fix:**
```powershell
# 1. Fix firewall (disable or configure rules)
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False

# 2. Restart Cluster Service on BOTH nodes:
Restart-Service ClusSvc

# 3. Bring nodes back online:
Start-ClusterNode -Name SQLNODE02
```

---

## INSTALLATION CHECKLIST - FIREWALL

**Before running 05-CreateCluster.ps1:**

```powershell
# [ ] Check firewall state on BOTH nodes:
Get-NetFirewallProfile | Select Name, Enabled

# [ ] If LAB: Disable firewall on BOTH nodes
Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False

# [ ] If PRODUCTION: Enable cluster rules on BOTH nodes
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"

# [ ] Verify WinRM connectivity:
Test-WSMan -ComputerName SQLNODE01
Test-WSMan -ComputerName SQLNODE02

# [ ] Verify ping connectivity:
Test-NetConnection -ComputerName SQLNODE01
Test-NetConnection -ComputerName SQLNODE02
```

---

## RELATED ISSUES

### Issue: "Cluster service is not running"

**Cause:** Firewall is blocking cluster communication, service cannot start properly.

**Fix:** Disable firewall or configure cluster rules, then restart service.

### Issue: "No more endpoints available from the endpoint mapper"

**Cause:** RPC port (135) is blocked by firewall.

**Fix:** Open port 135 or disable firewall.

### Issue: Add-ClusterNode waits indefinitely

**Cause:** Cluster communication ports (3343 UDP, 445 TCP) are blocked.

**Fix:** Disable firewall or open required ports.

---

## SUMMARY

**CRITICAL:** Windows Firewall MUST be configured BEFORE CREATING THE CLUSTER!

**LAB:** Disable firewall completely (simple, fast)
**PRODUCTION:** Enable cluster firewall rules (secure, correct)

**Always verify:**
1. Firewall configuration on BOTH nodes
2. Cluster nodes "Up" state after cluster creation
3. Network interfaces "Up" state (not "Unavailable")
4. WinRM and ping connectivity between nodes

---

## Issue: SQL Server FCI Slow Connection or Timeout (Node2 Only)

**Date:** 2025-12-23
**Environment:** LAB / Production
**Impact:** CRITICAL - SQL connections fail or time out when Node2 is active

### Symptoms

1. **SQL Server connection is FAST when Node1 owns the FCI** (cluster group on Node1)
   ```powershell
   # Client connects immediately
   sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"
   # Response time: < 1 second
   ```

2. **SQL Server connection is SLOW or TIMES OUT when Node2 owns the FCI** (cluster group on Node2)
   ```powershell
   # Client connection hangs or times out
   sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME"
   # Response time: 30-60 seconds OR connection timeout
   ```

3. **Connection works IMMEDIATELY when Domain firewall profile is DISABLED on Node2**
   ```powershell
   # Node2:
   Set-NetFirewallProfile -Profile Domain -Enabled False

   # After disabling firewall:
   # → Connection IMMEDIATE (< 1 second)
   ```

4. **Connection works when ALL firewall profiles are DISABLED on Node2**
   ```powershell
   # Node2:
   Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled False

   # After disabling all firewalls:
   # → Connection IMMEDIATE (< 1 second)
   ```

---

### Root Cause

**SQL Server FCI firewall rules are MISSING on Node2!**

The `08-OpenFirewall.ps1` script was **NOT run on Node2**, resulting in:

**MISSING firewall rules on Node2:**
- SQL Server FCI - Engine Port 1433 (TCP-In)
- SQL Server FCI - Browser Service (UDP-In)
- SQL Server FCI - DAC (TCP-In)
- SQL Server FCI - RPC Endpoint Mapper (TCP-In)
- Failover Clusters predefined rules
- File and Printer Sharing predefined rules

**Firewall rules EXIST on Node1** (script was run correctly)

**Why this causes slow connections:**
1. Windows Firewall **blocks** incoming connections on port 1433 (SQL Server)
2. Client connection attempt **times out** (30-60 seconds)
3. Eventually, Windows Firewall **allows** the connection (fallback behavior)
4. Result: **SLOW connection** (appears to work but is very slow)

**Why disabling the firewall fixes it:**
- No firewall → No blocking → **IMMEDIATE connection**

---

### Diagnostic Steps

**Run on BOTH Node1 and Node2:**

```powershell
# ============================================================================
# Check SQL Server FCI Firewall Rules
# ============================================================================
Get-NetFirewallRule -DisplayName "SQL Server FCI*" |
    Format-Table DisplayName, Enabled, Profile, Direction

# Expected output (if rules exist):
# DisplayName                                    Enabled Profile Direction
# -----------                                    ------- ------- ---------
# SQL Server FCI - Engine Port 1433 (TCP-In)    True    Any     Inbound
# SQL Server FCI - Browser Service (UDP-In)     True    Any     Inbound
# SQL Server FCI - DAC (TCP-In)                 True    Any     Inbound
# SQL Server FCI - RPC Endpoint Mapper (TCP-In) True    Any     Inbound

# If output is EMPTY → MISSING RULES! (Node2 problem confirmed)
```

**Check predefined rule groups:**

```powershell
# ============================================================================
# Check Failover Clusters Rules
# ============================================================================
$fcRules = Get-NetFirewallRule -DisplayGroup "Failover Clusters" -Enabled True -ErrorAction SilentlyContinue
Write-Host "Failover Clusters rules enabled: $($fcRules.Count)" -ForegroundColor Cyan

# Expected: > 0 rules enabled
# If 0 → Failover Clusters rules NOT enabled!

# ============================================================================
# Check File and Printer Sharing Rules
# ============================================================================
$fpsRules = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Enabled True -ErrorAction SilentlyContinue
Write-Host "File and Printer Sharing rules enabled: $($fpsRules.Count)" -ForegroundColor Cyan

# Expected: > 0 rules enabled
# If 0 → File sharing rules NOT enabled!
```

**Run diagnostic script:**

```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\DIAGNOSTIC-Compare-Firewall-Rules.ps1

# This script shows:
# - Which rules exist
# - Which rules are missing
# - Expected rules vs. current rules
```

---

### SOLUTION: Run 08-OpenFirewall.ps1 on Node2

**Run on Node2 (SQLNODE02):**

```powershell
# Navigate to installation directory
cd C:\SQLFCIToolkit\FCI-ConfigBased\install

# Run firewall configuration script
.\08-OpenFirewall.ps1
```

**The script creates:**

**SQL Server FCI - Engine Port 1433 (TCP-In)** - Profile: Any
**SQL Server FCI - Browser Service (UDP-In)** - Profile: Any
**SQL Server FCI - DAC (TCP-In)** - Profile: Any
**SQL Server FCI - RPC Endpoint Mapper (TCP-In)** - Profile: Any
**Failover Clusters** predefined rules - Profile: Any
**File and Printer Sharing** predefined rules - Profile: Any
**Remote Shutdown** predefined rules - Profile: Any

**Expected output:**

```
[STEP 1] Firewall State and Network Profile Check
============================================================

[INFO] Firewall profiles:
Name    Enabled
----    -------
Domain  True
Public  True
Private True

[INFO] Network Interface Categories:
InterfaceAlias NetworkCategory IPv4Connectivity
-------------- --------------- ----------------
Ethernet0      DomainAuthenticated Internet
Ethernet1      Public          NoTraffic

[WARNING] Public network interfaces detected:
  - Ethernet1: Public

[INFO] Firewall rules will be created for Domain/Private profiles only
[INFO] Public interfaces do NOT affect SQL Server FCI connectivity

[STEP 2] SQL Server Engine Port (1433)
============================================================
[INFO] Creating firewall rule: SQL Server FCI - Engine Port 1433 (TCP-In)
[OK] SQL Server port 1433 opened

... (continues for each rule)

============================================================
  Firewall Configuration Complete!
============================================================

[OPENED PORTS]:
  1433 (TCP)    - SQL Server Engine
  1434 (UDP)    - SQL Browser Service
  1434 (TCP)    - Dedicated Admin Connection (DAC)
  135 (TCP)     - RPC Endpoint Mapper
  445 (TCP)     - SMB (File Sharing)
  3343 (UDP)    - Cluster Network
```

---

### Post-Fix Verification

**1. Verify firewall rules exist on Node2:**

```powershell
# Node2:
Get-NetFirewallRule -DisplayName "SQL Server FCI*" |
    Format-Table DisplayName, Enabled, Profile

# Expected output:
# DisplayName                                    Enabled Profile
# -----------                                    ------- -------
# SQL Server FCI - Engine Port 1433 (TCP-In)    True    Any
# SQL Server FCI - Browser Service (UDP-In)     True    Any
# SQL Server FCI - DAC (TCP-In)                 True    Any
# SQL Server FCI - RPC Endpoint Mapper (TCP-In) True    Any
```

**2. Test SQL connection to Node2 (with firewall ENABLED):**

```powershell
# From client or Node1:
# First make sure SQL FCI is running on Node2
Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node SQLNODE02

# Wait 10 seconds for failover to complete
Start-Sleep -Seconds 10

# Test connection
Test-NetConnection -ComputerName SQLNODE02 -Port 1433

# Expected:
# TcpTestSucceeded : True

# Test SQL Server
sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME, @@VERSION"

# Expected:
# Connection time: < 1 second (FAST!)
# Returns server name and version
```

**3. Verify firewall is still enabled:**

```powershell
# Node2:
Get-NetFirewallProfile | Select-Object Name, Enabled

# Expected:
# Name    Enabled
# ----    -------
# Domain  True    <- Firewall is ENABLED
# Public  True
# Private True

# Connection should still be FAST (because rules are now in place!)
```

---

### Why `-Profile Any` Is Required

**Question:** Why do the firewall rules use `-Profile Any` (Domain + Private + Public)?

**Answer:** Because **Ethernet1 (NIC2) has a "Public" network category**!

```powershell
# Check network profiles:
Get-NetConnectionProfile | Format-Table InterfaceAlias, NetworkCategory

# Output:
# InterfaceAlias NetworkCategory
# -------------- ---------------
# Ethernet0      DomainAuthenticated  <- Domain network (OK)
# Ethernet1      Public               <- Public! (APIPA link-local address)
```

**Windows Firewall behavior:**

| Scenario | Rule Profile | Ethernet1 = Public | Result |
|----------|--------------|--------------------|--------|
| **Rules with `-Profile Domain,Private`** | Domain + Private only | Ethernet1 = Public | **Rules BYPASSED** (Public interface blocks) |
| **Rules with `-Profile Any`** | Domain + Private + Public | Ethernet1 = Public | **Rules WORK** (Public included) |

**Why Ethernet1 is "Public":**
- Ethernet1 uses APIPA link-local address (169.254.x.x)
- No gateway, no DNS, no domain server
- Windows cannot identify the network
- Defaults to **"Public"** category (security measure)

**Conclusion:**
- `-Profile Any` is the **CORRECT** and **REQUIRED** setting
- Changing to `-Profile Domain,Private` **WOULD BREAK** connectivity

---

### Prevention: Post-Installation Checklist

**After SQL FCI installation ALWAYS verify firewall rules on EVERY node:**

```powershell
# ============================================================================
# Run this checklist on BOTH Node1 AND Node2:
# ============================================================================

# [ ] Do firewall rules exist?
Get-NetFirewallRule -DisplayName "SQL Server FCI*" | Measure-Object
# Expected: Count = 4 (minimum)

# [ ] Are predefined rule groups enabled?
(Get-NetFirewallRule -DisplayGroup "Failover Clusters" -Enabled True -ErrorAction SilentlyContinue).Count -gt 0
# Expected: True

# [ ] Is SQL Server port accessible?
Test-NetConnection -ComputerName localhost -Port 1433
# Expected: TcpTestSucceeded = True

# [ ] Is firewall enabled?
Get-NetFirewallProfile -Name Domain | Select-Object Enabled
# Expected: Enabled = True (for production)

# IF ANY CHECK FAILS → Run 08-OpenFirewall.ps1!
```

---

### Common Errors

**Error 1: 08-OpenFirewall.ps1 only run on Node1**

**Problem:** Firewall rules only exist on Node1, not on Node2.

**Fix:** **ALWAYS run 08-OpenFirewall.ps1 on BOTH nodes!**

```powershell
# Node1:
.\08-OpenFirewall.ps1

# Node2:
.\08-OpenFirewall.ps1
```

**Error 2: Assuming firewall rules are cluster-wide**

**Problem:** Firewall rules are **per-node**, NOT cluster-wide.

**Reality:** Each node has its own firewall configuration!

**Fix:** Configure firewall on **EVERY cluster node** separately.

---

### Related Issues

- **"CRITICAL: Windows Firewall Issues"** (earlier in this document) - Covers cluster communication ports (135, 445, 3343)
- **"Network / Firewall - Second NIC + IPv6"** - General network configuration

**Key Difference:**
- **Cluster communication firewall issue** → Cluster nodes cannot communicate (cluster DOWN)
- **SQL Server firewall issue** → SQL connections slow/timeout (cluster RUNNING, but SQL connection broken)

---

### Summary

**Problem:** No SQL Server FCI firewall rules on Node2 (08-OpenFirewall.ps1 was not run)

**Symptom:**
- SQL connection FAST when Node1 owns the FCI
- SQL connection SLOW/TIMEOUT when Node2 owns the FCI
- Connection FAST when firewall is DISABLED on Node2

**Solution:** Run `08-OpenFirewall.ps1` on Node2

**Result:** SQL connection FAST on both nodes (firewall ENABLED)

**CRITICAL:** `08-OpenFirewall.ps1` MUST be run on EVERY cluster node (Node1 AND Node2)!

**Profile:** `-Profile Any` (Domain + Private + Public) is **REQUIRED** (Ethernet1 = Public category)

---
