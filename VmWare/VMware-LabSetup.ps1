# VMware Workstation Lab Setup Script
# Creates SQL FCI lab VMs (LAB-DC, SQLNODE1, SQLNODE2 or SQLNODE3, SQLNODE4)
# Equivalent to Hyper-V LabSetup.ps1
# Network: Production-like configuration (NETWORK-DESIGN-DECISION.md)
#
# Usage:
#   .\VMware-LabSetup.ps1                      # Default: File Share Witness (SQLNODE1/2)
#   .\VMware-LabSetup.ps1 -ConfigProfile default       # Same as above
#   .\VMware-LabSetup.ps1 -ConfigProfile diskwitness   # Disk Witness (SQLNODE3/4)

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("default", "diskwitness")]
    [string]$ConfigProfile = "default"
)

$ErrorActionPreference = "Stop"

# ==================== CONFIGURATION ====================

# Paths (ADJUST THESE TO YOUR ENVIRONMENT)
$VMwareInstallPath = "C:\Program Files (x86)\VMware\VMware Workstation"
if (-not (Test-Path $VMwareInstallPath)) {
    $VMwareInstallPath = "C:\Program Files\VMware\VMware Workstation"
}
$vmrun = "$VMwareInstallPath\vmrun.exe"
$VMPath = "c:\VMware-Lab"  # Base directory for VMs
$BaseVMDK = "G:\Vm\Server2022Base\Virtual Hard Disks\Server2022Base.vmdk"  # Converted from VHDX

# Load configuration profile
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigFile = if ($ConfigProfile -eq "diskwitness") {
    "$ScriptDir\..\FCI-ConfigBased\config-vmware-diskwitness.ini"
} else {
    "$ScriptDir\..\FCI-ConfigBased\config-vmware.ini"
}

if (-not (Test-Path $ConfigFile)) {
    Write-Error "Config file not found: $ConfigFile"
    exit 1
}

Write-Host "=== Configuration Profile: $ConfigProfile ===" -ForegroundColor Cyan
Write-Host "Loading config: $ConfigFile" -ForegroundColor Gray
Write-Host ""

# Parse config file (simple INI parser)
function Get-IniValue {
    param([string]$File, [string]$Section, [string]$Key)
    $content = Get-Content $File
    $inSection = $false
    foreach ($line in $content) {
        if ($line -match "^\[$Section\]") { $inSection = $true; continue }
        if ($line -match "^\[.*\]") { $inSection = $false }
        if ($inSection -and $line -match "^$Key\s*=\s*(.*)") { return $matches[1].Trim() }
    }
    return $null
}

# Read VM names and IPs from config
$Node1Name = Get-IniValue -File $ConfigFile -Section "Nodes" -Key "Node1"
$Node2Name = Get-IniValue -File $ConfigFile -Section "Nodes" -Key "Node2"
$Node1IP = Get-IniValue -File $ConfigFile -Section "Nodes" -Key "Node1IP"
$Node2IP = Get-IniValue -File $ConfigFile -Section "Nodes" -Key "Node2IP"
$Node1NIC2IP = Get-IniValue -File $ConfigFile -Section "Network" -Key "Node1NIC2IP"
$Node2NIC2IP = Get-IniValue -File $ConfigFile -Section "Network" -Key "Node2NIC2IP"
$DCIP = Get-IniValue -File $ConfigFile -Section "DomainController" -Key "DCIP"
$Gateway = Get-IniValue -File $ConfigFile -Section "Network" -Key "Gateway"
$SubnetMask = Get-IniValue -File $ConfigFile -Section "Network" -Key "SubnetMask"

# Network Configuration - Production-like LAB (Both NICs on SAME network)
$VMnetName = "VMnet8"  # VMnet8 = NAT (internet access)
$VMnetType = "nat"

# Extract subnet from DCIP (e.g., 192.168.48.10 -> 192.168.48)
$VMnet8Subnet = $DCIP -replace '\.\d+$', ''

$IPs = @{
    # Primary NICs (NIC1) - Management + iSCSI network
    "LAB-DC-NIC1"    = $DCIP
    "$Node1Name-NIC1"  = $Node1IP
    "$Node2Name-NIC1"  = $Node2IP

    # Cluster Heartbeat NICs (NIC2) - Isolated 10.0.0.0/24 network
    "$Node1Name-NIC2"  = $Node1NIC2IP
    "$Node2Name-NIC2"  = $Node2NIC2IP
}

$DNS = "8.8.8.8"               # Google DNS (temporary, change to LAB-DC after setup)

# VM Resources
$RAM_DC = 8192   # MB
$RAM_SQL = 16384 # MB
$CPU_Count = 4
$OS_Disk_Size = 127  # GB (will use base VMDK)
$TempDB_Disk_Size = 50  # GB (for SQL nodes)

# VM folder suffix (to avoid conflicts between profiles)
$VMFolderSuffix = if ($ConfigProfile -eq "diskwitness") { "-DiskWitness" } else { "" }
Write-Host "[INFO] VM folder suffix: '$VMFolderSuffix'" -ForegroundColor Gray
Write-Host "       (Folders will be unique, but VM names/IPs remain the same)" -ForegroundColor Gray
Write-Host ""

# ==================== VALIDATION ====================

Write-Host "=== VMware Workstation Lab Setup ===" -ForegroundColor Cyan
Write-Host ""

# Check Administrator privileges
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "This script must be run as Administrator!"
    exit 1
}

# Check VMware Workstation
if (-not (Test-Path $vmrun)) {
    Write-Error "VMware Workstation not found: $vmrun"
    Write-Host "Please update VMwareInstallPath in this script." -ForegroundColor Yellow
    exit 1
}
Write-Host "VMware Workstation found: $vmrun" -ForegroundColor Green

# Check Base VMDK
if (-not (Test-Path $BaseVMDK)) {
    Write-Error "Base VMDK not found: $BaseVMDK"
    Write-Host ""
    Write-Host "You need to convert your Hyper-V base image first!" -ForegroundColor Yellow
    Write-Host "See: .\VMware-ImageConversion-Guide.md" -ForegroundColor Cyan
    Write-Host ""
    exit 1
}
Write-Host "Base VMDK found: $BaseVMDK" -ForegroundColor Green

# Create VM directory
if (-not (Test-Path $VMPath)) {
    New-Item -ItemType Directory -Path $VMPath | Out-Null
    Write-Host "Created VM directory: $VMPath" -ForegroundColor Green
}

Write-Host ""

# ==================== HELPER FUNCTIONS ====================

function New-VMXFile {
    param(
        [string]$VMName,
        [string]$VMXPath,
        [int]$MemoryMB,
        [int]$CPUCount,
        [string]$OSType = "windows2022-64",
        [string]$GuestOS = "windows2022srv-64",
        [string]$VMnetName,
        [int]$NICCount = 1
    )

    $vmxContent = @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "21"
displayName = "$VMName"
guestOS = "$GuestOS"
memsize = "$MemoryMB"
numvcpus = "$CPUCount"
vcpu.hotadd = "TRUE"
mem.hotadd = "TRUE"

# Disk Configuration (will be added separately)
scsi0.present = "TRUE"
scsi0.virtualDev = "lsisas1068"
scsi1.present = "TRUE"
scsi1.virtualDev = "lsisas1068"

# Network Configuration
ethernet0.present = "TRUE"
ethernet0.connectionType = "$VMnetType"
ethernet0.virtualDev = "vmxnet3"
ethernet0.vnet = "$VMnetName"
ethernet0.addressType = "generated"
"@

    # Add second NIC if needed (SQL nodes)
    if ($NICCount -eq 2) {
        $vmxContent += @"

ethernet1.present = "TRUE"
ethernet1.connectionType = "$VMnetType"
ethernet1.virtualDev = "vmxnet3"
ethernet1.vnet = "$VMnetName"
ethernet1.addressType = "generated"
"@
    }

    # Additional settings
    $vmxContent += @"

# USB and Sound (disabled for server)
usb.present = "FALSE"
sound.present = "FALSE"

# VMware Tools
isolation.tools.hgfs.disable = "FALSE"
guestOS.detailed.data = "architecture='X86' bitness='64' distroName='Microsoft Windows Server 2022' distroVersion='10.0' familyName='Windows' kernelVersion='10.0.20348.0'"

# Power settings
powerType.powerOff = "soft"
powerType.powerOn = "soft"
powerType.suspend = "soft"
powerType.reset = "soft"

# Firmware
firmware = "efi"
uefi.secureBoot.enabled = "FALSE"

# Other
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"

vmci0.present = "TRUE"
hpet0.present = "TRUE"
"@

    Set-Content -Path $VMXPath -Value $vmxContent -Encoding UTF8
    Write-Host "  Created VMX file: $VMXPath" -ForegroundColor Gray
}

function Add-VMDKToVMX {
    param(
        [string]$VMXPath,
        [string]$VMDKPath,
        [int]$ControllerNumber = 0,
        [int]$ControllerLocation = 0
    )

    $diskEntry = @"
scsi$($ControllerNumber):$($ControllerLocation).present = "TRUE"
scsi$($ControllerNumber):$($ControllerLocation).fileName = "$VMDKPath"
"@

    Add-Content -Path $VMXPath -Value $diskEntry -Encoding UTF8
    Write-Host "  Added disk: Controller $ControllerNumber Location $ControllerLocation -> $VMDKPath" -ForegroundColor Gray
}

# ==================== VM CREATION ====================

# VM definitions (folder names vs Windows hostnames)
# - VM folder/file names: LAB-DC, SQLNODE1, SQLNODE2 (may have suffix)
# - Windows hostnames: LAB-DC, SQLNODE01, SQLNODE02 (NO suffix)
$VMs = @(
    @{Name="LAB-DC"; Hostname="LAB-DC"},
    @{Name="SQLNODE1"; Hostname=$Node1Name},
    @{Name="SQLNODE2"; Hostname=$Node2Name}
)

Write-Host "VM List (folder suffix: '$VMFolderSuffix'):" -ForegroundColor Cyan
foreach ($vm in $VMs) {
    $NIC1_IP = $IPs["$($vm.Hostname)-NIC1"]
    $displayInfo = if ($vm.Name -eq "LAB-DC") {
        "(Hostname: $($vm.Hostname), IP: $NIC1_IP)"
    } else {
        $NIC2_IP = $IPs["$($vm.Hostname)-NIC2"]
        "(Hostname: $($vm.Hostname), NIC1: $NIC1_IP, NIC2: $NIC2_IP)"
    }
    Write-Host "  - $($vm.Name)$VMFolderSuffix $displayInfo" -ForegroundColor Gray
}
Write-Host ""

foreach ($vm in $VMs) {
    $VMBaseName = $vm.Name        # LAB-DC, SQLNODE1, SQLNODE2
    $Hostname = $vm.Hostname      # LAB-DC, SQLNODE01, SQLNODE02

    # VM folder and file names include suffix
    $VMFolderName = "$VMBaseName$VMFolderSuffix"
    $VMDir = "$VMPath\$VMFolderName"
    $VMXPath = "$VMDir\$VMFolderName.vmx"
    $OSDiskPath = "$VMDir\$VMFolderName-OS.vmdk"

    Write-Host ""
    Write-Host "Creating VM: $VMFolderName (Windows hostname: $Hostname)" -ForegroundColor Cyan

    # Skip if VM already exists
    if (Test-Path $VMXPath) {
        Write-Host "$VMFolderName already exists, skipping." -ForegroundColor Yellow
        continue
    }

    # Create VM directory
    if (-not (Test-Path $VMDir)) {
        New-Item -ItemType Directory -Path $VMDir | Out-Null
    }

    # Determine resources based on VM base name
    $Memory = if ($VMBaseName -eq "LAB-DC") { $RAM_DC } else { $RAM_SQL }
    $NICCount = if ($VMBaseName -eq "LAB-DC") { 1 } else { 2 }  # SQL nodes get 2 NICs

    # Create VMX file (display name includes suffix)
    New-VMXFile -VMName $VMFolderName `
                -VMXPath $VMXPath `
                -MemoryMB $Memory `
                -CPUCount $CPU_Count `
                -VMnetName $VMnetName `
                -NICCount $NICCount

    # Create linked clone from base VMDK (similar to Hyper-V differencing disk)
    Write-Host "  Creating linked clone from base image..." -ForegroundColor Gray

    # METHOD 1: Using vmware-vdiskmanager (creates linked clone)
    $vdiskmanager = "$VMwareInstallPath\vmware-vdiskmanager.exe"
    if (Test-Path $vdiskmanager) {
        # Create snapshot-based linked clone
        & $vdiskmanager -r $BaseVMDK -t 0 $OSDiskPath | Out-Null
        Write-Host "  OS disk created: $OSDiskPath" -ForegroundColor Gray
    } else {
        # METHOD 2: Copy base VMDK (slower, uses more space)
        Write-Host "  WARNING: vmware-vdiskmanager not found, copying base VMDK..." -ForegroundColor Yellow
        Copy-Item -Path $BaseVMDK -Destination $OSDiskPath -Force
    }

    # Add OS disk to VMX
    Add-VMDKToVMX -VMXPath $VMXPath -VMDKPath $OSDiskPath -ControllerNumber 0 -ControllerLocation 0

    # Add TempDB disk for SQL nodes
    if ($VMBaseName -ne "LAB-DC") {
        $TempDBDiskPath = "$VMDir\$VMFolderName-TempDB.vmdk"
        Write-Host "  Creating TempDB disk (${TempDB_Disk_Size}GB)..." -ForegroundColor Gray

        if (Test-Path $vdiskmanager) {
            & $vdiskmanager -c -s "${TempDB_Disk_Size}GB" -a lsisas1068 -t 0 $TempDBDiskPath | Out-Null
            Add-VMDKToVMX -VMXPath $VMXPath -VMDKPath $TempDBDiskPath -ControllerNumber 1 -ControllerLocation 0
            Write-Host "  TempDB disk created: $TempDBDiskPath" -ForegroundColor Gray
        } else {
            Write-Host "  WARNING: Cannot create TempDB disk without vmware-vdiskmanager" -ForegroundColor Yellow
            Write-Host "           Add disk manually in VMware Workstation UI" -ForegroundColor Yellow
        }
    }

    Write-Host "$VMFolderName created successfully!" -ForegroundColor Green
    Write-Host "  VMX: $VMXPath" -ForegroundColor Gray
    Write-Host "  Windows hostname will be: $Hostname" -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "=== VM Creation Complete ===" -ForegroundColor Green
Write-Host ""
Write-Host "VM Configuration Summary:" -ForegroundColor Cyan
Write-Host "  LAB-DC${VMFolderSuffix}:" -ForegroundColor White
Write-Host "    - RAM: $RAM_DC MB"
Write-Host "    - CPU: $CPU_Count cores"
Write-Host "    - NICs: 1 (on $VMnetName)"
Write-Host "    - Disks: OS only"
Write-Host ""
Write-Host "  SQLNODE1${VMFolderSuffix}, SQLNODE2${VMFolderSuffix}:" -ForegroundColor White
Write-Host "    - RAM: $RAM_SQL MB"
Write-Host "    - CPU: $CPU_Count cores"
Write-Host "    - NICs: 2 (both on $VMnetName - Production-like converged network)"
Write-Host "    - Disks: OS + TempDB (${TempDB_Disk_Size}GB)"
Write-Host ""
Write-Host "Network Architecture (Production-like LAB):" -ForegroundColor Cyan
Write-Host "  Based on: FCI-ConfigBased\docs\NETWORK-DESIGN-DECISION.md" -ForegroundColor Gray
Write-Host "  - Both NICs on SAME VMnet ($VMnetName - NAT)" -ForegroundColor White
Write-Host "  - NIC1: Primary (IP + GW + DNS)" -ForegroundColor White
Write-Host "  - NIC2: Redundant (IP, NO GW, NO DNS)" -ForegroundColor White
Write-Host "  - Cluster network role: ClusterAndClient (converged)" -ForegroundColor White
Write-Host ""
Write-Host "Next Steps:" -ForegroundColor Cyan
Write-Host "  1. Open VMware Workstation" -ForegroundColor White
Write-Host "  2. File > Open > Select each .vmx file:" -ForegroundColor White
foreach ($vm in $VMs) {
    $VMName = $vm.Name
    Write-Host "     $VMPath\$VMName$VMFolderSuffix\$VMName.vmx" -ForegroundColor Gray
}
Write-Host ""
Write-Host "  3. IMPORTANT: Set Windows hostname during OS setup!" -ForegroundColor Yellow
Write-Host ""
Write-Host "     VM Folder Name  →  Windows Hostname  →  IP Address" -ForegroundColor Cyan
Write-Host "     LAB-DC$VMFolderSuffix  →  LAB-DC  →  $DCIP" -ForegroundColor Gray
Write-Host "     SQLNODE1$VMFolderSuffix  →  $Node1Name  →  $Node1IP" -ForegroundColor Gray
Write-Host "     SQLNODE2$VMFolderSuffix  →  $Node2Name  →  $Node2IP" -ForegroundColor Gray
Write-Host ""
Write-Host "  4. Start VMs and configure network manually:" -ForegroundColor White
Write-Host ""
Write-Host "     LAB-DC$VMFolderSuffix (hostname: LAB-DC):" -ForegroundColor Yellow
Write-Host "       NIC1: IP: $DCIP  Mask: $SubnetMask  GW: $Gateway  DNS: $DNS" -ForegroundColor Gray
Write-Host ""
Write-Host "     SQLNODE1$VMFolderSuffix (hostname: $Node1Name):" -ForegroundColor Yellow
Write-Host "       NIC1: IP: $Node1IP  Mask: $SubnetMask  GW: $Gateway  DNS: $DNS (or LAB-DC IP after AD setup)" -ForegroundColor Gray
Write-Host "       NIC2: IP: $Node1NIC2IP  Mask: 255.255.255.0  NO GW  NO DNS (cluster heartbeat ONLY)" -ForegroundColor Gray
Write-Host ""
Write-Host "     SQLNODE2$VMFolderSuffix (hostname: $Node2Name):" -ForegroundColor Yellow
Write-Host "       NIC1: IP: $Node2IP  Mask: $SubnetMask  GW: $Gateway  DNS: $DNS (or LAB-DC IP after AD setup)" -ForegroundColor Gray
Write-Host "       NIC2: IP: $Node2NIC2IP  Mask: 255.255.255.0  NO GW  NO DNS (cluster heartbeat ONLY)" -ForegroundColor Gray
Write-Host ""
Write-Host "  5. Shared storage (iSCSI) will be added later for SQL FCI" -ForegroundColor Yellow
Write-Host ""
Write-Host "IMPORTANT Notes:" -ForegroundColor Cyan
Write-Host "  - VM folder names include suffix: '$VMFolderSuffix'" -ForegroundColor Yellow
Write-Host "  - Windows hostnames remain standard (LAB-DC, $Node1Name, $Node2Name)" -ForegroundColor Yellow
Write-Host "  - IP addresses are the SAME across profiles (VMs don't run simultaneously)" -ForegroundColor Yellow
Write-Host "  - Dedicated cluster heartbeat network (Microsoft best practice):" -ForegroundColor Gray
Write-Host "    - NIC1 ($VMnet8Subnet.0/24): Management + iSCSI traffic" -ForegroundColor Gray
Write-Host "    - NIC2 (10.0.0.0/24): Cluster heartbeat ONLY (isolated)" -ForegroundColor Gray
Write-Host ""

# Optional: Open VMware Workstation
$response = Read-Host "Would you like to open VMware Workstation now? (Y/N)"
if ($response -eq "Y" -or $response -eq "y") {
    $vmware = "$VMwareInstallPath\vmware.exe"
    if (Test-Path $vmware) {
        Start-Process -FilePath $vmware
    } else {
        Write-Host "VMware Workstation executable not found." -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "Script complete!" -ForegroundColor Green
