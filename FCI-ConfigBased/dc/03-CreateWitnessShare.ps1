<#
.SYNOPSIS
    Creates file share witness for SQL Server FCI cluster on Domain Controller.

.DESCRIPTION
    Creates a shared folder for cluster quorum witness:
    - Creates local folder: C:\ClusterWitness\SQLFCI-CLUSTER-Witness
    - Creates SMB share: \\LAB-DC\SQLFCI-CLUSTER-Witness
    - Grants Full Control to CNO (Cluster Name Object)

.NOTES
    Author: István Sáfár
    Date: 2025-11-01
    Prerequisites:
    - Run on Domain Controller (LAB-DC)
    - CNO already created (01-CreateADAccounts.ps1)
    - Run as Domain Administrator
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Create Cluster Witness Share" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config
$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"

# Witness configuration
$WitnessFolderRoot = "C:\ClusterWitness"
$WitnessFolderName = "$ClusterName-Witness"
$WitnessFolderPath = "$WitnessFolderRoot\$WitnessFolderName"
$WitnessShareName = "$WitnessFolderName"

Write-Host "[CONFIG] Witness Configuration:" -ForegroundColor Cyan
Write-Host "  Cluster Name: $ClusterName" -ForegroundColor White
Write-Host "  Folder Path:  $WitnessFolderPath" -ForegroundColor White
Write-Host "  Share Name:   $WitnessShareName" -ForegroundColor White
Write-Host "  UNC Path:     \\$env:COMPUTERNAME\$WitnessShareName" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Create Root Folder
# ============================================================================
Write-Host "[STEP 1] Create Root Folder" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (-not (Test-Path $WitnessFolderRoot)) {
    Write-Host "[INFO] Creating root folder: $WitnessFolderRoot" -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $WitnessFolderRoot -Force | Out-Null
    Write-Host "[OK] Root folder created" -ForegroundColor Green
} else {
    Write-Host "[INFO] Root folder already exists: $WitnessFolderRoot" -ForegroundColor Yellow
}

# ============================================================================
# STEP 2: Create Witness Folder
# ============================================================================
Write-Host "`n[STEP 2] Create Witness Folder" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (-not (Test-Path $WitnessFolderPath)) {
    Write-Host "[INFO] Creating witness folder: $WitnessFolderPath" -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $WitnessFolderPath -Force | Out-Null
    Write-Host "[OK] Witness folder created" -ForegroundColor Green
} else {
    Write-Host "[INFO] Witness folder already exists: $WitnessFolderPath" -ForegroundColor Yellow
}

# ============================================================================
# STEP 3: Create SMB Share
# ============================================================================
Write-Host "`n[STEP 3] Create SMB Share" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$existingShare = Get-SmbShare -Name $WitnessShareName -ErrorAction SilentlyContinue

if ($existingShare) {
    Write-Host "[WARNING] Share already exists: $WitnessShareName" -ForegroundColor Yellow
    Write-Host "[INFO] Removing existing share..." -ForegroundColor Cyan
    Remove-SmbShare -Name $WitnessShareName -Force
}

Write-Host "[INFO] Creating SMB share: $WitnessShareName" -ForegroundColor Cyan
New-SmbShare -Name $WitnessShareName -Path $WitnessFolderPath -FullAccess "Everyone" -Description "Cluster Quorum Witness for $ClusterName"

Write-Host "[OK] SMB share created" -ForegroundColor Green

# ============================================================================
# STEP 4: Set NTFS Permissions for CNO
# ============================================================================
Write-Host "`n[STEP 4] Set NTFS Permissions" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Granting Full Control to CNO: $DomainNetBIOS\$ClusterName`$" -ForegroundColor Cyan

try {
    # Get current ACL
    $acl = Get-Acl -Path $WitnessFolderPath

    # Add CNO with Full Control
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        "$DomainNetBIOS\$ClusterName`$",
        "FullControl",
        "ContainerInherit,ObjectInherit",
        "None",
        "Allow"
    )

    $acl.AddAccessRule($rule)
    Set-Acl -Path $WitnessFolderPath -AclObject $acl

    Write-Host "[OK] NTFS permissions configured" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Failed to set NTFS permissions: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[WARNING] You may need to manually grant permissions to: $DomainNetBIOS\$ClusterName`$" -ForegroundColor Yellow
}

# ============================================================================
# STEP 5: Verify Share Access
# ============================================================================
Write-Host "`n[STEP 5] Verification" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Share Details:" -ForegroundColor Cyan
Get-SmbShare -Name $WitnessShareName | Format-List Name, Path, Description

Write-Host "[INFO] Share Permissions:" -ForegroundColor Cyan
Get-SmbShareAccess -Name $WitnessShareName | Format-Table -AutoSize

Write-Host "[INFO] NTFS Permissions:" -ForegroundColor Cyan
(Get-Acl -Path $WitnessFolderPath).Access |
    Where-Object { $_.IdentityReference -like "*$ClusterName*" } |
    Format-Table IdentityReference, FileSystemRights, AccessControlType -AutoSize

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "`n[SUCCESS] Cluster Witness Share created successfully!" -ForegroundColor Green
Write-Host ""
Write-Host "[INFO] UNC Path: \\$env:COMPUTERNAME\$WitnessShareName" -ForegroundColor Cyan
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "Automated (recommended):" -ForegroundColor Cyan
Write-Host "  .\Run-NextStep.ps1" -ForegroundColor White
Write-Host ""
Write-Host "Manual - Configure SQL nodes:" -ForegroundColor Cyan
Write-Host "  On BOTH SQLNODE1 and SQLNODE2:" -ForegroundColor White
Write-Host "    .\install\00-FirstBoot.ps1" -ForegroundColor Gray
Write-Host "    .\install\01-JoinDomain.ps1" -ForegroundColor Gray
Write-Host "    .\install\02-InitializeLocalDisks.ps1" -ForegroundColor Gray
Write-Host "    .\install\03-InstallFailoverClustering.ps1" -ForegroundColor Gray
Write-Host "    .\install\03a-ConnectISCSI.ps1" -ForegroundColor Gray
Write-Host ""
