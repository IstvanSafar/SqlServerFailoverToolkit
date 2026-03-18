# VNet IP Change - Complete Guide

**When needed:** When cluster nodes and VIPs are moved to a new VNet / subnet
**Downtime:** ~15-30 minutes (brief SQL FCI outage during VIP switch)
**Affected:** Both nodes (SQLNODE01, SQLNODE02), Cluster VIP, SQL FCI VIP
**Version:** 1.1 | 2026-02-17

---

## References

| Document | Link |
|-----------|------|
| Microsoft: Change IP of FCI (GUI) | https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/windows/change-the-ip-address-of-a-failover-cluster-instance?view=sql-server-ver17 |
| Microsoft: Before installing FCI | https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/install/before-installing-failover-clustering |
| Microsoft: Failover Cluster Manager | https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-cluster-mgmt-using-failover-cluster-manager |

**Summary of Microsoft Official Procedure (FCI VIP Change):**
> 1. Failover Cluster Manager → Roles → FCI
> 2. SQL Server Instance → Properties → General tab → Modify IP address
> 3. Right-click `SQL IP Address1` → **Take Offline**
> 4. Right-click `SQL Server` → **Bring Online**

Full, detailed instructions can be found below (Method A and B).

---

## Current (Production) IP Configuration - Production config

Current IP source: `config-vmware-Production.ini`

| Element | Current IP | Location of change |
|------|-------------|-------------------|
| Node1 – SQLNODE01 | `10.0.1.11` | Windows network settings |
| Node2 – SQLNODE02 | `10.0.1.12` | Windows network settings |
| Cluster VIP – SQLFCI01 (CNO) | `10.0.1.13` | Failover Cluster Manager |
| SQL FCI VIP – SQLCLUSTER01 (VCO) | `10.0.1.14` | Failover Cluster Manager |
| Gateway | `10.0.1.254` | Windows network settings |
| Subnet | `255.255.255.0` (/24) | Windows network settings |
| Primary DNS | `10.0.1.10` | Windows network settings |
| Secondary DNS | `10.0.2.10` | Windows network settings |

> **Note:** Single NIC configuration (no dedicated heartbeat adapter).
> All traffic (management, cluster, client) goes over the same network.

**DNS Records (on DC: FCIDC01):**

| DNS Name | Current IP |
|---------|-------------|
| `SQLFCI01.corp.local` | `10.0.1.13` |
| `SQLCLUSTER01.corp.local` | `10.0.1.14` |
| `SQLNODE01.corp.local` | `10.0.1.11` |
| `SQLNODE02.corp.local` | `10.0.1.12` |

---

## Prerequisites

- [ ] Maintenance window coordinated (brief SQL outage!)
- [ ] Both nodes available and Cluster Online
- [ ] New VNet VLAN configured, gateway and DNS accessible from the new segment
- [ ] RDP access to new IPs prepared (VPN or jump host in the new VLAN)
- [ ] Backup of `config-vmware-Production.ini`

---

## Recommended Execution Order

```
1. Node1 (SQLNODE01) NIC IP change  → SQLNODE01 loses old IP!
2. Node2 (SQLNODE02) NIC IP change  → SQLNODE02 loses old IP!
3. Cluster VIP (SQLFCI01) change    → brief cluster offline
4. SQL FCI VIP (SQLCLUSTER01) change → brief SQL Server outage!
5. Update DNS records (on DC)
6. Update config.ini
7. Validation
```

> **Why this order?**
> Cluster and FCI VIPs can only come online on the new segment if the node
> NICs are already on the new segment. The cluster binds the VIP resource to the local NIC's subnet;
> in case of a subnet mismatch, the IP resource remains offline.

---

---

# Method A – Script

**Script:** `install/diag/FIX-Change-VNet-IPs.ps1`

> Enter the new VNet IPs in the `<NEW_...>` placeholders.
> If the new IP range is not yet known, Method B (GUI) is safer first.

## Step 1 – Status Check

```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\install\diag
.\FIX-Change-VNet-IPs.ps1 -Mode Status
```

Displays current IPs, Cluster VIP, FCI VIP, and config.ini values.

---

## Step 2 – Node1 IP Change (RDP to SQLNODE01, run LOCALLY!)

```powershell
.\FIX-Change-VNet-IPs.ps1 -Mode ChangeThisNodeIP `
    -NewNodeIP       "<NEW_NODE1_IP>"   `
    -NewGateway      "<NEW_GATEWAY>"    `
    -NewPrefixLength  24               `
    -NewDNS          "<NEW_DNS1>,<NEW_DNS2>"
```

> **Caution:** The RDP session will disconnect! Reconnect to the `<NEW_NODE1_IP>`.

Dry-run (preview without changes):
```powershell
.\FIX-Change-VNet-IPs.ps1 -Mode ChangeThisNodeIP `
    -NewNodeIP "<NEW_NODE1_IP>" -NewGateway "<NEW_GATEWAY>" -NewPrefixLength 24 -NewDNS "<NEW_DNS>" `
    -WhatIf
```

---

## Step 3 – Node2 IP Change (RDP to SQLNODE02, run LOCALLY!)

```powershell
.\FIX-Change-VNet-IPs.ps1 -Mode ChangeThisNodeIP `
    -NewNodeIP       "<NEW_NODE2_IP>"   `
    -NewGateway      "<NEW_GATEWAY>"    `
    -NewPrefixLength  24               `
    -NewDNS          "<NEW_DNS1>,<NEW_DNS2>"
```

---

## Step 4 – Cluster VIP + FCI VIP Change (from any node)

```powershell
.\FIX-Change-VNet-IPs.ps1 -Mode ChangeClusterResources `
    -NewClusterIP    "<NEW_CLUSTER_IP>"  `
    -NewFCIIP        "<NEW_FCI_IP>"      `
    -NewPrefixLength  24
```

The script automatically takes cluster groups offline/online (brief SQL outage ~1-2 minutes).

---

## Step 5 – DNS Update

```powershell
.\FIX-Change-VNet-IPs.ps1 -Mode UpdateDNS `
    -NewClusterIP "<NEW_CLUSTER_IP>" `
    -NewFCIIP     "<NEW_FCI_IP>"     `
    -DCName       "FCIDC01"        `
    -DNSZone      "corp.local"
```

If the DnsServer module is not available, the script will output manual commands.

---

## Step 6 – Update config.ini

```powershell
# Run on Node1 (automatically updates Node1IP)
.\FIX-Change-VNet-IPs.ps1 -Mode UpdateConfigFile `
    -NewNodeIP       "<NEW_NODE1_IP>"  `
    -NewGateway      "<NEW_GATEWAY>"   `
    -NewDNS          "<NEW_DNS1>"      `
    -NewClusterIP    "<NEW_CLUSTER_IP>" `
    -NewFCIIP        "<NEW_FCI_IP>"
```

Run for Node2IP on Node2 (`-NewNodeIP "<NEW_NODE2_IP>"`), or edit manually.

---

---

# Method B – GUI (Interface)

> Use if you cannot run the script or prefer working with the GUI.
> **Microsoft reference:** [Change IP Address of a Failover Cluster Instance](https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/windows/change-the-ip-address-of-a-failover-cluster-instance?view=sql-server-ver17)

---

## B1 – Node NIC IP Change (on each node separately, locally)

**Where:** On each node logged in via RDP, locally
**Permission:** Local Administrator

### Steps

1. Open: `ncpa.cpl` (network adapters)
   *or*: Control Panel → Network and Sharing Center → Change adapter settings

2. Identify the **management adapter** (the one with the gateway – usually a single NIC, Ethernet0)

3. Right-click → **Properties**

4. Select: **Internet Protocol Version 4 (TCP/IPv4)** → **Properties**

5. Modify the values:

   **Node1 (SQLNODE01):**

   | Field | Current Value | New Value |
   |------|----------------|----------|
   | IP address | `10.0.1.11` | `10.0.2.11` |
   | Subnet mask | `255.255.255.0` | `255.255.255.0` |
   | Default gateway | `10.0.1.254` | `10.0.2.1254` |
   | Primary DNS | `10.0.1.10` | `10.0.1.10` |
   | Secondary DNS | `10.0.2.10` | `10.0.2.10` |

   **Node2 (SQLNODE02):**

   | Field | Current Value | New Value |
   |------|----------------|----------|
   | IP address | `10.0.1.12` |  `10.0.2.12` |
   | Subnet mask | `255.255.255.0` | `255.255.255.0` |
   | Default gateway | `10.0.1.254` | `10.0.2.1254` |
   | Primary DNS | `10.0.1.10` | `10.0.1.10` |
   | Secondary DNS | `10.0.2.10` | `10.0.2.10` |

6. Click **OK** → **OK**

> **Caution:** The RDP session will disconnect! Reconnect to the NEW IP.

### Verification

```cmd
ipconfig /all
ping <NEW_GATEWAY>
ping <NEW_DNS1>
```

---

## B2 – Cluster VIP Change (Failover Cluster Manager)

**Where:** From any node (after both nodes are on new IPs)
**What:** Modify the IP of the Windows Cluster Name Object (SQLFCI01)

### Steps

1. Open: **Failover Cluster Manager** (`cluadmin.msc`)

2. Left panel: connect to the **SQLFCI01** cluster (it may connect automatically)

3. Left panel: **SQLFCI01** → **Roles** → look for **Core Cluster Resources**
   (or left panel: **SQLFCI01** → bottom left: **Cluster Core Resources**)

4. Right panel: look for an **IP Address** type resource
   (named e.g., *"Cluster IP Address"* or *"IP address: 10.0.1.13"*)

5. If the Cluster Group is Online: right-click the Cluster Group → **Take Offline**
   *(~5-10 second outage)*

6. Right-click the **IP Address** resource → **Properties**

7. **Parameters** tab:
   - **IP Address:** `10.0.2.13`
   - **Subnet mask:** `255.255.255.0`
   - **Network:** select the cluster network corresponding to the new subnet

8. Click **OK**

9. Right-click the Cluster Group → **Bring Online**

10. Verification: Cluster Group status should be **Online**

```powershell
# Quick verification from PowerShell
Get-ClusterGroup | Where Name -eq "Cluster Group" | Format-Table Name, State, OwnerNode
```

---

## B3 – SQL FCI VIP Change (Failover Cluster Manager)

**What:** Modify the IP of the SQL FCI Virtual Computer Object (SQLCLUSTER01)
**Microsoft description:** [Change IP Address of FCI](https://learn.microsoft.com/en-us/sql/sql-server/failover-clusters/windows/change-the-ip-address-of-a-failover-cluster-instance?view=sql-server-ver17)

**Downtime:** SQL Server outage ~1-3 minutes

### Steps based on Microsoft documentation

1. **Failover Cluster Manager** → **Roles**

2. In the left panel, click on the **SQL Server (MSSQLSERVER)** role
   *(this is the SQLCLUSTER01 FCI)*

3. In the right panel, under the **Server Name** category:
   right-click the **SQL Server Instance** item → **Properties**

4. **General** tab: modify the IP address resource → `10.0.2.14`

5. Click **OK**

6. Right-click: `SQL IP Address1 (SQLCLUSTER01)` → **Take Offline**
   *(SQL IP Address + SQL Network Name + SQL Server will all go Offline)*

7. Right-click: **SQL Server (MSSQLSERVER)** → **Bring Online**
   *(all resources will come back Online in reverse order)*

8. Wait until all resources are in **Online** status (~30-60 seconds)

> If the IP cannot be updated directly in Properties, alternative way:
> - Right-click the `SQL IP Address1` resource → **Properties** → **Parameters** tab
> - **IP Address:** `10.0.2.14`, **Subnet mask:** `255.255.255.0`
> - Take Offline / Bring Online (as above)

### Verification

```powershell
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode
Get-ClusterResource | Where OwnerGroup -like "*SQL*" | Format-Table Name, State, ResourceType
```

---

## B4 – Update DNS Records

**Where:** On DC (FCIDC01), DNS Manager (`dnsmgmt.msc`)
**Permission:** DNS Admin or Domain Admin

### Steps

1. Open: **DNS Manager** → Forward Lookup Zones → **corp.local**

2. **SQLFCI01** (Cluster VIP):
   - Find the `SQLFCI01` A record
   - Right-click → **Properties** → **IP address:** `10.0.2.13` → OK

3. **SQLCLUSTER01** (FCI VIP):
   - Find the `SQLCLUSTER01` A record
   - Right-click → **Properties** → **IP address:** `10.0.2.14` → OK

4. **Node Records** (if they are in the zone):
   - `SQLNODE01` → `10.0.2.11`
   - `SQLNODE02` → `10.0.2.12`

5. **PTR Records** (Reverse Lookup Zones – if configured):
   - Delete old `10.0.1.13` and `10.0.1.14` PTR entries
   - Add PTRs pointing to the new IPs

### PowerShell Alternative (on DC or with RSAT)

```powershell
# Run on FCIDC01
$zone = "corp.local"
$dc   = "FCIDC01"

# Cluster VIP
Remove-DnsServerResourceRecord -ZoneName $zone -Name "SQLFCI01" -RRType A -ComputerName $dc -Force
Add-DnsServerResourceRecordA   -ZoneName $zone -Name "SQLFCI01" -IPv4Address "<NEW_CLUSTER_IP>" -ComputerName $dc

# FCI VIP
Remove-DnsServerResourceRecord -ZoneName $zone -Name "SQLCLUSTER01" -RRType A -ComputerName $dc -Force
Add-DnsServerResourceRecordA   -ZoneName $zone -Name "SQLCLUSTER01" -IPv4Address "<NEW_FCI_IP>" -ComputerName $dc

# Node1
Remove-DnsServerResourceRecord -ZoneName $zone -Name "SQLNODE01" -RRType A -ComputerName $dc -Force
Add-DnsServerResourceRecordA   -ZoneName $zone -Name "SQLNODE01" -IPv4Address "<NEW_NODE1_IP>" -ComputerName $dc

# Node2
Remove-DnsServerResourceRecord -ZoneName $zone -Name "SQLNODE02" -RRType A -ComputerName $dc -Force
Add-DnsServerResourceRecordA   -ZoneName $zone -Name "SQLNODE02" -IPv4Address "<NEW_NODE2_IP>" -ComputerName $dc
```

### Verification

```powershell
ipconfig /flushdns
nslookup SQLFCI01.corp.local      # -> <NEW_CLUSTER_IP>
nslookup SQLCLUSTER01.corp.local   # -> <NEW_FCI_IP>
```

---

## B5 – Update config.ini (Manually)

Open: `FCI-ConfigBased/config.ini` with a text editor

```ini
[Network]
Gateway=<NEW_GATEWAY>        ; was: 10.0.1.254
SubnetMask=<NEW_MASK>        ; was: 255.255.255.0
DNS=<NEW_DNS1>               ; was: 10.0.1.10
# Secondary DNS: <NEW_DNS2>  ; was: 10.0.2.10

[Nodes]
Node1IP=<NEW_NODE1_IP>       ; was: 10.0.1.11
Node2IP=<NEW_NODE2_IP>       ; was: 10.0.1.12

[Cluster]
ClusterIP=<NEW_CLUSTER_IP>   ; was: 10.0.1.13

[FCI]
FCIIP=<NEW_FCI_IP>           ; was: 10.0.1.14
```

---

## Validation (after both script and GUI)

```powershell
# 1. DNS flush + name resolution
ipconfig /flushdns
nslookup SQLFCI01.corp.local       # -> <NEW_CLUSTER_IP>
nslookup SQLCLUSTER01.corp.local    # -> <NEW_FCI_IP>

# 2. SQL connection test
sqlcmd -S SQLCLUSTER01 -E -Q "SELECT @@SERVERNAME, CONNECTIONPROPERTY('local_net_address')"
# Expected: SQLCLUSTER01 | <NEW_FCI_IP>

# 3. Cluster status
Get-ClusterGroup | Format-Table Name, State, OwnerNode -AutoSize
# All groups: Online

# 4. Cluster network
Get-ClusterNetwork | Format-Table Name, Address, Role, State -AutoSize

# 5. SPN Verification
setspn -X
# Expected: "found 0 group of duplicate SPNs"

setspn -L vinco\svc_sql
# Should include: MSSQLSvc/SQLCLUSTER01.corp.local:1433

# 6. Windows Auth test
sqlcmd -S SQLCLUSTER01 -E -Q "SELECT auth_scheme FROM sys.dm_exec_connections WHERE session_id = @@SPID"
# Expected: KERBEROS or NTLM
```

---

## Rollback

### Restore Node IP (GUI)

Same as B1, writing back original values:
- Node1: `10.0.1.11`, GW: `10.0.1.254`, DNS: `10.0.1.10` / `10.0.2.10`
- Node2: `10.0.1.12`, GW: `10.0.1.254`, DNS: `10.0.1.10` / `10.0.2.10`

### Restore Cluster + FCI VIP (PowerShell)

```powershell
Import-Module FailoverClusters

# Restore Cluster VIP
$r = Get-ClusterResource | Where-Object { $_.ResourceType -eq "IP Address" -and $_.OwnerGroup -eq "Cluster Group" }
Stop-ClusterGroup "Cluster Group"
Set-ClusterParameter -InputObject $r -Name Address    -Value "10.0.1.13"
Set-ClusterParameter -InputObject $r -Name SubnetMask -Value "255.255.255.0"
Start-ClusterGroup "Cluster Group"

# Restore FCI VIP
$r = Get-ClusterResource | Where-Object { $_.ResourceType -eq "IP Address" -and $_.OwnerGroup -like "*SQL*" }
Stop-ClusterGroup "SQL Server (MSSQLSERVER)"
Set-ClusterParameter -InputObject $r -Name Address    -Value "10.0.1.14"
Set-ClusterParameter -InputObject $r -Name SubnetMask -Value "255.255.255.0"
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
```

---

## Common Errors

| Error | Cause | Solution |
|------|----|----------|
| FCI VIP does not come Online | Node NIC is not yet on the new subnet | Perform node IP changes first |
| DNS does not resolve new IP | Old cache | `ipconfig /flushdns` + `klist purge` |
| `Failed to generate SSPI context` | SPN conflict | `setspn -X` + delete old SPN |
| Cluster Group does not go Online | Network routing issue | Ping new gateway from both nodes |
| RDP disconnects after node IP change | Normal and expected | Reconnect to the NEW IP |
| "IP resource cannot come online" | Subnet mismatch | Node NIC subnet and IP resource subnet do not match |

---

## Related Scripts and Documents

| File | Purpose |
|------|-----------|
| `install/diag/FIX-Change-VNet-IPs.ps1` | Automated VNet IP change (this guide) |
| `install/05a-ConfigureClusterNetworks.ps1` | Set cluster network roles after VNet change |
| `optional/Fix-SPNForDNSCutover.ps1` | SPN management |
| `optional/Quick-SPN-Check.ps1` | Quick SPN check |
| `docs/DNS-Cutover-Lessons-Learned.md` | DNS cutover lessons learned (SPN, cert, cache) |

---

**Prepared by:** István Sáfár
**Version:** 1.1 | 2026-02-17
**Changes v1.1:** Correct production IPs (based on config-vmware-Production.ini), Microsoft reference added, VIP names fixed (SQLFCI01=CNO, SQLCLUSTER01=VCO)
