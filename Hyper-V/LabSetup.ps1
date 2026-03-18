$ErrorActionPreference = "Stop"

$VMPath = "C:\ProgramData\Microsoft\Windows\Virtual Hard Disks\"
$BaseVHD = "d:\Vm\Server2022Base\Virtual Hard Disks\Server2022Base.vhdx"
$SwitchName = "LAB-Network"  # Using existing LAB-Network switch
$RAM_DC = 8GB
$RAM_SQL = 16GB

$IPs = @{
    "LAB-DC"    = "192.168.145.233"
    "SQLNODE1"  = "192.168.145.234"
    "SQLNODE2"  = "192.168.145.235"
}

$Gateway = "192.168.145.1"
$SubnetMask = "255.255.255.0"
$DNS = "1.1.1.2"

if (-not (Test-Path $BaseVHD)) {
    Write-Error "Base VHD not found: $BaseVHD"
    exit 1
}

# Verify LabNAT switch exists
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
    Write-Error "Virtual switch '$SwitchName' not found! Please create it first."
    Write-Host ""
    Write-Host "To create LabNAT switch, run:" -ForegroundColor Yellow
    Write-Host "  .\Nat.ps1" -ForegroundColor Cyan
    Write-Host ""
    exit 1
}

if (-not (Test-Path $VMPath)) {
    New-Item -ItemType Directory -Path $VMPath | Out-Null
}

$VMs = @("LAB-DC", "SQLNODE1", "SQLNODE2")

foreach ($VM in $VMs) {
    Write-Host ""
    Write-Host "Creating: $VM"
    
    if (Get-VM -Name $VM -ErrorAction SilentlyContinue) {
        Write-Host "$VM already exists, skipping."
        continue
    }
    
    $VMDir = "$VMPath\$VM"
    $VHDOS = "$VMDir\$VM-OS.vhdx"
    
    if (-not (Test-Path $VMDir)) { 
        New-Item -ItemType Directory -Path $VMDir | Out-Null 
    }
    
    New-VHD -Path $VHDOS -ParentPath $BaseVHD -Differencing | Out-Null
    
    $Memory = if ($VM -eq "LAB-DC") { $RAM_DC } else { $RAM_SQL }
    
    New-VM -Name $VM -MemoryStartupBytes $Memory -Generation 2 -VHDPath $VHDOS -SwitchName $SwitchName | Out-Null
    
    Set-VMProcessor -VMName $VM -Count 4
    Set-VMFirmware -VMName $VM -EnableSecureBoot Off
    Set-VM -Name $VM -AutomaticStartAction Nothing -AutomaticStopAction Save

    # Add 2nd NIC for cluster redundancy (SQL nodes only)
    if ($VM -ne "LAB-DC") {
        Write-Host "  Adding 2nd NIC for cluster redundancy..."
        Add-VMNetworkAdapter -VMName $VM -SwitchName $SwitchName

        # Add TempDB disk
        $VHDTempdb = "$VMDir\$VM-Tempdb.vhdx"
        New-VHD -Path $VHDTempdb -SizeBytes 50GB | Out-Null
        Add-VMScsiController -VMName $VM
        Add-VMHardDiskDrive -VMName $VM -Path $VHDTempdb -ControllerType SCSI -ControllerNumber 1 -ControllerLocation 0
    }
    
    Enable-VMIntegrationService -VMName $VM -Name "Guest Service Interface" -ErrorAction SilentlyContinue
    
    Write-Host "$VM created successfully."
}

Write-Host ""
Write-Host "Complete. VMs ready."
Write-Host ""
Write-Host "SQL node configuration:"
Write-Host "  Network: 2 NICs (both on $SwitchName) - cluster redundancy" -ForegroundColor Green
Write-Host "  Disk layout:"
Write-Host "    SCSI 0 (Controller 0): OS disk (C:)"
Write-Host "    SCSI 1 (Controller 1) Location 0: TempDB disk (50GB)"
Write-Host ""
Write-Host "NOTE: Data and Log disks will be shared storage (iSCSI)" -ForegroundColor Yellow
Write-Host ""
Write-Host "Manual IP configuration after VM startup:"

foreach ($VM in $VMs) {
    Write-Host "$VM - IP: $($IPs[$VM])  Mask: $SubnetMask  Gateway: $Gateway  DNS: $DNS"
}