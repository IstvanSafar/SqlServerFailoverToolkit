# Cluster Validation Warning: "Public" Network Profile on Ethernet 2

**Date:** 2025-12-21
**Environment:** LAB environment

### Problem

Cluster validation report WARNING message:

```
The Windows Firewall on node SQLNODE01.corp.local is not properly configured
for failover clustering. In particular, the 'Public' firewall profile is enabled
on adapter 'SQLNODE01.corp.local - Ethernet 2'. The 'Failover Clusters' rule
group is not enabled in firewall profile 'Public'. This may prevent some network
communication between cluster nodes.
```

### Root Cause

**Why does the warning appear only on Ethernet 2?**

1. **Ethernet (NIC1)** - Domain network:
   - Domain-joined network (AD DS server reachable)
   - Windows automatically assigns **"DomainAuthenticated"** category
   - Cluster firewall rules automatically enabled
   - **NO warning**

2. **Ethernet 2 (NIC2)** - Link-local APIPA address (169.254.x.x):
   - No gateway, no DNS, no domain server
   - Windows **cannot identify** the network
   - Defaults to **"Public"** or **"Unidentified"** category (for security)
   - "Failover Clusters" rule group **not** enabled on Public profile
   - **WARNING** (preventive alert)

**Important:** If the **firewall is disabled**, this warning is **NOT critical** (informational only).

### Check Network Profile

```powershell
# Check which network is in which category
Get-NetConnectionProfile | Select-Object Name, InterfaceAlias, NetworkCategory

# Expected output:
# Name                InterfaceAlias  NetworkCategory
# ----                --------------  ---------------
# Network             Ethernet        DomainAuthenticated  <- Domain network (OK)
# Unidentified network Ethernet 2     Public               <- Public! (WARNING)
```

### SOLUTION 1: Firewall Disabled (LAB) - NO ACTION NEEDED

**IF the firewall IS disabled:**

```powershell
# Check:
Get-NetFirewallProfile | Select-Object Name, Enabled

# If all "Enabled: False":
# Name    Enabled
# ----    -------
# Domain  False
# Public  False
# Private False
```

**NO ACTION REQUIRED!** The warning is **irrelevant** (preventive only).

### SOLUTION 2: Set Network Category to Private (Clean Validation)

**IF you want a clean validation report** (optional, not required in LAB):

```powershell
# Run on BOTH nodes:
$nic2 = Get-NetAdapter | Where-Object Name -eq "Ethernet 2"

# Check if there is a network profile (APIPA addresses may not have one!)
$profile = Get-NetConnectionProfile -InterfaceAlias $nic2.Name -ErrorAction SilentlyContinue

if ($profile) {
    # Switch to Private
    Set-NetConnectionProfile -InterfaceAlias $nic2.Name -NetworkCategory Private
    Write-Host "[OK] Network category changed to Private" -ForegroundColor Green
} else {
    Write-Host "[INFO] No network profile (normal for link-local addresses)" -ForegroundColor Yellow
}

# Verify:
Get-NetConnectionProfile | Where-Object {$_.InterfaceAlias -eq "Ethernet 2"} |
    Select-Object Name, InterfaceAlias, NetworkCategory
```

### SOLUTION 3: Firewall Enabled (PRODUCTION) - Enable Cluster Rules

**IF the firewall IS enabled** (production environment):

```powershell
# Run on BOTH nodes:

# 1. Enable Failover Cluster firewall rules (all profiles)
Enable-NetFirewallRule -DisplayGroup "Failover Clusters"

# 2. Set Ethernet 2 to Private network
$nic2 = Get-NetAdapter | Where-Object Name -eq "Ethernet 2"
Set-NetConnectionProfile -InterfaceAlias $nic2.Name -NetworkCategory Private -ErrorAction SilentlyContinue

# 3. Verify cluster rules
Get-NetFirewallRule -DisplayGroup "Failover Clusters" |
    Select-Object Name, Enabled, Direction, Profile |
    Format-Table -AutoSize
```

### Verification

```powershell
# Re-run cluster validation (network only)
Test-Cluster -Node SQLNODE01,SQLNODE02 -Include "Network"

# Expected: NO WARNING for Ethernet 2 network profile
```

### When to Fix This Warning

| Environment | Firewall | Action |
|-------------|----------|--------|
| **LAB** | OFF | **NONE** - warning is irrelevant |
| **LAB** | ON | Optional - for clean validation report |
| **PRODUCTION** | ON | **REQUIRED** - enable cluster rules |
| **PRODUCTION** | OFF | **NOT ALLOWED** - firewall is required in production! |

### Related Documentation

- `docs/NETWORK-CONFIG-MANUAL-FIX.md` - NIC2 manual configuration guide
- `docs/Dual-NIC-Cluster-Setup.md` - Dual NIC configuration best practices

---
