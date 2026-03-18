# NETWORK CONFIGURATION - Manual Fix (Existing Node1/Node2)

**Date:** 2025-12-21
**Environment:** LAB (SQLNODE01, SQLNODE02)

---

## PROBLEM

In the current LAB environment:
- **2 NICs** are on both nodes (good!)
- **BOTH NICs ARE ON THE SAME LAB-NETWORK** (works by chance)
- **2nd NIC is not correctly configured** (no IP, or wrong settings)

**Cluster validation report:** Likely a **WARNING** because no 2nd network is detected.

---

## DECISION - Microsoft Best Practice 2025

### NO need for a dedicated heartbeat VLAN!

**Source:** [No such thing as a Heartbeat Network (Microsoft)](https://techcommunity.microsoft.com/blog/failoverclustering/no-such-thing-as-a-heartbeat-network/388121)

**Key message:**
- Windows 2008+ sends heartbeats on **all available networks** (automatic!)
- **NO need** for a dedicated heartbeat VLAN (obsolete Windows 2003 architecture!)
- **BUT REQUIRED**: **Minimum 2 NICs** (redundancy, fault tolerance)
- **1 NIC = cluster validation warning** (single point of failure!)

---

## SOLUTION - LAB Environment

### OPTION 1: Same subnet, different IPs (SIMPLER) ← **RECOMMENDED FOR LAB**

**Node1 (SQLNODE01):**
```
NIC1 (Primary):
  IP: 192.168.1.11/20
  Subnet: 255.255.240.0
  Gateway: 192.168.1.1 
  DNS: 192.168.1.10 

NIC2 (Redundant):
  IP: 192.168.1.101/20
  Subnet: 255.255.240.0
  Gateway: NONE (IMPORTANT!)
  DNS: NONE (IMPORTANT!)
```

**Node2 (SQLNODE02):**
```
NIC1 (Primary):
  IP: 192.168.1.12/20
  Subnet: 255.255.240.0
  Gateway: 192.168.1.1 
  DNS: 192.168.1.10 

NIC2 (Redundant):
  IP: 192.168.1.102/20
  Subnet: 255.255.240.0
  Gateway: NONE (IMPORTANT!)
  DNS: NONE (IMPORTANT!)
```

**Cluster detection:**
- Cluster sees: 2 NICs, same subnet
- Cluster Network: "Cluster Network 1" (Role: ClusterAndClient)
- **Validation: Clean, no warnings** 

---

### OPTION 2: Different subnets (if isolation is truly needed) ← **ADVANCED**

**Node1 (SQLNODE01):**
```
NIC1 (Public/Client Network):
  IP: 192.168.1.11/20
  Gateway: 192.168.1.1 
  DNS: 192.168.1.10 

NIC2 (Cluster Network):
  IP: 10.10.10.1/24
  Gateway: NONE ❌
  DNS: NONE ❌
```

**Node2 (SQLNODE02):**
```
NIC1 (Public/Client Network):
  IP: 192.168.1.12/20
  Gateway: 192.168.1.1 
  DNS: 192.168.1.10 

NIC2 (Cluster Network):
  IP: 10.10.10.2/24
  Gateway: NONE ❌
  DNS: NONE ❌
```

**Cluster detection:**
- Cluster sees: 2 different networks
- Cluster Network 1: 192.168.1.0/24 (Role: ClusterAndClient)
- Cluster Network 2: 10.10.10.0/24 (Role: ClusterOnly or ClusterAndClient)
- **Validation: Clean, no warnings** 

---

## MANUAL CONFIGURATION - STEPS (Windows GUI)

### 1. **Node1 (SQLNODE01)** - NIC2 configuration

**PowerShell (Admin):**
```powershell
# Verification: which NIC is which?
Get-NetAdapter | Select-Object Name, InterfaceDescription, Status

# Example output:
# Name         InterfaceDescription                    Status
# Ethernet     Intel(R) 82574L Gigabit Network ...     Up      ← NIC1
# Ethernet 2   Intel(R) 82574L Gigabit Network ...     Up      ← NIC2
```

**GUI Setup (on NIC2):**

1. Control Panel → Network and Sharing Center → Change adapter settings
2. Right-click on **Ethernet 2** (or the second NIC) → Properties
3. Internet Protocol Version 4 (TCP/IPv4) → Properties
4. Configuration:
   - **OPTION 1 (recommended for LAB):**
     - IP address: `192.168.1.101`
     - Subnet mask: `255.255.240.0`
     - Default gateway: **LEAVE BLANK!** ← IMPORTANT!
     - DNS server: **LEAVE BLANK!** ← IMPORTANT!
   - **OPTION 2 (advanced):**
     - IP address: `10.10.10.1`
     - Subnet mask: `255.255.255.0`
     - Default gateway: **LEAVE BLANK!**
     - DNS server: **LEAVE BLANK!**
5. OK → Close

**PowerShell Setup (Alternative):**
```powershell
# OPTION 1 (same subnet):
$nic2 = Get-NetAdapter | Where-Object Name -eq "Ethernet 2"
$nic2 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
$nic2 | New-NetIPAddress -IPAddress 192.168.1.101 -PrefixLength 20
$nic2 | Set-DnsClientServerAddress -ServerAddresses @()  # Empty DNS!

# OPTION 2 (different subnet):
$nic2 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
$nic2 | New-NetIPAddress -IPAddress 10.10.10.1 -PrefixLength 24
$nic2 | Set-DnsClientServerAddress -ServerAddresses @()  # Empty DNS!
```

---

### 2. **Node2 (SQLNODE02)** - SAME as Node1, but:

**OPTION 1:**
- NIC2 IP: `192.168.1.102` (different IP!)

**OPTION 2:**
- NIC2 IP: `10.10.10.2` (different IP!)

**PowerShell (Node2):**
```powershell
# OPTION 1:
$nic2 = Get-NetAdapter | Where-Object Name -eq "Ethernet 2"
$nic2 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
$nic2 | New-NetIPAddress -IPAddress 192.168.1.102 -PrefixLength 20
$nic2 | Set-DnsClientServerAddress -ServerAddresses @()

# OPTION 2:
$nic2 | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
$nic2 | New-NetIPAddress -IPAddress 10.10.10.2 -PrefixLength 24
$nic2 | Set-DnsClientServerAddress -ServerAddresses @()
```

---

## VERIFICATION (on both nodes)

```powershell
# 1. List of NICs
Get-NetAdapter | Select-Object Name, Status, LinkSpeed

# 2. IP Configuration
Get-NetIPAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, IPAddress, PrefixLength

# Expected output (OPTION 1):
# InterfaceAlias  IPAddress         PrefixLength
# Ethernet        192.168.1.11     20
# Ethernet 2      192.168.1.101    20

# 3. Default Gateway (should only be on NIC1!)
Get-NetRoute -DestinationPrefix "0.0.0.0/0" | Select-Object InterfaceAlias, NextHop

# Expected: Only "Ethernet" (NIC1) appears, "Ethernet 2" DOES NOT!

# 4. DNS Configuration (should only be on NIC1!)
Get-DnsClientServerAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, ServerAddresses

# Expected:
# InterfaceAlias  ServerAddresses
# Ethernet        {192.168.1.10}    ← NIC1 OK
# Ethernet 2      {}                 ← NIC2 empty (OK!)
```

---

## CLUSTER VERIFICATION (after installation)

```powershell
# List of cluster networks
Get-ClusterNetwork | Format-Table Name, Role, State

# Expected output (OPTION 1 - same subnet):
# Name                Role            State
# Cluster Network 1   ClusterAndClient   Up

# Expected output (OPTION 2 - different subnet):
# Name                Role            State
# Cluster Network 1   ClusterAndClient   Up
# Cluster Network 2   ClusterAndClient   Up

# Cluster validation
Test-Cluster -Node SQLNODE01,SQLNODE02 -Include "Network"

# Expected: NO WARNINGS (if 2 NICs are configured!)
```

---

## WHY NO Gateway and DNS on the 2nd NIC?

### 1. **Default Gateway Conflict**
If there is a **default gateway on both NICs**, Windows **cannot decide** which gateway to use:
- Routing table confusion
- Response packets exit through the wrong NIC
- Network connectivity issues

### 2. **DNS Conflict**
If there is a **DNS on both NICs**, Windows **randomly chooses** which NIC to send DNS queries on:
- Slower name resolution (timeouts)
- Unnecessary load on the 2nd NIC

### 3. **Metric Value**
- NIC1: Lower metric (e.g., 10) → **primary**
- NIC2: Higher metric (e.g., 20) → **secondary** (only if NIC1 fails)

Windows automatically selects the NIC with the lowest metric value.

---

## HYPER-V / VMWARE CONFIGURATION

### Hyper-V (if running on LAB-DC):
```powershell
# Add 2nd NIC to Node1:
Add-VMNetworkAdapter -VMName "SQLNODE01" -SwitchName "LAB-Network"

# Add 2nd NIC to Node2:
Add-VMNetworkAdapter -VMName "SQLNODE02" -SwitchName "LAB-Network"

# Verification:
Get-VMNetworkAdapter -VMName "SQLNODE01" | Select-Object VMName, Name, SwitchName
```

### VMware vSphere:
1. Edit Settings → Add → Network Adapter
2. Network: **LAB-Network** (same Port Group!)
3. Adapter Type: VMXNET3 (recommended)
4. OK

---

## NEXT STEPS

**IN CASE OF REINSTALLATION:**
1. `config.ini` updated (Node1NIC2IP, Node2NIC2IP)
2. `00-FirstBoot.ps1` updated (DUAL NIC support)
3. Run again: `.\install\00-FirstBoot.ps1` (automatically configures both NICs!)

**IN CASE OF EXISTING CLUSTER:**
1. Manually configure NIC2 (following the steps above)
2. Verify: `Get-ClusterNetwork`
3. Cluster validation: `Test-Cluster -Include Network`

---

**Prepared by:** István Sáfár
**Approval:** Based on Microsoft best practice (2025)
