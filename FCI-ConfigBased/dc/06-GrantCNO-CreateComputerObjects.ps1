<#
.SYNOPSIS
    Grants CNO (Cluster Name Object) Create Computer Objects permission on OU.

.DESCRIPTION
    Fixes cluster validation error:
    "The cluster network name does not have Create Computer Objects permissions on the OU"

    This permission is required for:
    - SQL Server FCI installation
    - Creating additional cluster resources
    - Proper cluster operation

.NOTES
    Author: István Sáfár
    Date: 2025-12-20
    Prerequisites:
    - Run on Domain Controller
    - Domain Admin rights
    - CNO already created (01-CreateADAccounts.ps1)
    - OU structure exists (00-CreateOUStructure.ps1)
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Grant CNO Create Computer Objects Permission" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config
$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
$ComputerOU = Get-ConfigValue -Config $Config -Section "General" -Key "ComputerOU"
$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"

Write-Host "[CONFIG] Configuration:" -ForegroundColor Green
Write-Host "  CNO Name: $ClusterName" -ForegroundColor White
Write-Host "  Target OU: $ComputerOU" -ForegroundColor White
Write-Host "  Domain: $DomainNetBIOS" -ForegroundColor White
Write-Host ""

# Import Active Directory module
try {
    Import-Module ActiveDirectory -ErrorAction Stop
    Write-Host "[OK] Active Directory module loaded" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Cannot load Active Directory module: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 1: Verify CNO Exists
# ============================================================================
Write-Host "[STEP 1] Verify CNO exists" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $CNO = Get-ADComputer -Identity $ClusterName -ErrorAction Stop
    Write-Host "[OK] CNO found: $ClusterName" -ForegroundColor Green
    Write-Host "  Distinguished Name: $($CNO.DistinguishedName)" -ForegroundColor Cyan
    Write-Host "  Enabled: $($CNO.Enabled)" -ForegroundColor Cyan
} catch {
    Write-Host "[ERROR] CNO not found: $ClusterName" -ForegroundColor Red
    Write-Host "[INFO] Run dc\01-CreateADAccounts.ps1 first" -ForegroundColor Yellow
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 2: Verify OU Exists
# ============================================================================
Write-Host "[STEP 2] Verify OU exists" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $OU = Get-ADOrganizationalUnit -Identity $ComputerOU -ErrorAction Stop
    Write-Host "[OK] OU found: $($OU.Name)" -ForegroundColor Green
    Write-Host "  Distinguished Name: $($OU.DistinguishedName)" -ForegroundColor Cyan
} catch {
    Write-Host "[ERROR] OU not found: $ComputerOU" -ForegroundColor Red
    Write-Host "[INFO] Run dc\00-CreateOUStructure.ps1 first" -ForegroundColor Yellow
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 3: Grant Create Computer Objects Permission
# ============================================================================
Write-Host "[STEP 3] Grant Create Computer Objects Permission" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Granting CNO permission to create computer objects in OU..." -ForegroundColor Cyan
Write-Host ""

try {
    # Get OU ACL
    $ouPath = "AD:\$ComputerOU"
    $acl = Get-Acl -Path $ouPath

    # CNO computer account name is: DOMAIN\ClusterName$ (with $ at the end)
    $cnoAccount = "$DomainNetBIOS\$ClusterName$"
    Write-Host "[INFO] CNO Account: $cnoAccount" -ForegroundColor Cyan

    $cnoUser = New-Object System.Security.Principal.NTAccount($cnoAccount)
    $cnoIdentity = $cnoUser.Translate([System.Security.Principal.SecurityIdentifier])

    # Create Computer Objects permission
    # ObjectType GUID for Computer objects: bf967a86-0de6-11d0-a285-00aa003049e2
    $computerObjectGuid = [GUID]"bf967a86-0de6-11d0-a285-00aa003049e2"

    # Extended right: Create Child (CC)
    $ace = New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $cnoIdentity,
        [System.DirectoryServices.ActiveDirectoryRights]::CreateChild,
        [System.Security.AccessControl.AccessControlType]::Allow,
        $computerObjectGuid,
        [System.DirectoryServices.ActiveDirectorySecurityInheritance]::All
    )

    # Add the access rule
    $acl.AddAccessRule($ace)

    # Apply the ACL
    Set-Acl -Path $ouPath -AclObject $acl

    Write-Host "[OK] Permission granted successfully!" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Account:    $cnoAccount" -ForegroundColor White
    Write-Host "  Permission: Create Computer Objects" -ForegroundColor White
    Write-Host "  Target OU:  $ComputerOU" -ForegroundColor White

} catch {
    Write-Host "[ERROR] Failed to grant permission: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[MANUAL FIX]:" -ForegroundColor Yellow
    Write-Host "  1. Open 'Active Directory Users and Computers'" -ForegroundColor White
    Write-Host "  2. View → Advanced Features (enable)" -ForegroundColor White
    Write-Host "  3. Navigate to: $ComputerOU" -ForegroundColor White
    Write-Host "  4. Right-click OU → Properties → Security" -ForegroundColor White
    Write-Host "  5. Add → $cnoAccount" -ForegroundColor White
    Write-Host "  6. Permissions: Allow 'Create Computer Objects'" -ForegroundColor White
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 4: Verification
# ============================================================================
Write-Host "[STEP 4] Verification" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Verifying permission..." -ForegroundColor Cyan

try {
    $acl = Get-Acl -Path "AD:\$ComputerOU"
    $cnoAccount = "$DomainNetBIOS\$ClusterName$"

    $cnoPermissions = $acl.Access | Where-Object {
        $_.IdentityReference -like "*$ClusterName*" -and
        $_.ActiveDirectoryRights -match "CreateChild"
    }

    if ($cnoPermissions) {
        Write-Host "[OK] Permission verified successfully!" -ForegroundColor Green
        Write-Host ""
        Write-Host "  CNO can now create computer objects in this OU" -ForegroundColor White
    } else {
        Write-Host "[WARNING] Could not verify permission (may still be correct)" -ForegroundColor Yellow
    }

} catch {
    Write-Host "[WARNING] Verification failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  CNO Permission Granted Successfully!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "  CNO Name:       $ClusterName" -ForegroundColor White
Write-Host "  Account:        $DomainNetBIOS\$ClusterName$" -ForegroundColor White
Write-Host "  Permission:     Create Computer Objects" -ForegroundColor White
Write-Host "  Target OU:      $ComputerOU" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Re-run cluster validation (optional):" -ForegroundColor White
Write-Host "     Test-Cluster -Node SQLNODE01,SQLNODE02" -ForegroundColor White
Write-Host ""
Write-Host "  2. Continue with SQL FCI installation:" -ForegroundColor White
Write-Host "     .\install\07-InstallFCI.ps1 -Phase CreateFCI" -ForegroundColor White
Write-Host ""
