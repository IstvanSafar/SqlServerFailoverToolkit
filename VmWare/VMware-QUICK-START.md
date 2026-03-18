# VMware Workstation Lab - Quick Start

## TL;DR - What will I be doing?

You will create an SQL Server FCI (Failover Cluster Instance) lab environment in VMware Workstation that **matches the network architecture of the production environment**.

**Time**: 2-3 hours (conversion + setup + configuration)

---

## Prerequisites

- [x] **VMware Workstation Pro** installed (OK in WHP mode, Hyper-V can be left enabled)
- [ ] **Windows Server 2022 Base image** (VHDX format): `d:\Vm\Server2022Base\Virtual Hard Disks\Server2022Base.vhdx`
- [ ] **40GB+ RAM**, 200GB+ free space
- [ ] **Administrator privileges**

---

## Lab ready in 4 steps

### 1️⃣ Base Image Conversion (ONE-TIME, 15-30 minutes)

**VHDX → VMDK** conversion is required (Hyper-V images cannot be used in VMware).

**Recommended tool**: StarWind V2V Converter (free, GUI)

```powershell
# Download: https://www.starwindsoftware.com/starwind-v2v-converter
# After installation:
# 1. Launch StarWind V2V Converter
# 2. Source: Local file → d:\Vm\Server2022Base\Virtual Hard Disks\Server2022Base.vhdx
# 3. Destination: VMware growable image → D:\VM\Server2022Base\Server2022Base.vmdk
# 4. Convert (10-20 minutes)
```

**Detailed guide**: `VMware-ImageConversion-Guide.md`

---

### 2️⃣ Network Verification (2 minutes)

```powershell
# Run as Administrator
.\VMware-NetworkSetup.ps1
```

**What does it do?**
- Checks if VMnet8 (NAT) exists (default VMware network)
- Explains the network architecture matching the production environment
- Prints the IP addresses

**Important**: Note down the VMnet8 subnet! (e.g., 192.168.136.0/24)

**No manual configuration!** VMnet8 exists by default.

---

### 3️⃣ Creating VMs (5 minutes)

```powershell
# Edit the VMnet8 subnet in the script (line 11):
notepad .\VMware-LabSetup.ps1
# Modify: $VMnet8Subnet = "192.168.136"  # Your own VMnet8 subnet!

# Run as Administrator
.\VMware-LabSetup.ps1
```

**What does it do?**
- Creates 3 VMs: LAB-DC, SQLNODE1, SQLNODE2
- Generates VMX configuration files
- Creates linked clones (fast, efficient)
- 2nd NIC + TempDB disk for SQL nodes

**Output**: `D:\VMware-Lab\{VM-name}\{VM-name}.vmx`

---

### 4️⃣ VM Startup + Network Configuration (30 minutes)

**a) Open the VMs in VMware Workstation**:
```
File > Open > D:\VMware-Lab\LAB-DC\LAB-DC.vmx
File > Open > D:\VMware-Lab\SQLNODE1\SQLNODE1.vmx
File > Open > D:\VMware-Lab\SQLNODE2\SQLNODE2.vmx
```

**b) Start the VMs** (LAB-DC first!)

**c) Configure the network** (RDP/Console):

**LAB-DC** (1 NIC):
```powershell
New-NetIPAddress -InterfaceAlias "Ethernet0" -IPAddress "192.168.136.10" -PrefixLength 24 -DefaultGateway "192.168.136.2"
Set-DnsClientServerAddress -InterfaceAlias "Ethernet0" -ServerAddresses "8.8.8.8"
```

**SQLNODE1** (2 NICs):
```powershell
# NIC1 (Primary, +GW +DNS)
New-NetIPAddress -InterfaceAlias "Ethernet0" -IPAddress "192.168.136.11" -PrefixLength 24 -DefaultGateway "192.168.136.2"
Set-DnsClientServerAddress -InterfaceAlias "Ethernet0" -ServerAddresses "8.8.8.8"

# NIC2 (Redundant, NO GW, NO DNS)
New-NetIPAddress -InterfaceAlias "Ethernet1" -IPAddress "192.168.136.21" -PrefixLength 24
```

**SQLNODE2** (2 NICs): Same, but `.12` and `.22` IPs

**IMPORTANT**: Replace `192.168.136` with your own VMnet8 subnet!

---

## Network Architecture - Why this way?

### Production Environment (VMware vSphere):
```
Node1: [NIC1] + [NIC2] → 2 Standalone NICs → Single VLAN (DB-Production)
Node2: [NIC1] + [NIC2] → 2 Standalone NICs → Single VLAN (DB-Production)

❌ NO guest OS NIC Teaming (VMware best practice, LBFO deprecated)
✅ Hypervisor-level teaming (vSwitch uplinks)

Cluster network: ClusterAndClient (converged)
  - Client connections + Heartbeat on the SAME network
  - Windows Cluster automatically manages the 2 NICs
```

### LAB (VMware Workstation):
```
Node1: [NIC1 VMnet8] + [NIC2 VMnet8] → 2 separate NICs (NO teaming) → Same VMnet
Node2: [NIC1 VMnet8] + [NIC2 VMnet8] → 2 separate NICs (NO teaming) → Same VMnet

Cluster network: ClusterAndClient (converged)
  - Client connections + Heartbeat on the SAME VMnet8
  - NO NIC Teaming (VMware best practice - SAME as production!)
```

**IDENTICAL result**: Cluster validation clean, no warnings!

**Documentation**: `FCI-ConfigBased\docs\NETWORK-DESIGN-DECISION.md`

---

## Next Steps

1. **Domain Controller setup** (LAB-DC):
   - Install AD DS
   - Create domain: `lab.local`
   - Add SQL service account

2. **SQL Node domain join**:
   ```powershell
   Add-Computer -DomainName "lab.local" -Credential (Get-Credential)
   ```

3. **Shared Storage** (iSCSI or shared VMDK):
   - Data disks: 100GB+
   - Log disks: 50GB+

4. **FCI Installation**:
   - Use `FCI-ConfigBased\install\` scripts
   - Configure Config.ini for the VMware environment

---

## Quick Verification

```powershell
# Environment verification
.\VMware-Verify.ps1

# Everything green? → You're ready! 🎉
# Any red? → See recommendations at the end of the script
```

---

## Frequently Asked Questions

**Q: Why VMnet8 and not VMnet2?**
A: VMnet8 = default NAT network, internet access, no manual configuration required.

**Q: Will FCI work with both NICs on VMnet8?**
A: Yes! This is EXACTLY the production environment (converged network). Cluster validation will be clean.

**Q: Is NIC Teaming needed in the LAB?**
A: NO. LAB and Production VMware config are the SAME: 2 standalone NICs (VMware best practice). Guest OS NIC Teaming is unnecessary, redundancy is at the hypervisor level!

**Q: Can Hyper-V and VMware run together?**
A: Yes, in WHP mode (see: `VMware-HyperV-Compatibility.md`). ~10% performance loss.

---

## Issues?

| Issue | Solution |
|------|----------|
| Base VMDK not found | Run the conversion (StarWind V2V Converter) |
| VMnet8 not found | Check VMware installation, Virtual Network Editor |
| IPs not pingable | Check subnet, gateway, firewall |
| VM doesn't boot | UEFI + Secure Boot OFF, check SCSI controller |

**Detailed troubleshooting**: `VMware-README.md` > Troubleshooting

---

## File Reference

| File | Purpose |
|------|-----|
| `VMware-NetworkSetup.ps1` | Network verification, VMnet8 verify |
| `VMware-LabSetup.ps1` | Creating VMs |
| `VMware-Verify.ps1` | Full environment verification |
| `VMware-ImageConversion-Guide.md` | VHDX → VMDK conversion guide |
| `VMware-README.md` | Full documentation |
| `VMware-HyperV-Compatibility.md` | Hyper-V + VMware interoperability |
| **`VMware-QUICK-START.md`** | **This file** |

---

**Ready? Let's go! 🚀**

```powershell
# 1. Convert the base image (StarWind V2V Converter)
# 2. .\VMware-NetworkSetup.ps1
# 3. .\VMware-LabSetup.ps1
# 4. Start the VMs, configure the network
# 5. FCI installation (FCI-ConfigBased\install\)
```

**Happy lab building! 🎉**
