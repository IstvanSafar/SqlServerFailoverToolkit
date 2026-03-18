<#
.SYNOPSIS
    Registers Service Principal Names (SPNs) for SQL Server FCI Kerberos authentication.

.DESCRIPTION
    Registers SPNs for the SQL Server FCI to enable Kerberos authentication.

    Run this script AFTER SQL Server FCI installation is complete.

    Two options available:
    - Manual SPN registration (most secure, recommended for production)
    - Grant AD permissions for automatic SPN registration

.NOTES
    Author: István Sáfár
    Date: 2025-11-04
    Prerequisites:
    - SQL Server FCI installed (07-InstallFCI.ps1)
    - Run on Domain Controller or domain-joined machine
    - Run as Domain Administrator
    - Active Directory PowerShell module installed

.EXAMPLE
    .\05-RegisterSPNs.ps1
    Interactive mode - registers SPNs for new FCI only

.EXAMPLE
    .\05-RegisterSPNs.ps1 -AutoRegister
    Grant AD permissions for automatic SPN registration

.EXAMPLE
    .\05-RegisterSPNs.ps1 -OldFCIName "SQLFCI01"
    CUTOVER MODE - registers SPNs for BOTH old and new FCI names
    Use this BEFORE DNS switch to ensure Kerberos works immediately after cutover
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [switch]$AutoRegister,

    [Parameter(Mandatory=$false)]
    [string]$OldFCIName = $null
)

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI - SPN Registration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[INFO] SPNs are required for Kerberos authentication" -ForegroundColor Cyan
Write-Host "[INFO] Without SPNs, SQL Server will use NTLM (slower, less secure)" -ForegroundColor Yellow
Write-Host ""

# Read configuration
$Config = Get-Config

$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"
$DomainFQDN = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
$FCIName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$FCIPort = Get-ConfigValue -Config $Config -Section "FCI" -Key "Port" -Default "1433"
$AccountType = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "AccountType" -Default "Standard"

# Determine service account name
if ($AccountType -eq "gMSA") {
    $gMSAName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSAName"
    $ServiceAccountName = "$DomainNetBIOS\$gMSAName$"
    $ServiceAccountIdentity = $gMSAName
} else {
    $StandardAccountName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountName"
    $ServiceAccountName = "$DomainNetBIOS\$StandardAccountName"
    $ServiceAccountIdentity = $StandardAccountName
}

Write-Host "[CONFIG] Configuration:" -ForegroundColor Cyan
Write-Host "  FCI Name:          $FCIName" -ForegroundColor White
Write-Host "  FCI FQDN:          $FCIName.$DomainFQDN" -ForegroundColor White
Write-Host "  SQL Port:          $FCIPort" -ForegroundColor White
Write-Host "  Service Account:   $ServiceAccountName" -ForegroundColor White
Write-Host "  Account Type:      $AccountType" -ForegroundColor White

if ($OldFCIName) {
    Write-Host ""
    Write-Host "[CUTOVER MODE] Old FCI name detected:" -ForegroundColor Yellow
    Write-Host "  Old FCI Name:      $OldFCIName" -ForegroundColor White
    Write-Host "  Old FCI FQDN:      $OldFCIName.$DomainFQDN" -ForegroundColor White
    Write-Host ""
    Write-Host "  SPNs will be registered for BOTH names:" -ForegroundColor Cyan
    Write-Host "  - New FCI: $FCIName (for testing)" -ForegroundColor White
    Write-Host "  - Old FCI: $OldFCIName (for client connections after DNS switch)" -ForegroundColor White
}

Write-Host ""

# ============================================================================
# STEP 1: Check current SPN registration
# ============================================================================
Write-Host "[STEP 1] Checking current SPN registration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $existingSPNs = setspn -L $ServiceAccountName 2>&1

    if ($LASTEXITCODE -eq 0) {
        Write-Host "[INFO] Current SPNs registered for ${ServiceAccountName}:" -ForegroundColor Cyan
        Write-Host $existingSPNs -ForegroundColor Gray
        Write-Host ""
    } else {
        Write-Host "[WARNING] Could not query SPNs for $ServiceAccountName" -ForegroundColor Yellow
        Write-Host "[INFO] Account may not exist or no SPNs registered yet" -ForegroundColor Cyan
        Write-Host ""
    }
} catch {
    Write-Host "[WARNING] Error querying SPNs: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 2: Choose SPN registration method
# ============================================================================
Write-Host "[STEP 2] Choose SPN Registration Method" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[OPTION 1] Manual SPN Registration (Recommended)" -ForegroundColor Yellow
Write-Host "  - Most secure (service account cannot modify AD)" -ForegroundColor White
Write-Host "  - SPNs registered once by Domain Admin" -ForegroundColor White
Write-Host "  - Recommended for production environments" -ForegroundColor White
Write-Host ""

Write-Host "[OPTION 2] Automatic SPN Registration" -ForegroundColor Yellow
Write-Host "  - SQL Server auto-manages SPNs" -ForegroundColor White
Write-Host "  - Service account granted AD write permission" -ForegroundColor White
Write-Host "  - Convenient but less secure" -ForegroundColor White
Write-Host ""

if ($AutoRegister) {
    $choice = "2"
    Write-Host "[INFO] Auto-register mode enabled (command-line switch)" -ForegroundColor Cyan
} else {
    $choice = Read-Host "Choose option [1/2] (default: 1)"
    if ([string]::IsNullOrWhiteSpace($choice)) {
        $choice = "1"
    }
}

Write-Host ""

# ============================================================================
# OPTION 1: Manual SPN Registration
# ============================================================================
if ($choice -eq "1") {
    Write-Host "[OPTION 1] Manual SPN Registration" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    # Build SPN list
    $SPNs = @(
        "MSSQLSvc/${FCIName}.${DomainFQDN}:${FCIPort}",
        "MSSQLSvc/${FCIName}.${DomainFQDN}",
        "MSSQLSvc/${FCIName}:${FCIPort}",
        "MSSQLSvc/${FCIName}"
    )

    # If OldFCIName specified, add SPNs for old name too (CUTOVER MODE)
    if ($OldFCIName) {
        Write-Host "[CUTOVER MODE] Adding SPNs for old FCI name: $OldFCIName" -ForegroundColor Yellow
        Write-Host ""

        $SPNs += @(
            "MSSQLSvc/${OldFCIName}.${DomainFQDN}:${FCIPort}",
            "MSSQLSvc/${OldFCIName}.${DomainFQDN}",
            "MSSQLSvc/${OldFCIName}:${FCIPort}",
            "MSSQLSvc/${OldFCIName}"
        )
    }

    Write-Host "[INFO] The following SPNs will be registered:" -ForegroundColor Cyan
    foreach ($spn in $SPNs) {
        Write-Host "  - $spn" -ForegroundColor White
    }
    Write-Host ""

    $confirm = Read-Host "Register these SPNs now? [Y/n]"

    if ($confirm -eq 'n' -or $confirm -eq 'N') {
        Write-Host ""
        Write-Host "[SKIPPED] SPN registration cancelled" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[INFO] You can register SPNs manually later with these commands:" -ForegroundColor Cyan
        foreach ($spn in $SPNs) {
            Write-Host "  setspn -A $spn $ServiceAccountName" -ForegroundColor Gray
        }
        Write-Host ""
        exit 0
    }

    Write-Host ""
    Write-Host "[INFO] Registering SPNs..." -ForegroundColor Cyan
    Write-Host ""

    $successCount = 0
    $failCount = 0

    foreach ($spn in $SPNs) {
        try {
            Write-Host "  Registering: $spn" -ForegroundColor White

            $result = setspn -A $spn $ServiceAccountName 2>&1

            if ($LASTEXITCODE -eq 0) {
                Write-Host "    [OK] Registered successfully" -ForegroundColor Green
                $successCount++
            } else {
                if ($result -like "*Duplicate SPN*") {
                    Write-Host "    [WARNING] SPN already exists (OK)" -ForegroundColor Yellow
                    $successCount++
                } else {
                    Write-Host "    [ERROR] Failed: $result" -ForegroundColor Red
                    $failCount++
                }
            }
        } catch {
            Write-Host "    [ERROR] Failed: $($_.Exception.Message)" -ForegroundColor Red
            $failCount++
        }
    }

    Write-Host ""
    Write-Host "[SUMMARY] SPN Registration:" -ForegroundColor Cyan
    Write-Host "  Successful: $successCount" -ForegroundColor Green
    Write-Host "  Failed:     $failCount" -ForegroundColor $(if ($failCount -gt 0) { "Red" } else { "Green" })
    Write-Host ""

    if ($failCount -eq 0) {
        Write-Host "[OK] All SPNs registered successfully!" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Some SPNs failed to register" -ForegroundColor Yellow
        Write-Host "[INFO] Check error messages above" -ForegroundColor Cyan
    }

    Write-Host ""
    Write-Host "[INFO] Verifying SPN registration..." -ForegroundColor Cyan
    setspn -L $ServiceAccountName
    Write-Host ""

# ============================================================================
# OPTION 2: Automatic SPN Registration (Grant AD Permissions)
# ============================================================================
} elseif ($choice -eq "2") {
    Write-Host "[OPTION 2] Automatic SPN Registration" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] This will grant the service account permission to write its own SPNs" -ForegroundColor Cyan
    Write-Host "[WARNING] This allows the service account to modify Active Directory" -ForegroundColor Yellow
    Write-Host ""

    $confirm = Read-Host "Grant AD permissions to $ServiceAccountName? [y/N]"

    if ($confirm -ne 'y' -and $confirm -ne 'Y') {
        Write-Host ""
        Write-Host "[CANCELLED] Automatic SPN registration cancelled" -ForegroundColor Yellow
        Write-Host "[INFO] Use Option 1 (manual registration) instead" -ForegroundColor Cyan
        Write-Host ""
        exit 0
    }

    Write-Host ""
    Write-Host "[INFO] Granting Write servicePrincipalName permission..." -ForegroundColor Cyan

    try {
        # Import Active Directory module
        Import-Module ActiveDirectory -ErrorAction Stop

        # Get service account AD object
        $svcAccount = Get-ADUser -Identity $ServiceAccountIdentity -ErrorAction Stop

        # Grant Write permission for servicePrincipalName attribute
        $acl = Get-Acl "AD:$($svcAccount.DistinguishedName)"
        $sid = [System.Security.Principal.SecurityIdentifier]$svcAccount.SID
        $identity = [System.Security.Principal.IdentityReference]$sid
        $adRights = [System.DirectoryServices.ActiveDirectoryRights]"WriteProperty"
        $type = [System.Security.AccessControl.AccessControlType]"Allow"
        $inheritanceType = [System.DirectoryServices.ActiveDirectorySecurityInheritance]"None"
        $propertyGuid = [guid]"f3a64788-5306-11d1-a9c5-0000f80367c1" # servicePrincipalName property GUID

        $ace = New-Object System.DirectoryServices.ActiveDirectoryAccessRule($identity, $adRights, $type, $propertyGuid, $inheritanceType)
        $acl.AddAccessRule($ace)
        Set-Acl -Path "AD:$($svcAccount.DistinguishedName)" -AclObject $acl

        Write-Host "[OK] Permission granted successfully!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[INFO] SQL Server will automatically register SPNs on next startup" -ForegroundColor Green
        Write-Host ""
        Write-Host "[NEXT STEP] Restart SQL Server to trigger SPN registration:" -ForegroundColor Yellow
        Write-Host "  Stop-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
        Write-Host "  Start-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
        Write-Host ""

    } catch {
        Write-Host "[ERROR] Failed to grant AD permissions: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host ""
        Write-Host "[FALLBACK] Use Option 1 (manual SPN registration) instead" -ForegroundColor Yellow
        Write-Host ""
        exit 1
    }

} else {
    Write-Host "[ERROR] Invalid option: $choice" -ForegroundColor Red
    Write-Host "[INFO] Please choose 1 or 2" -ForegroundColor Yellow
    exit 1
}

# ============================================================================
# STEP 3: Verify Kerberos Authentication
# ============================================================================
Write-Host "[STEP 3] Verify Kerberos Authentication (Optional)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Test Kerberos authentication:" -ForegroundColor Cyan
Write-Host "  1. Wait 5-10 minutes (Kerberos ticket cache refresh)" -ForegroundColor White
Write-Host "  2. From any cluster node, run:" -ForegroundColor White
Write-Host "     sqlcmd -S $FCIName -E -Q `"SELECT auth_scheme FROM sys.dm_exec_connections WHERE session_id = @@SPID`"" -ForegroundColor Gray
Write-Host ""
Write-Host "  Expected result: auth_scheme = KERBEROS" -ForegroundColor Green
Write-Host "  If NTLM appears: Wait longer or clear Kerberos cache (klist purge)" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  SPN Registration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if ($choice -eq "1") {
    Write-Host "[RESULT] SPNs registered manually" -ForegroundColor Green
    Write-Host "[STATUS] Kerberos authentication enabled" -ForegroundColor Green

    if ($OldFCIName) {
        Write-Host ""
        Write-Host "[CUTOVER READY] SPNs registered for:" -ForegroundColor Yellow
        Write-Host "  - New FCI: $FCIName (ready for testing)" -ForegroundColor Green
        Write-Host "  - Old FCI: $OldFCIName (ready for DNS switch)" -ForegroundColor Green
        Write-Host ""
        Write-Host "[NEXT STEP] When ready for cutover:" -ForegroundColor Cyan
        Write-Host "  Run: ..\dc\04-SwitchDNSRecord.ps1 -DNSName '$OldFCIName' -NewIPAddress <new-fci-ip>" -ForegroundColor White
    }
} else {
    Write-Host "[RESULT] Service account granted AD permissions" -ForegroundColor Green
    Write-Host "[STATUS] SQL Server will auto-register SPNs on next restart" -ForegroundColor Green
}

Write-Host ""
Write-Host "[IMPORTANT] Kerberos benefits:" -ForegroundColor Cyan
Write-Host "  - Faster authentication (mutual authentication)" -ForegroundColor White
Write-Host "  - Delegation support (linked servers, SSRS)" -ForegroundColor White
Write-Host "  - More secure (ticket-based, not password)" -ForegroundColor White
Write-Host ""

Write-Host "See also: f:\\FCI-ConfigBased\install\TROUBLESHOOTING.md" -ForegroundColor Cyan
Write-Host ""
