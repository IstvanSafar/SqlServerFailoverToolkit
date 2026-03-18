# VMware Workstation Environment Verification Script
# Checks prerequisites and configuration for SQL FCI lab setup

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "=== VMware Workstation Lab Environment Verification ===" -ForegroundColor Cyan
Write-Host ""

$allChecks = @()

# ==================== HELPER FUNCTIONS ====================

function Add-CheckResult {
    param(
        [string]$Category,
        [string]$Check,
        [bool]$Passed,
        [string]$Message,
        [string]$Recommendation = ""
    )

    $script:allChecks += [PSCustomObject]@{
        Category       = $Category
        Check          = $Check
        Passed         = $Passed
        Message        = $Message
        Recommendation = $Recommendation
    }
}

function Show-CheckResult {
    param(
        [string]$Check,
        [bool]$Passed,
        [string]$Message
    )

    $icon = if ($Passed) { "[OK]" } else { "[FAIL]" }
    $color = if ($Passed) { "Green" } else { "Red" }

    Write-Host "$icon $Check" -ForegroundColor $color
    if ($Message) {
        Write-Host "     $Message" -ForegroundColor Gray
    }
}

# ==================== SYSTEM CHECKS ====================

Write-Host "System Checks:" -ForegroundColor Yellow
Write-Host ""

# Check 1: Administrator privileges
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Add-CheckResult -Category "System" -Check "Administrator Privileges" -Passed $isAdmin `
    -Message $(if ($isAdmin) { "Running as Administrator" } else { "NOT running as Administrator" }) `
    -Recommendation "Run PowerShell as Administrator"
Show-CheckResult -Check "Administrator Privileges" -Passed $isAdmin -Message $(if ($isAdmin) { "OK" } else { "Run as Admin!" })

# Check 2: Windows version
$osVersion = [System.Environment]::OSVersion.Version
$isWindows10Plus = $osVersion.Major -ge 10
Add-CheckResult -Category "System" -Check "Windows Version" -Passed $isWindows10Plus `
    -Message "Windows $($osVersion.Major).$($osVersion.Minor) Build $($osVersion.Build)" `
    -Recommendation "Windows 10/11 or Server 2016+ recommended"
Show-CheckResult -Check "Windows Version" -Passed $isWindows10Plus -Message "Build $($osVersion.Build)"

# Check 3: Available RAM
$totalRAM = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB
$ramOK = $totalRAM -ge 40
Add-CheckResult -Category "System" -Check "Available RAM" -Passed $ramOK `
    -Message "$([math]::Round($totalRAM, 1)) GB total" `
    -Recommendation "40GB+ recommended (8GB DC + 16GB x2 SQL nodes)"
Show-CheckResult -Check "Available RAM" -Passed $ramOK -Message "$([math]::Round($totalRAM, 1)) GB"

# Check 4: Available disk space
$drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null }
$cDrive = $drives | Where-Object { $_.Name -eq "C" }
$dDrive = $drives | Where-Object { $_.Name -eq "D" }
$diskSpaceOK = $false
if ($cDrive -and $cDrive.Free/1GB -ge 200) { $diskSpaceOK = $true }
if ($dDrive -and $dDrive.Free/1GB -ge 200) { $diskSpaceOK = $true }
Add-CheckResult -Category "System" -Check "Available Disk Space" -Passed $diskSpaceOK `
    -Message "C: $([math]::Round($cDrive.Free/1GB, 1)) GB, D: $([math]::Round($dDrive.Free/1GB, 1)) GB" `
    -Recommendation "200GB+ free space recommended"
Show-CheckResult -Check "Disk Space" -Passed $diskSpaceOK -Message "$(if($diskSpaceOK){'Sufficient'}else{'Insufficient'})"

Write-Host ""

# ==================== VMWARE CHECKS ====================

Write-Host "VMware Workstation Checks:" -ForegroundColor Yellow
Write-Host ""

# Check 5: VMware Workstation installation
$vmwarePaths = @(
    "C:\Program Files (x86)\VMware\VMware Workstation",
    "C:\Program Files\VMware\VMware Workstation"
)
$vmwareInstalled = $false
$vmwarePath = ""
foreach ($path in $vmwarePaths) {
    if (Test-Path $path) {
        $vmwareInstalled = $true
        $vmwarePath = $path
        break
    }
}
Add-CheckResult -Category "VMware" -Check "VMware Workstation" -Passed $vmwareInstalled `
    -Message $(if ($vmwareInstalled) { "Found at: $vmwarePath" } else { "Not found" }) `
    -Recommendation "Install VMware Workstation Pro 15+"
Show-CheckResult -Check "VMware Workstation" -Passed $vmwareInstalled -Message $(if ($vmwareInstalled) { $vmwarePath } else { "Not installed" })

# Check 6: vmrun.exe
$vmrunPath = "$vmwarePath\vmrun.exe"
$vmrunExists = Test-Path $vmrunPath
Add-CheckResult -Category "VMware" -Check "vmrun.exe" -Passed $vmrunExists `
    -Message $(if ($vmrunExists) { "Found" } else { "Not found" }) `
    -Recommendation "Required for VM management"
Show-CheckResult -Check "vmrun.exe" -Passed $vmrunExists -Message $(if ($vmrunExists) { "OK" } else { "Missing" })

# Check 7: vmware-vdiskmanager.exe
$vdiskPath = "$vmwarePath\vmware-vdiskmanager.exe"
$vdiskExists = Test-Path $vdiskPath
Add-CheckResult -Category "VMware" -Check "vmware-vdiskmanager.exe" -Passed $vdiskExists `
    -Message $(if ($vdiskExists) { "Found" } else { "Not found" }) `
    -Recommendation "Required for linked clone creation"
Show-CheckResult -Check "vmware-vdiskmanager.exe" -Passed $vdiskExists -Message $(if ($vdiskExists) { "OK" } else { "Missing" })

# Check 8: VMware services
$vmwareServices = Get-Service -Name "VMware*" -ErrorAction SilentlyContinue
$servicesRunning = $vmwareServices | Where-Object { $_.Status -eq "Running" }
$servicesOK = $servicesRunning.Count -gt 0
Add-CheckResult -Category "VMware" -Check "VMware Services" -Passed $servicesOK `
    -Message "$($servicesRunning.Count) services running" `
    -Recommendation "Start VMware Workstation services"
Show-CheckResult -Check "VMware Services" -Passed $servicesOK -Message "$($servicesRunning.Count) running"

Write-Host ""

# ==================== BASE IMAGE CHECKS ====================

Write-Host "Base Image Checks:" -ForegroundColor Yellow
Write-Host ""

# Check 9: Hyper-V base VHDX
$baseVHDX = "d:\Vm\Server2022Base\Virtual Hard Disks\Server2022Base.vhdx"
$vhdxExists = Test-Path $baseVHDX
Add-CheckResult -Category "Base Image" -Check "Hyper-V Base VHDX" -Passed $vhdxExists `
    -Message $(if ($vhdxExists) { "Found: $baseVHDX" } else { "Not found: $baseVHDX" }) `
    -Recommendation "Source image for conversion"
Show-CheckResult -Check "Hyper-V Base VHDX" -Passed $vhdxExists -Message $(if ($vhdxExists) { "Found" } else { "Not found" })

# Check 10: VMware base VMDK (expected location)
$baseVMDK = "D:\VM\Server2022Base\Server2022Base.vmdk"
$vmdkExists = Test-Path $baseVMDK
Add-CheckResult -Category "Base Image" -Check "VMware Base VMDK" -Passed $vmdkExists `
    -Message $(if ($vmdkExists) { "Found: $baseVMDK" } else { "Not found: $baseVMDK" }) `
    -Recommendation "Convert VHDX to VMDK using StarWind V2V Converter"
Show-CheckResult -Check "VMware Base VMDK" -Passed $vmdkExists -Message $(if ($vmdkExists) { "Converted" } else { "Not converted yet" })

Write-Host ""

# ==================== NETWORK CHECKS ====================

Write-Host "Network Checks:" -ForegroundColor Yellow
Write-Host ""

# Check 11: VMnet configuration (registry check)
$vmnetRegistry = "HKLM:\SOFTWARE\VMware, Inc.\VMnetLib\VMnetConfig"
$vmnetConfigExists = Test-Path $vmnetRegistry
Add-CheckResult -Category "Network" -Check "VMnet Configuration" -Passed $vmnetConfigExists `
    -Message $(if ($vmnetConfigExists) { "Registry found" } else { "Registry not found" }) `
    -Recommendation "Configure VMnet2 in Virtual Network Editor"
Show-CheckResult -Check "VMnet Registry" -Passed $vmnetConfigExists -Message $(if ($vmnetConfigExists) { "OK" } else { "Not configured" })

# Check 12: VMnet8 (NAT network - default)
$vmnet8Exists = $false
if ($vmnetConfigExists) {
    $vmnet8Path = "$vmnetRegistry\vmnet8"
    $vmnet8Exists = Test-Path $vmnet8Path
}
Add-CheckResult -Category "Network" -Check "VMnet8 (NAT Network)" -Passed $vmnet8Exists `
    -Message $(if ($vmnet8Exists) { "Configured (default NAT)" } else { "Not configured" }) `
    -Recommendation "VMnet8 should exist by default. Verify VMware installation."
Show-CheckResult -Check "VMnet8 (NAT)" -Passed $vmnet8Exists -Message $(if ($vmnet8Exists) { "OK" } else { "Missing!" })

Write-Host ""

# ==================== VM CHECKS ====================

Write-Host "VM Checks:" -ForegroundColor Yellow
Write-Host ""

# Check 13: VM directory
$vmPath = "C:\VMware-Lab"
$vmPathExists = Test-Path $vmPath
Add-CheckResult -Category "VMs" -Check "VM Directory" -Passed $vmPathExists `
    -Message $(if ($vmPathExists) { "$vmPath exists" } else { "$vmPath not found" }) `
    -Recommendation "Will be created by VMware-LabSetup.ps1"
Show-CheckResult -Check "VM Directory" -Passed $vmPathExists -Message $(if ($vmPathExists) { "Exists" } else { "Not created yet" })

# Check 14: VM files
$vms = @("LAB-DC", "SQLNODE1", "SQLNODE2")
$vmFilesExist = $false
$vmCount = 0
foreach ($vm in $vms) {
    $vmxPath = "$vmPath\$vm\$vm.vmx"
    if (Test-Path $vmxPath) {
        $vmCount++
    }
}
$vmFilesExist = $vmCount -eq 3
Add-CheckResult -Category "VMs" -Check "VM Files" -Passed $vmFilesExist `
    -Message "$vmCount of 3 VMs found" `
    -Recommendation "Run VMware-LabSetup.ps1 to create VMs"
Show-CheckResult -Check "VM Files" -Passed $vmFilesExist -Message "$vmCount of 3 VMs"

Write-Host ""

# ==================== SUMMARY ====================

Write-Host "=== Verification Summary ===" -ForegroundColor Cyan
Write-Host ""

$totalChecks = $allChecks.Count
$passedChecks = ($allChecks | Where-Object { $_.Passed }).Count
$failedChecks = $totalChecks - $passedChecks

Write-Host "Total Checks: $totalChecks" -ForegroundColor White
Write-Host "Passed: $passedChecks" -ForegroundColor Green
Write-Host "Failed: $failedChecks" -ForegroundColor $(if ($failedChecks -eq 0) { "Green" } else { "Red" })
Write-Host ""

if ($failedChecks -gt 0) {
    Write-Host "Failed Checks:" -ForegroundColor Red
    $allChecks | Where-Object { -not $_.Passed } | ForEach-Object {
        Write-Host "  [$($_.Category)] $($_.Check)" -ForegroundColor Yellow
        Write-Host "     Issue: $($_.Message)" -ForegroundColor Gray
        if ($_.Recommendation) {
            Write-Host "     Recommendation: $($_.Recommendation)" -ForegroundColor Cyan
        }
    }
    Write-Host ""
}

# ==================== RECOMMENDATIONS ====================

Write-Host "=== Next Steps ===" -ForegroundColor Cyan
Write-Host ""

if (-not $vmwareInstalled) {
    Write-Host "1. Install VMware Workstation Pro" -ForegroundColor Yellow
    Write-Host "   Download: https://www.vmware.com/products/workstation-pro.html" -ForegroundColor Gray
    Write-Host ""
}

if ($vhdxExists -and -not $vmdkExists) {
    Write-Host "2. Convert Base Image (VHDX to VMDK)" -ForegroundColor Yellow
    Write-Host "   Read: .\VMware-ImageConversion-Guide.md" -ForegroundColor Gray
    Write-Host "   Tool: StarWind V2V Converter (recommended)" -ForegroundColor Gray
    Write-Host ""
}

if (-not $vmnet8Exists) {
    Write-Host "3. Verify Network (VMnet8)" -ForegroundColor Yellow
    Write-Host "   Run: .\VMware-NetworkSetup.ps1" -ForegroundColor Gray
    Write-Host "   VMnet8 should exist by default. Check Virtual Network Editor." -ForegroundColor Gray
    Write-Host ""
}

if (-not $vmFilesExist -and $vmdkExists -and $vmnet8Exists) {
    Write-Host "4. Create VMs" -ForegroundColor Yellow
    Write-Host "   Run: .\VMware-LabSetup.ps1" -ForegroundColor Gray
    Write-Host ""
}

if ($passedChecks -eq $totalChecks) {
    Write-Host "All checks passed! Lab environment is ready." -ForegroundColor Green
    Write-Host ""
    Write-Host "Next: Open VMware Workstation and start VMs" -ForegroundColor Cyan
    Write-Host ""
}

# ==================== DETAILED REPORT ====================

$response = Read-Host "Would you like to see a detailed report? (Y/N)"
if ($response -eq "Y" -or $response -eq "y") {
    Write-Host ""
    Write-Host "=== Detailed Report ===" -ForegroundColor Cyan
    Write-Host ""

    $allChecks | Group-Object -Property Category | ForEach-Object {
        Write-Host "$($_.Name):" -ForegroundColor Yellow
        $_.Group | ForEach-Object {
            $icon = if ($_.Passed) { "[OK]" } else { "[FAIL]" }
            $color = if ($_.Passed) { "Green" } else { "Red" }
            Write-Host "  $icon $($_.Check)" -ForegroundColor $color
            Write-Host "      $($_.Message)" -ForegroundColor Gray
            if (-not $_.Passed -and $_.Recommendation) {
                Write-Host "      Recommendation: $($_.Recommendation)" -ForegroundColor Cyan
            }
        }
        Write-Host ""
    }
}

Write-Host ""
Write-Host "Script complete!" -ForegroundColor Green
