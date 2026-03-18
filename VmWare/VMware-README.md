# SQL FCI Lab Setup - VMware Workstation Edition

## Overview

This is a VMware Workstation port of the Hyper-V SQL FCI lab environment. Use this setup to test SQL Server Failover Cluster Instance (FCI) deployments on VMware Workstation instead of Hyper-V.

**Original Hyper-V Setup**: `Nat.ps1` + `LabSetup.ps1`
**VMware Workstation Setup**: `VMware-NetworkSetup.ps1` + `VMware-LabSetup.ps1`

---

## Quick Start

### Prerequisites

1. **VMware Workstation Pro** (version 15+)
   - Download: https://www.vmware.com/products/workstation-pro.html
   - Free for personal use (30-day trial, then purchase required)

2. **Windows Server 2022 Base Image** (converted to VMDK)
   - See: [VMware-ImageConversion-Guide.md](VMware-ImageConversion-Guide.md)

3. **System Requirements**
   - RAM: 40GB+ (8GB DC + 16GB x2 SQL nodes)
   - Disk: 200GB+ free space
   - CPU: 12+ cores (4 cores x3 VMs)

### Step-by-Step Setup

#### Step 1: Convert Base Image (ONE-TIME ONLY)

Convert your Hyper-V VHDX to VMware VMDK format:

```powershell
# Read the conversion guide first
Get-Content .\VMware-ImageConversion-Guide.md

# Recommended: Use StarWind V2V Converter (GUI)
# Alternative: Use qemu-img (command line)
```

**Expected Output**:
```
D:\VM\Server2022Base\Server2022Base.vmdk  (created)
```

---

#### Step 2: Network Setup

```powershell
# Run as Administrator
.\VMware-NetworkSetup.ps1
```

This script will:
- Verify VMnet8 (built-in NAT network)
- Explain production-like network architecture
- Provide IP address plan

**No manual configuration needed!**
- VMnet8 is created by default during VMware installation
- Provides NAT (internet access) for VMs
- Both NICs will use VMnet8 (production-like converged network)

**Based on**: `FCI-ConfigBased\docs\NETWORK-DESIGN-DECISION.md`
- Production (VMware vSphere): 2 NICs on single VLAN, NO guest NIC Teaming
- LAB (VMware Workstation): 2 NICs on single VMnet (VMnet8), NO teaming
- **SAME config!** Redundancy at hypervisor level (vSwitch), not guest OS

---

#### Step 3: Create VMs

```powershell
# Edit paths in script first (lines 11-12)
notepad .\VMware-LabSetup.ps1

# Then run as Administrator
.\VMware-LabSetup.ps1
```

This script will:
- Create 3 VMs: LAB-DC, SQLNODE1, SQLNODE2
- Generate VMX configuration files
- Create linked clones from base VMDK
- Add TempDB disks to SQL nodes
- Configure 2 NICs for SQL nodes (cluster redundancy)

**Output**:
```
D:\VMware-Lab\LAB-DC\LAB-DC.vmx
D:\VMware-Lab\SQLNODE1\SQLNODE1.vmx
D:\VMware-Lab\SQLNODE2\SQLNODE2.vmx
```

---

#### Step 4: Start VMs and Configure Network

1. **Open VMs in VMware Workstation**
   - File > Open
   - Select each .vmx file

2. **Start VMs** (LAB-DC first, then SQL nodes)

3. **Configure Network Manually** (in each VM)

   **LAB-DC (Domain Controller)**:
   ```powershell
   # NIC1 only
   New-NetIPAddress -InterfaceAlias "Ethernet0" `
       -IPAddress "192.168.136.10" `
       -PrefixLength 24 `
       -DefaultGateway "192.168.136.2"

   Set-DnsClientServerAddress -InterfaceAlias "Ethernet0" `
       -ServerAddresses "8.8.8.8"
   ```

   **SQLNODE1 (FCI Node 1)**:
   ```powershell
   # NIC1 (Primary - with GW and DNS)
   New-NetIPAddress -InterfaceAlias "Ethernet0" `
       -IPAddress "192.168.136.11" `
       -PrefixLength 24 `
       -DefaultGateway "192.168.136.2"
   Set-DnsClientServerAddress -InterfaceAlias "Ethernet0" `
       -ServerAddresses "192.168.136.10"  # LAB-DC IP after AD setup

   # NIC2 (Redundant - NO GW, NO DNS)
   New-NetIPAddress -InterfaceAlias "Ethernet1" `
       -IPAddress "192.168.136.21" `
       -PrefixLength 24
   # NO DefaultGateway, NO DNS!
   ```

   **SQLNODE2 (FCI Node 2)**: Same as SQLNODE1, but use .12 and .22

   **NOTE**: Adjust subnet (192.168.136) to match your VMnet8 subnet!
   Check: VMware > Edit > Virtual Network Editor > VMnet8

4. **Join SQL Nodes to Domain** (after DC setup)

5. **Configure Shared Storage** (iSCSI or shared VMDK)

---

## Lab Architecture

### VM Configuration

| VM Name   | RAM   | CPU | NICs | Disks                    | Purpose              |
|-----------|-------|-----|------|--------------------------|----------------------|
| LAB-DC    | 8GB   | 4   | 1    | OS only                  | Domain Controller    |
| SQLNODE1  | 16GB  | 4   | 2    | OS + TempDB (50GB)       | SQL FCI Node 1       |
| SQLNODE2  | 16GB  | 4   | 2    | OS + TempDB (50GB)       | SQL FCI Node 2       |

### Network Design (Production-like)

**Based on**: `FCI-ConfigBased\docs\NETWORK-DESIGN-DECISION.md`

- **VMnet8 (NAT Network)**: Default VMware NAT (e.g., 192.168.136.0/24)
  - NAT mode (internet access)
  - Static IPs for VMs

- **IP Addressing**: 192.168.x.0/24 (adjust 'x' to your VMnet8 subnet)
  - LAB-DC NIC1: .10
  - SQLNODE1 NIC1: .11 (primary, +GW +DNS)
  - SQLNODE1 NIC2: .21 (redundant, NO GW, NO DNS)
  - SQLNODE2 NIC1: .12 (primary, +GW +DNS)
  - SQLNODE2 NIC2: .22 (redundant, NO GW, NO DNS)
  - Gateway: .2 (VMnet8 NAT gateway)
  - DNS: .10 (LAB-DC) or 8.8.8.8 (temporary)

- **SQL Nodes**: 2 NICs each on SAME VMnet (converged network)
  - NIC1: Primary (client connections + cluster heartbeat)
  - NIC2: Redundant (cluster heartbeat + failover)
  - **NO guest NIC Teaming** (VMware best practice - same as production!)
  - Cluster Network Role: ClusterAndClient (3)

---

## Differences from Hyper-V Version

| Feature                  | Hyper-V                     | VMware Workstation            |
|--------------------------|-----------------------------|-------------------------------|
| **Network Setup**        | PowerShell (automated)      | VMnet8 (built-in NAT)         |
| **VM Creation**          | PowerShell cmdlets          | VMX file generation           |
| **Disk Format**          | VHDX (differencing disks)   | VMDK (linked clones)          |
| **Base Image**           | Native VHDX                 | Requires VHDX → VMDK conversion|
| **VM Management**        | Hyper-V Manager / cmdlets   | VMware Workstation GUI        |
| **Network Config**       | NetNat, vSwitch             | VMnet8 (no manual config)     |
| **Internet Access**      | NAT via NetNat              | NAT via VMnet8                |
| **Network Architecture** | LAB-Network (single vSwitch)| VMnet8 (single NAT network)   |

---

## Troubleshooting

### Network Issues

**Problem**: VMs cannot reach each other
**Solution**:
1. Verify VMnet2 is configured in Virtual Network Editor
2. Check all VMs are connected to VMnet2
3. Verify IP addresses are in same subnet
4. Disable Windows Firewall temporarily for testing

### Disk Issues

**Problem**: Linked clone creation fails
**Solution**:
1. Verify vmware-vdiskmanager.exe exists:
   ```powershell
   Test-Path "C:\Program Files (x86)\VMware\VMware Workstation\vmware-vdiskmanager.exe"
   ```
2. If missing, use full disk copy instead (edit script)

### VM Boot Issues

**Problem**: VM won't boot after creation
**Solution**:
1. Check firmware: UEFI, Secure Boot OFF
2. Verify disk controller: SCSI 0:0 with LSI SAS
3. Check boot order in VM settings

---

## File Reference

| File                               | Purpose                                    |
|------------------------------------|--------------------------------------------|
| `Nat.ps1`                          | Hyper-V NAT setup (original)               |
| `LabSetup.ps1`                     | Hyper-V VM creation (original)             |
| `VMware-NetworkSetup.ps1`          | VMware network guidance                    |
| `VMware-LabSetup.ps1`              | VMware VM creation                         |
| `VMware-ImageConversion-Guide.md`  | VHDX → VMDK conversion instructions        |
| `VMware-README.md`                 | This file                                  |

---

## Next Steps After Lab Setup

1. **Configure Domain Controller (LAB-DC)**
   - Install AD DS
   - Create domain (e.g., `lab.local`)
   - Add SQL service account

2. **Join SQL Nodes to Domain**

3. **Configure Shared Storage**
   - Option A: iSCSI target (software-based)
   - Option B: Shared VMDK files (VMware-specific)

4. **Install Windows Failover Clustering**
   ```powershell
   Install-WindowsFeature -Name Failover-Clustering -IncludeManagementTools
   ```

5. **Follow Main FCI Deployment Scripts**
   - Use scripts in `FCI-ConfigBased/install/` directory
   - Adjust config.ini for VMware environment

---

## Comparison: When to Use Hyper-V vs VMware Workstation

### Use Hyper-V When:
- You're on Windows 10/11 Pro or Server
- You want native Windows integration
- You need PowerShell automation
- You prefer free, built-in solution

### Use VMware Workstation When:
- You need cross-platform support (Windows/Linux host)
- You prefer GUI-based management
- You have existing VMware infrastructure
- You need advanced features (better snapshot management, cloning, etc.)

---

## Known Limitations

1. **Network Configuration**: Requires manual GUI setup (cannot be fully automated like Hyper-V)

2. **PowerShell Automation**: Limited compared to Hyper-V cmdlets

3. **Linked Clones**: Require vmware-vdiskmanager.exe (included with VMware Workstation Pro)

4. **Shared Storage**: More complex to setup than Hyper-V (consider iSCSI or shared VMDK)

---

## Support and Feedback

For issues or questions:
1. Check [VMware-ImageConversion-Guide.md](VMware-ImageConversion-Guide.md) for conversion issues
2. Review VMware Workstation documentation
3. Consult VMware community forums

---

## License Notes

- **VMware Workstation Pro**: Commercial license required (30-day trial available)
- **Hyper-V**: Free with Windows 10/11 Pro or Server

Both setups use the same SQL Server FCI deployment scripts from `FCI-ConfigBased/install/` directory.

---

**Last Updated**: 2025-12-22
**Tested with**: VMware Workstation Pro 17.x, Windows Server 2022
