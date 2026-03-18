# Dual NIC Cluster Setup - Step by Step

## Purpose

Add a dedicated network adapter for Windows Failover Cluster heartbeat traffic to:
- Filter by fixed IPv4 addresses (e.g. for Trend Micro rules)
- Separate cluster traffic from client traffic
- Avoid relying on IPv6 link-local addresses

## Architecture

```mermaid
graph TB
    subgraph N1 ["SQLNODE01"]
        N1C["NIC1 — Ethernet0\nClient Network\n&lt;Node1IP&gt;"]
        N1H["NIC2 — Ethernet1\nCluster-Heartbeat\n10.10.10.1"]
    end

    subgraph N2 ["SQLNODE02"]
        N2C["NIC1 — Ethernet0\nClient Network\n&lt;Node2IP&gt;"]
        N2H["NIC2 — Ethernet1\nCluster-Heartbeat\n10.10.10.2"]
    end

    ClientNet["Client Network\n&lt;Node1/2 subnet&gt;\nRole: ClusterAndClient"]
    HeartNet["Heartbeat Network\n10.10.10.0/24\nRole: Cluster only (private)"]

    N1C <--> ClientNet
    N2C <--> ClientNet
    N1H <--> HeartNet
    N2H <--> HeartNet
```

## IP Address Plan

| Role | Node1 | Node2 | Subnet |
|------|-------|-------|--------|
| Client (Ethernet0) | `<Node1IP>` from config.ini | `<Node2IP>` from config.ini | `<Node subnet>` |
| Cluster Heartbeat (Ethernet1) | 10.10.10.1 | 10.10.10.2 | 10.10.10.0/24 |

## Prerequisites

- VMware Workstation Pro (lab) or physical second NIC (production)
- Windows Server 2019/2022 VMs / nodes
- Working Windows Failover Cluster
- Administrator rights

---

# Phase 1: VMware Configuration

## 1.1 Create New Virtual Network

1. VMware Workstation → **Edit** → **Virtual Network Editor**
2. **Add Network** → select: **VMnet2** (or any free slot)
3. Settings:
   - Type: **Host-only**
   - Subnet IP: `10.10.10.0`
   - Subnet mask: `255.255.255.0`
   - **Disable DHCP** (Use local DHCP service: UNCHECKED)
4. **Apply** → **OK**

## 1.2 Add NIC to VMs

### Node1 (SQLNODE01):
1. VM Settings → **Add** → **Network Adapter**
2. Network connection: **Custom: VMnet2**
3. **OK**

### Node2 (SQLNODE02):
1. Same as Node1
2. VM Settings → Add → Network Adapter → VMnet2

## 1.3 Restart VMs

Restart both VMs so the new NIC is detected by Windows.

---

# Phase 2: Windows Configuration

## 2.1 Script: Adapter Check

Run on **both nodes**:

```powershell
# Check-NewAdapter.ps1
Write-Host "=== NETWORK ADAPTERS ===" -ForegroundColor Cyan
Get-NetAdapter | Format-Table Name, Status, MacAddress, InterfaceDescription

Write-Host "`n=== IP ADDRESSES ===" -ForegroundColor Cyan
Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -notlike "127.*" } |
    Format-Table InterfaceAlias, IPAddress, PrefixLength
```

Expected result: a new adapter (e.g. "Ethernet1") with "Disconnected" or "Up" status.

## 2.2 Script: Adapter Rename and IP Configuration

### On Node1:

```powershell
# Configure-ClusterNIC-Node1.ps1

$ClusterAdapterName = "Cluster-Heartbeat"
$ClusterIP = "10.10.10.1"
$ClusterPrefix = 24

# Find new adapter (not yet configured)
$NewAdapter = Get-NetAdapter | Where-Object {
    $_.Status -eq "Up" -and
    $_.Name -ne "Ethernet0" -and
    (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254.*" }).Count -eq 0
}

if (-not $NewAdapter) {
    # If none is "Up", try any other adapter
    $NewAdapter = Get-NetAdapter | Where-Object { $_.Name -ne "Ethernet0" } | Select-Object -First 1
}

if ($NewAdapter) {
    Write-Host "Found adapter: $($NewAdapter.Name)" -ForegroundColor Green

    # Rename
    Rename-NetAdapter -Name $NewAdapter.Name -NewName $ClusterAdapterName -ErrorAction SilentlyContinue

    # Set IP
    New-NetIPAddress -InterfaceAlias $ClusterAdapterName -IPAddress $ClusterIP -PrefixLength $ClusterPrefix -ErrorAction SilentlyContinue

    # Verify
    Get-NetIPAddress -InterfaceAlias $ClusterAdapterName -AddressFamily IPv4
} else {
    Write-Host "ERROR: New adapter not found!" -ForegroundColor Red
    Get-NetAdapter | Format-Table Name, Status
}
```

### On Node2:

```powershell
# Configure-ClusterNIC-Node2.ps1

$ClusterAdapterName = "Cluster-Heartbeat"
$ClusterIP = "10.10.10.2"
$ClusterPrefix = 24

# Find new adapter (not yet configured)
$NewAdapter = Get-NetAdapter | Where-Object {
    $_.Status -eq "Up" -and
    $_.Name -ne "Ethernet0" -and
    (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254.*" }).Count -eq 0
}

if (-not $NewAdapter) {
    $NewAdapter = Get-NetAdapter | Where-Object { $_.Name -ne "Ethernet0" } | Select-Object -First 1
}

if ($NewAdapter) {
    Write-Host "Found adapter: $($NewAdapter.Name)" -ForegroundColor Green

    Rename-NetAdapter -Name $NewAdapter.Name -NewName $ClusterAdapterName -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceAlias $ClusterAdapterName -IPAddress $ClusterIP -PrefixLength $ClusterPrefix -ErrorAction SilentlyContinue

    Get-NetIPAddress -InterfaceAlias $ClusterAdapterName -AddressFamily IPv4
} else {
    Write-Host "ERROR: New adapter not found!" -ForegroundColor Red
    Get-NetAdapter | Format-Table Name, Status
}
```

## 2.3 Connectivity Test

From Node1:
```powershell
ping 10.10.10.2
Test-NetConnection -ComputerName 10.10.10.2 -Port 3343
```

From Node2:
```powershell
ping 10.10.10.1
Test-NetConnection -ComputerName 10.10.10.1 -Port 3343
```

---

# Phase 3: Cluster Configuration

## 3.1 Verify Cluster Networks

```powershell
# The cluster automatically detects the new network
Get-ClusterNetwork | Format-Table Name, Role, Address, AddressMask
```

Expected output — two networks:
- Cluster Network 1: `<Node subnet>` (ClusterAndClient)
- Cluster Network 2: `10.10.10.0` (Cluster only) — **this is the new one**

## 3.2 Set Network Roles

```powershell
# Configure-ClusterNetworks.ps1

Write-Host "=== CLUSTER NETWORKS BEFORE ===" -ForegroundColor Cyan
Get-ClusterNetwork | Format-Table Name, Role, Address

# Find networks by address
$ClientNetwork    = Get-ClusterNetwork | Where-Object { $_.Address -notlike "10.10.10.*" }
$HeartbeatNetwork = Get-ClusterNetwork | Where-Object { $_.Address -like "10.10.10.*" }

if ($ClientNetwork -and $HeartbeatNetwork) {
    # Client network: ClusterAndClient (0 = None, 1 = Cluster, 3 = ClusterAndClient)
    $ClientNetwork.Role = 3
    Write-Host "Set $($ClientNetwork.Name) to ClusterAndClient" -ForegroundColor Green

    # Heartbeat network: Cluster only
    $HeartbeatNetwork.Role = 1
    Write-Host "Set $($HeartbeatNetwork.Name) to Cluster only" -ForegroundColor Green

    # Rename (optional)
    $ClientNetwork.Name    = "Client-Network"
    $HeartbeatNetwork.Name = "Heartbeat-Network"
} else {
    Write-Host "ERROR: Could not find networks!" -ForegroundColor Red
}

Write-Host "`n=== CLUSTER NETWORKS AFTER ===" -ForegroundColor Cyan
Get-ClusterNetwork | Format-Table Name, Role, Address
```

## 3.3 Verification

```powershell
# Verify-ClusterNetworks.ps1

Write-Host "=== CLUSTER NETWORKS ===" -ForegroundColor Cyan
Get-ClusterNetwork | Format-List Name, Role, Address, AddressMask

Write-Host "`n=== CLUSTER NETWORK INTERFACES ===" -ForegroundColor Cyan
Get-ClusterNetworkInterface | Format-Table Node, Network, Adapter, Address

Write-Host "`n=== ACTIVE CONNECTIONS (port 3343) ===" -ForegroundColor Cyan
netstat -an | findstr "3343"
```

---

# Phase 4: Firewall Configuration

## 4.1 Windows Firewall Rules for Heartbeat Network

```powershell
# Configure-HeartbeatFirewall.ps1

$HeartbeatSubnet = "10.10.10.0/24"
$ClusterPorts = @(3343, 445, 135, 5985)

# Inbound rules
New-NetFirewallRule -DisplayName "Cluster-Heartbeat-IN-TCP" `
    -Direction Inbound `
    -Protocol TCP `
    -LocalPort $ClusterPorts `
    -RemoteAddress $HeartbeatSubnet `
    -Action Allow `
    -Profile Any

New-NetFirewallRule -DisplayName "Cluster-Heartbeat-IN-UDP" `
    -Direction Inbound `
    -Protocol UDP `
    -LocalPort $ClusterPorts `
    -RemoteAddress $HeartbeatSubnet `
    -Action Allow `
    -Profile Any

# Outbound rules
New-NetFirewallRule -DisplayName "Cluster-Heartbeat-OUT-TCP" `
    -Direction Outbound `
    -Protocol TCP `
    -RemotePort $ClusterPorts `
    -RemoteAddress $HeartbeatSubnet `
    -Action Allow `
    -Profile Any

New-NetFirewallRule -DisplayName "Cluster-Heartbeat-OUT-UDP" `
    -Direction Outbound `
    -Protocol UDP `
    -RemotePort $ClusterPorts `
    -RemoteAddress $HeartbeatSubnet `
    -Action Allow `
    -Profile Any

Write-Host "Firewall rules created!" -ForegroundColor Green
Get-NetFirewallRule -DisplayName "Cluster-Heartbeat*" | Format-Table DisplayName, Direction, Action
```

---

# Phase 5: Test and Validation

## 5.1 Validation Script

```powershell
# Test-DualNIC-Setup.ps1

Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  DUAL NIC CLUSTER VALIDATION" -ForegroundColor Cyan
Write-Host "  Host: $(hostname)" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan

# 1. Adapter check
Write-Host "`n[1. ADAPTERS]" -ForegroundColor Yellow
Get-NetAdapter | Format-Table Name, Status, MacAddress

# 2. IP addresses
Write-Host "[2. IP ADDRESSES]" -ForegroundColor Yellow
Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } |
    Format-Table InterfaceAlias, IPAddress

# 3. Cluster networks
Write-Host "[3. CLUSTER NETWORKS]" -ForegroundColor Yellow
Get-ClusterNetwork | Format-Table Name, Role, Address

# 4. Ping tests
Write-Host "[4. PING TESTS]" -ForegroundColor Yellow
$targets = @("10.10.10.1", "10.10.10.2")
foreach ($target in $targets) {
    $result = Test-Connection $target -Count 1 -Quiet -ErrorAction SilentlyContinue
    $status = if ($result) { "OK" } else { "FAIL" }
    $color  = if ($result) { "Green" } else { "Red" }
    Write-Host "  $target : $status" -ForegroundColor $color
}

# 5. Port 3343 tests
Write-Host "`n[5. PORT 3343 TESTS]" -ForegroundColor Yellow
$portTargets = @("10.10.10.1", "10.10.10.2")
foreach ($target in $portTargets) {
    $result = Test-NetConnection -ComputerName $target -Port 3343 -WarningAction SilentlyContinue
    $status = if ($result.TcpTestSucceeded) { "OK" } else { "FAIL" }
    $color  = if ($result.TcpTestSucceeded) { "Green" } else { "Red" }
    Write-Host "  ${target}:3343 : $status" -ForegroundColor $color
}

# 6. Active cluster connections
Write-Host "`n[6. ACTIVE CLUSTER CONNECTIONS]" -ForegroundColor Yellow
netstat -an | findstr "3343" | findstr "ESTABLISHED"

# 7. Cluster node status
Write-Host "`n[7. CLUSTER NODE STATUS]" -ForegroundColor Yellow
Get-ClusterNode | Format-Table Name, State
```

---

# Phase 6: Rollback

## 6.1 Full Rollback

```powershell
# Rollback-DualNIC.ps1

Write-Host "=== DUAL NIC ROLLBACK ===" -ForegroundColor Yellow

# 1. Remove firewall rules
Write-Host "`n[1. Removing firewall rules]" -ForegroundColor Yellow
Get-NetFirewallRule -DisplayName "Cluster-Heartbeat*" | Remove-NetFirewallRule -ErrorAction SilentlyContinue
Write-Host "Firewall rules removed" -ForegroundColor Green

# 2. Reset cluster network role
Write-Host "`n[2. Resetting cluster network role]" -ForegroundColor Yellow
$HeartbeatNetwork = Get-ClusterNetwork | Where-Object { $_.Address -like "10.10.10.*" }
if ($HeartbeatNetwork) {
    $HeartbeatNetwork.Role = 0  # None
    Write-Host "Heartbeat network set to None" -ForegroundColor Green
}

# 3. Remove IP address
Write-Host "`n[3. Removing IP address]" -ForegroundColor Yellow
$ClusterAdapter = Get-NetAdapter -Name "Cluster-Heartbeat" -ErrorAction SilentlyContinue
if ($ClusterAdapter) {
    Remove-NetIPAddress -InterfaceAlias "Cluster-Heartbeat" -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "IP address removed" -ForegroundColor Green
}

# 4. Disable adapter
Write-Host "`n[4. Disabling adapter]" -ForegroundColor Yellow
Disable-NetAdapter -Name "Cluster-Heartbeat" -Confirm:$false -ErrorAction SilentlyContinue
Write-Host "Adapter disabled" -ForegroundColor Green

Write-Host "`n=== ROLLBACK COMPLETE ===" -ForegroundColor Green
Write-Host "NOTE: The NIC itself must be removed in VMware VM Settings." -ForegroundColor Yellow
```

---

# 7. Trend Micro Configuration

After dual NIC setup, use these firewall rules:

## Heartbeat Network (internal cluster traffic)

| Source | Destination | Port | Protocol | Action |
|--------|-------------|------|----------|--------|
| 10.10.10.1 | 10.10.10.2 | 3343 | TCP/UDP | ALLOW |
| 10.10.10.2 | 10.10.10.1 | 3343 | TCP/UDP | ALLOW |
| 10.10.10.0/24 | 10.10.10.0/24 | 445, 135 | TCP | ALLOW |

## Client Network (external SQL traffic)

| Source | Destination | Port | Protocol | Action |
|--------|-------------|------|----------|--------|
| ANY | `<Node1IP>` | 1433 | TCP | ALLOW (SQL) |
| ANY | `<Node2IP>` | 1433 | TCP | ALLOW (SQL) |

---

# Summary

## Benefits

- Fixed IPv4 addresses on the heartbeat network
- Simple Trend Micro filtering: `10.10.10.0/24`
- Cluster traffic isolated from client traffic
- No IPv6 link-local addresses needed

## Network Matrix

| Network | Purpose | IP Range | Cluster Role |
|---------|---------|----------|--------------|
| Client | SQL, RDP, client traffic | `<Node subnet>` from config.ini | ClusterAndClient |
| Heartbeat | Internal cluster only | 10.10.10.0/24 | Cluster |
