<#
.SYNOPSIS
    Creates Active Directory accounts for SQL Server FCI.

.DESCRIPTION
    Interactively creates and configures AD objects required for SQL FCI:
    - Computer Accounts (CNO, VCO) for Cluster and FCI
    - Service Accounts (gMSA or Standard) for SQL Server services
    - Security Groups for SQL administration

    Script asks user what to create at startup.

.EXAMPLE
    .\01-CreateADAccounts.ps1
    Interactively asks what to create

.NOTES
    Author: István Sáfár
    Date: 2025-11-02
    Prerequisites:
    - Run on Domain Controller
    - Domain Admin rights
    - ActiveDirectory PowerShell module
#>

$ErrorActionPreference = "Stop"

# ============================================================================
# INTERACTIVE MENU: Ask user what to create
# ============================================================================

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL FCI Active Directory Account Creation" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "What would you like to create?" -ForegroundColor Yellow
Write-Host ""

$response = Read-Host "Create Computer Accounts (CNO, VCO)? [Y/n]"
$CreateComputer = ($response -eq '' -or $response -eq 'Y' -or $response -eq 'y')

$response = Read-Host "Create Service Account (gMSA or Standard)? [Y/n]"
$CreateServiceAccount = ($response -eq '' -or $response -eq 'Y' -or $response -eq 'y')

$response = Read-Host "Create SQL Admin Group? [Y/n]"
$CreateGroup = ($response -eq '' -or $response -eq 'Y' -or $response -eq 'y')

Write-Host ""
Write-Host "[INFO] Actions selected:" -ForegroundColor Cyan
Write-Host "  Computer Accounts:  $CreateComputer" -ForegroundColor $(if ($CreateComputer) { "Green" } else { "Gray" })
Write-Host "  Service Account:    $CreateServiceAccount" -ForegroundColor $(if ($CreateServiceAccount) { "Green" } else { "Gray" })
Write-Host "  Admin Group:        $CreateGroup" -ForegroundColor $(if ($CreateGroup) { "Green" } else { "Gray" })
Write-Host ""

# Verify at least one option selected
if (-not $CreateComputer -and -not $CreateServiceAccount -and -not $CreateGroup) {
    Write-Host "[ERROR] No actions selected. Exiting." -ForegroundColor Red
    exit 0
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
Import-Module ActiveDirectory

# Read config - uses ROOT config.ini (DC scripts should use common settings)
Write-Host "[INFO] Reading root config..." -ForegroundColor Cyan
$Config = Get-Config

$DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"
$ComputerOU = Get-ConfigValue -Config $Config -Section "General" -Key "ComputerOU" -Default $null

function ConvertTo-DomainDN {
    param([string]$Fqdn)
    return (($Fqdn -split '\.') | ForEach-Object { "DC=$_" }) -join ','
}

$DomainDN = ConvertTo-DomainDN -Fqdn $DomainName
$DefaultComputerPath = "CN=Computers,$DomainDN"

if ($ComputerOU) {
    try {
        $null = Get-ADOrganizationalUnit -Identity $ComputerOU -ErrorAction Stop
    } catch {
        Write-Host "[WARNING] ComputerOU not found: $ComputerOU" -ForegroundColor Yellow
        Write-Host "[INFO] Falling back to default container: $DefaultComputerPath" -ForegroundColor Cyan
        $ComputerOU = $null
    }
}

# ============================================================================
# COMPUTER ACCOUNTS SECTION
# ============================================================================
if ($CreateComputer) {

$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
$FCIName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$InstallerUser = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "SQLAdminGroup" -Default "$DomainNetBIOS\Administrator"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Creating Computer Accounts (CNO, VCO)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[INFO] Configuration:" -ForegroundColor Cyan
Write-Host "  Cluster Name (CNO): $ClusterName" -ForegroundColor White
Write-Host "  FCI Name (VCO):     $FCIName" -ForegroundColor White
Write-Host "  Domain:             $DomainName" -ForegroundColor White
Write-Host "  NetBIOS:            $DomainNetBIOS" -ForegroundColor White
Write-Host "  Installer:          $InstallerUser" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Create Cluster Name Object (CNO)
# ============================================================================
Write-Host "[STEP 1] Creating Cluster Name Object (CNO): $ClusterName" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if CNO already exists
    $existingCNO = $null
    try {
        $existingCNO = Get-ADComputer -Identity $ClusterName -ErrorAction Stop
        Write-Host "[INFO] CNO already exists: $ClusterName" -ForegroundColor Yellow
        Write-Host "[INFO] Distinguished Name: $($existingCNO.DistinguishedName)" -ForegroundColor Cyan
    } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
        # Object doesn't exist - this is expected, create it
        Write-Host "[INFO] CNO does not exist, creating new..." -ForegroundColor Cyan

        # Create CNO using New-ADComputer (2012 R2 compatible)
        $params = @{
            Name = $ClusterName
            SamAccountName = "$ClusterName$"
            Enabled = $false
            Description = "SQL FCI Cluster Name Object (CNO)"
        }

        if ($ComputerOU) {
            $params.Path = $ComputerOU
            Write-Host "[INFO] Creating CNO in OU: $ComputerOU" -ForegroundColor Cyan
        } else {
            $params.Path = $DefaultComputerPath
            Write-Host "[INFO] Creating CNO in default location: $DefaultComputerPath" -ForegroundColor Cyan
        }

        New-ADComputer @params -ErrorAction Stop

        Write-Host "[OK] CNO created successfully: $ClusterName" -ForegroundColor Green

        $existingCNO = Get-ADComputer -Identity $ClusterName -ErrorAction Stop
    }

} catch {
    Write-Host "[ERROR] Failed to create CNO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[ERROR] Error type: $($_.Exception.GetType().FullName)" -ForegroundColor Red
    exit 1
}

$CNO_DN = $existingCNO.DistinguishedName
Write-Host "[INFO] CNO DN: $CNO_DN" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 2: Grant Installer Full Control over CNO
# ============================================================================
Write-Host "[STEP 2] Granting Full Control to Installer: $InstallerUser" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $acl = Get-Acl "AD:$CNO_DN"
    $user = New-Object System.Security.Principal.NTAccount($InstallerUser)
    $identity = $user.Translate([System.Security.Principal.SecurityIdentifier])

    $rule = New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $identity,
        [System.DirectoryServices.ActiveDirectoryRights]::GenericAll,
        [System.Security.AccessControl.AccessControlType]::Allow
    )

    $acl.AddAccessRule($rule)
    Set-Acl -Path "AD:$CNO_DN" -AclObject $acl

    Write-Host "[OK] Permissions granted to installer" -ForegroundColor Green
} catch {
    Write-Host "[WARNING] Could not grant permissions: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 3: Create SQL FCI Virtual Computer Object (VCO)
# ============================================================================
Write-Host "[STEP 3] Creating SQL FCI Virtual Computer Object (VCO): $FCIName" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if VCO already exists
    $existingVCO = $null
    try {
        $existingVCO = Get-ADComputer -Identity $FCIName -ErrorAction Stop
        Write-Host "[INFO] VCO already exists: $FCIName" -ForegroundColor Yellow
        Write-Host "[INFO] Distinguished Name: $($existingVCO.DistinguishedName)" -ForegroundColor Cyan
    } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
        # Object doesn't exist - this is expected, create it
        Write-Host "[INFO] VCO does not exist, creating new..." -ForegroundColor Cyan

        # Create VCO using New-ADComputer (2012 R2 compatible)
        $params = @{
            Name = $FCIName
            SamAccountName = "$FCIName$"
            Enabled = $false
            Description = "SQL FCI Virtual Computer Object (VCO)"
        }

        if ($ComputerOU) {
            $params.Path = $ComputerOU
            Write-Host "[INFO] Creating VCO in OU: $ComputerOU" -ForegroundColor Cyan
        } else {
            $params.Path = $DefaultComputerPath
            Write-Host "[INFO] Creating VCO in default location: $DefaultComputerPath" -ForegroundColor Cyan
        }

        New-ADComputer @params -ErrorAction Stop

        Write-Host "[OK] VCO created successfully: $FCIName" -ForegroundColor Green

        $existingVCO = Get-ADComputer -Identity $FCIName -ErrorAction Stop
    }

} catch {
    Write-Host "[ERROR] Failed to create VCO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "[ERROR] Error type: $($_.Exception.GetType().FullName)" -ForegroundColor Red
    exit 1
}

$VCO_DN = $existingVCO.DistinguishedName
Write-Host "[INFO] VCO DN: $VCO_DN" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 4: Grant CNO Full Control over VCO
# ============================================================================
Write-Host "[STEP 4] Granting CNO Full Control over VCO" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $acl = Get-Acl "AD:$VCO_DN"

    # CNO computer account name is: DOMAIN\ClusterName$ (with $ at the end)
    $cno_user = New-Object System.Security.Principal.NTAccount("$DomainNetBIOS\$ClusterName$")
    $cno_identity = $cno_user.Translate([System.Security.Principal.SecurityIdentifier])

    $cno_rule = New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
        $cno_identity,
        [System.DirectoryServices.ActiveDirectoryRights]::GenericAll,
        [System.Security.AccessControl.AccessControlType]::Allow
    )

    $acl.AddAccessRule($cno_rule)
    Set-Acl -Path "AD:$VCO_DN" -AclObject $acl

    Write-Host "[OK] Permissions granted (CNO → VCO)" -ForegroundColor Green
} catch {
    Write-Host "[WARNING] Could not grant CNO permissions: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "[INFO] This is expected if CNO hasn't been activated by cluster creation yet" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# Computer Accounts Summary
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Computer Accounts Created!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[CREATED COMPUTER ACCOUNTS]:" -ForegroundColor Green
Write-Host "  1. CNO (Cluster):     $ClusterName (disabled)" -ForegroundColor White
Write-Host "     Purpose:           Windows Failover Cluster" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. VCO (SQL FCI):     $FCIName (enabled)" -ForegroundColor White
Write-Host "     Purpose:           SQL Server FCI instance" -ForegroundColor Gray
Write-Host "     Client connects:   $FCIName.$DomainName" -ForegroundColor Gray
Write-Host ""
Write-Host "[PERMISSIONS]:" -ForegroundColor Green
Write-Host "  - Installer has Full Control over CNO" -ForegroundColor White
Write-Host "  - CNO has Full Control over VCO" -ForegroundColor White
Write-Host ""

} # End of CreateComputer block

# ============================================================================
# SERVICE ACCOUNT SECTION
# ============================================================================
if ($CreateServiceAccount) {

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Creating SQL Service Account" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Get service account configuration
$AccountType = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "AccountType" -Default "Standard"

if ($AccountType -eq "gMSA") {
    # ========================================================================
    # gMSA Creation
    # ========================================================================
    Write-Host "[INFO] Account Type: Group Managed Service Account (gMSA)" -ForegroundColor Cyan
    Write-Host ""

    $gMSAName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSAName"
    # gMSA DNSHostName should be the service account's own DNS name, not the FCI name
    $gMSADNSHostName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSADNSHostName" -Default "$gMSAName.$DomainName"
    $CreateKDSRootKey = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "CreateKDSRootKey" -Default "True"
    $gMSARetrievalHostsStr = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSARetrievalHosts"

    # Computer accounts in AD end with $ - add it if not present
    $gMSARetrievalHosts = ($gMSARetrievalHostsStr -split ',') | ForEach-Object {
        $hostname = $_.Trim()
        if ($hostname -notlike '*$') { "$hostname$" } else { $hostname }
    }

    Write-Host "[CONFIG] gMSA Configuration:" -ForegroundColor Cyan
    Write-Host "  Account Name:     $gMSAName" -ForegroundColor White
    Write-Host "  DNS Host Name:    $gMSADNSHostName" -ForegroundColor White
    Write-Host "  Retrieval Hosts:  $gMSARetrievalHostsStr" -ForegroundColor White
    Write-Host ""

    # Validate that computer accounts exist in AD
    Write-Host "[INFO] Validating computer accounts in AD..." -ForegroundColor Cyan
    $validatedHosts = @()
    $missingHosts = @()

    foreach ($hostname in $gMSARetrievalHosts) {
        try {
            $computer = Get-ADComputer -Identity $hostname -ErrorAction Stop
            Write-Host "  [OK] Found: $hostname" -ForegroundColor Green
            $validatedHosts += $computer
        } catch {
            Write-Host "  [ERROR] Not found: $hostname" -ForegroundColor Red
            $missingHosts += $hostname
        }
    }

    if ($missingHosts.Count -gt 0) {
        Write-Host ""
        Write-Host "[ERROR] Cannot create gMSA - Computer accounts not found in AD:" -ForegroundColor Red
        $missingHosts | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
        Write-Host ""
        Write-Host "[SOLUTION]:" -ForegroundColor Yellow
        Write-Host "  1. Verify that SQLNODE1 and SQLNODE2 are joined to the domain" -ForegroundColor White
        Write-Host "  2. Run: Get-ADComputer -Filter 'Name -like ""SQLNODE*""' to check" -ForegroundColor White
        Write-Host "  3. Computer accounts should appear as: SQLNODE1, SQLNODE2 (without $)" -ForegroundColor White
        Write-Host ""
        exit 1
    }

    Write-Host "[OK] All computer accounts validated" -ForegroundColor Green
    Write-Host ""

    # STEP 1: Create KDS Root Key (if needed)
    if ($CreateKDSRootKey -eq "True" -or $CreateKDSRootKey -eq $true) {
        Write-Host "[STEP 1] Creating KDS Root Key (required for gMSA)..." -ForegroundColor Green
        try {
            # Check if KDS Root Key already exists
            $kdsRootKey = Get-KdsRootKey -ErrorAction SilentlyContinue
            if ($kdsRootKey) {
                Write-Host "[INFO] KDS Root Key already exists" -ForegroundColor Yellow

                # Check if key is effective (usable)
                $effectiveTime = $kdsRootKey.EffectiveTime
                if ($effectiveTime -gt (Get-Date)) {
                    Write-Host "[WARNING] KDS Root Key not yet effective (created too recently)" -ForegroundColor Yellow
                    Write-Host "[INFO] Effective time: $effectiveTime" -ForegroundColor Cyan
                    Write-Host "[INFO] Removing and recreating with backdated effective time..." -ForegroundColor Cyan

                    # Remove existing key
                    $kdsRootKey | Remove-KdsRootKey -Confirm:$false -ErrorAction SilentlyContinue

                    # Create backdated key (lab/test only - immediately usable)
                    Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10)) | Out-Null
                    Write-Host "[OK] KDS Root Key recreated with backdated effective time" -ForegroundColor Green
                } else {
                    Write-Host "[OK] KDS Root Key is effective and ready to use" -ForegroundColor Green
                }
            } else {
                # Create KDS Root Key with backdated effective time (lab/test)
                # Production: wait 10 hours OR use -EffectiveTime ((Get-Date).AddHours(-10))
                Write-Host "[INFO] Creating new KDS Root Key (backdated for immediate use)..." -ForegroundColor Cyan
                Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10)) | Out-Null
                Write-Host "[OK] KDS Root Key created successfully" -ForegroundColor Green
            }
        } catch {
            Write-Host "[ERROR] Failed to create KDS Root Key: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
        Write-Host ""
    }

    # STEP 2: Create gMSA
    Write-Host "[STEP 2] Creating gMSA: $gMSAName" -ForegroundColor Green
    try {
        # Check if gMSA already exists
        $existinggMSA = $null
        try {
            $existinggMSA = Get-ADServiceAccount -Identity $gMSAName -ErrorAction Stop
            Write-Host "[INFO] gMSA already exists: $gMSAName" -ForegroundColor Yellow
        } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
            # Create gMSA
            Write-Host "[INFO] Creating new gMSA..." -ForegroundColor Cyan

            # Debug output
            Write-Host "[DEBUG] Parameters:" -ForegroundColor Cyan
            Write-Host "  Name:            $gMSAName" -ForegroundColor Gray
            Write-Host "  DNSHostName:     $gMSADNSHostName" -ForegroundColor Gray
            Write-Host "  Principals:      $($validatedHosts.Count) computer(s)" -ForegroundColor Gray
            foreach ($computer in $validatedHosts) {
                Write-Host "    - $($computer.Name) (DN: $($computer.DistinguishedName))" -ForegroundColor Gray
            }

            $params = @{
                Name = $gMSAName
                DNSHostName = $gMSADNSHostName
                PrincipalsAllowedToRetrieveManagedPassword = $validatedHosts
                Description = "SQL Server FCI Service Account (gMSA)"
            }

            try {
                New-ADServiceAccount @params -ErrorAction Stop
                Write-Host "[OK] gMSA created successfully: $gMSAName$" -ForegroundColor Green
            } catch {
                Write-Host "[ERROR] New-ADServiceAccount failed: $($_.Exception.Message)" -ForegroundColor Red
                Write-Host "[DEBUG] Full error:" -ForegroundColor Yellow
                Write-Host $_.Exception.GetType().FullName -ForegroundColor Gray
                Write-Host $_.Exception -ForegroundColor Gray

                # Try with corrected DNSHostName (workaround)
                Write-Host ""
                Write-Host "[INFO] Retrying with auto-generated DNSHostName..." -ForegroundColor Yellow

                # Use service account's own DNS name, not FCI name
                $correctedDNSHostName = "$gMSAName.$DomainName"
                Write-Host "[INFO] Using DNSHostName: $correctedDNSHostName" -ForegroundColor Cyan

                $paramsSimple = @{
                    Name = $gMSAName
                    DNSHostName = $correctedDNSHostName
                    PrincipalsAllowedToRetrieveManagedPassword = $validatedHosts
                    Description = "SQL Server FCI Service Account (gMSA)"
                }

                New-ADServiceAccount @paramsSimple -ErrorAction Stop
                Write-Host "[OK] gMSA created successfully: $gMSAName$" -ForegroundColor Green
            }

            $existinggMSA = Get-ADServiceAccount -Identity $gMSAName -ErrorAction Stop
        }
    } catch {
        Write-Host "[ERROR] Failed to create gMSA: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[DEBUG] Error details:" -ForegroundColor Yellow
        Write-Host "  Type: $($_.Exception.GetType().FullName)" -ForegroundColor Gray
        Write-Host "  Inner: $($_.Exception.InnerException.Message)" -ForegroundColor Gray
        exit 1
    }
    Write-Host ""

    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  gMSA Created Successfully!" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[gMSA ACCOUNT]:" -ForegroundColor Green
    Write-Host "  Name:              $gMSAName$" -ForegroundColor White
    Write-Host "  Full Name:         $DomainNetBIOS\$gMSAName$" -ForegroundColor White
    Write-Host "  DNS Host Name:     $gMSADNSHostName" -ForegroundColor White
    Write-Host "  Retrieval Hosts:   $gMSARetrievalHostsStr" -ForegroundColor White
    Write-Host ""
    Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
    Write-Host "  - Use account name: $DomainNetBIOS\$gMSAName$ (with $ at end!)" -ForegroundColor White
    Write-Host "  - No password needed (auto-managed by AD)" -ForegroundColor White
    Write-Host "  - Install SQL Server as: $DomainNetBIOS\$gMSAName$" -ForegroundColor White
    Write-Host ""

} else {
    # ========================================================================
    # Standard Account Creation
    # ========================================================================
    Write-Host "[INFO] Account Type: Standard Domain Account" -ForegroundColor Cyan
    Write-Host ""

    $StandardAccountName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountName"
    $StandardAccountPassword = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountPassword"
    $PasswordNeverExpires = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "PasswordNeverExpires" -Default "True"
    $AccountDescription = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "AccountDescription" -Default "SQL Server FCI Service Account"

    Write-Host "[CONFIG] Standard Account Configuration:" -ForegroundColor Cyan
    Write-Host "  Account Name:           $StandardAccountName" -ForegroundColor White
    Write-Host "  Password Never Expires: $PasswordNeverExpires" -ForegroundColor White
    Write-Host ""

    # Create Standard Account
    Write-Host "[STEP 1] Creating Standard Domain Account: $StandardAccountName" -ForegroundColor Green
    try {
        # Check if account already exists
        $existingUser = $null
        try {
            $existingUser = Get-ADUser -Identity $StandardAccountName -ErrorAction Stop
            Write-Host "[INFO] Account already exists: $StandardAccountName" -ForegroundColor Yellow
        } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
            # Create user
            Write-Host "[INFO] Creating new account..." -ForegroundColor Cyan

            $SecurePassword = ConvertTo-SecureString $StandardAccountPassword -AsPlainText -Force

            $params = @{
                Name = $StandardAccountName
                SamAccountName = $StandardAccountName
                UserPrincipalName = "$StandardAccountName@$DomainName"
                AccountPassword = $SecurePassword
                Enabled = $true
                PasswordNeverExpires = ($PasswordNeverExpires -eq "True" -or $PasswordNeverExpires -eq $true)
                Description = $AccountDescription
            }

            New-ADUser @params -ErrorAction Stop
            Write-Host "[OK] Account created successfully: $StandardAccountName" -ForegroundColor Green

            $existingUser = Get-ADUser -Identity $StandardAccountName -ErrorAction Stop
        }
    } catch {
        Write-Host "[ERROR] Failed to create account: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
    Write-Host ""

    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  Standard Account Created Successfully!" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[STANDARD ACCOUNT]:" -ForegroundColor Green
    Write-Host "  Name:                   $StandardAccountName" -ForegroundColor White
    Write-Host "  Full Name:              $DomainNetBIOS\$StandardAccountName" -ForegroundColor White
    Write-Host "  Password Never Expires: $PasswordNeverExpires" -ForegroundColor White
    Write-Host ""
    Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
    Write-Host "  - Use account name: $DomainNetBIOS\$StandardAccountName" -ForegroundColor White
    Write-Host "  - Password: (configured in config.ini)" -ForegroundColor White
    Write-Host "  - Install SQL Server as: $DomainNetBIOS\$StandardAccountName" -ForegroundColor White
    Write-Host ""
}

} # End of CreateServiceAccount block

# ============================================================================
# SECURITY GROUP SECTION
# ============================================================================
if ($CreateGroup) {

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Creating SQL Admin Security Group" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$SQLAdminGroup = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "SQLAdminGroup" -Default "SQLAdmins"

# Extract just the group name (remove domain prefix if present)
if ($SQLAdminGroup -like "*\*") {
    $GroupName = $SQLAdminGroup.Split('\')[1]
} else {
    $GroupName = $SQLAdminGroup
}

Write-Host "[CONFIG] Group Configuration:" -ForegroundColor Cyan
Write-Host "  Group Name: $GroupName" -ForegroundColor White
Write-Host ""

# Create Security Group
Write-Host "[STEP 1] Creating Security Group: $GroupName" -ForegroundColor Green
try {
    # Check if group already exists
    $existingGroup = $null
    try {
        $existingGroup = Get-ADGroup -Identity $GroupName -ErrorAction Stop
        Write-Host "[INFO] Group already exists: $GroupName" -ForegroundColor Yellow
    } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
        # Create group
        Write-Host "[INFO] Creating new group..." -ForegroundColor Cyan

        $params = @{
            Name = $GroupName
            SamAccountName = $GroupName
            GroupCategory = "Security"
            GroupScope = "Global"
            Description = "SQL Server Administrators Group for FCI"
        }

        New-ADGroup @params -ErrorAction Stop
        Write-Host "[OK] Group created successfully: $GroupName" -ForegroundColor Green

        $existingGroup = Get-ADGroup -Identity $GroupName -ErrorAction Stop
    }
} catch {
    # Check if error is "already exists" (name collision with user or built-in account)
    if ($_.Exception.Message -like "*already exists*" -or $_.Exception.Message -like "*specified account already exists*") {
        Write-Host "[WARNING] Cannot create group '$GroupName' - name already in use (may be a user or built-in account)" -ForegroundColor Yellow
        Write-Host "[INFO] Skipping group creation - use a different group name in config.ini" -ForegroundColor Cyan
        Write-Host "[RECOMMENDATION] Set SQLAdminGroup=SQLAdmins in config.ini" -ForegroundColor Cyan
    } else {
        Write-Host "[ERROR] Failed to create group: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}
Write-Host ""

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Security Group Created Successfully!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[SECURITY GROUP]:" -ForegroundColor Green
Write-Host "  Name:      $GroupName" -ForegroundColor White
Write-Host "  Full Name: $DomainNetBIOS\$GroupName" -ForegroundColor White
Write-Host "  Type:      Security (Global)" -ForegroundColor White
Write-Host ""

# Add Administrator to SQLAdmins group
Write-Host "[STEP 2] Adding Administrator to $GroupName group" -ForegroundColor Green
try {
    # Check if Administrator is already a member
    $groupMembers = Get-ADGroupMember -Identity $GroupName -ErrorAction Stop
    $adminIsMember = $groupMembers | Where-Object { $_.SamAccountName -eq "Administrator" }

    if ($adminIsMember) {
        Write-Host "[INFO] Administrator is already a member of $GroupName" -ForegroundColor Yellow
    } else {
        Write-Host "[INFO] Adding Administrator to $GroupName..." -ForegroundColor Cyan
        Add-ADGroupMember -Identity $GroupName -Members "Administrator" -ErrorAction Stop
        Write-Host "[OK] Administrator added to $GroupName successfully" -ForegroundColor Green
    }
} catch {
    Write-Host "[WARNING] Could not add Administrator to group: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "[INFO] You can add members manually later:" -ForegroundColor Cyan
    Write-Host "  Add-ADGroupMember -Identity $GroupName -Members 'Administrator'" -ForegroundColor White
}
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Add additional users to this group for SQL sysadmin access" -ForegroundColor White
Write-Host "  2. Use this group during SQL FCI installation" -ForegroundColor White
Write-Host ""

} # End of CreateGroup block

# ============================================================================
# STEP 4: SPN Configuration Reminder (for Kerberos Authentication)
# ============================================================================
if ($CreateServiceAccount) {
    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "  SPN Configuration Reminder" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""

    Write-Host "[INFO] SPNs (Service Principal Names) are required for Kerberos authentication" -ForegroundColor Cyan
    Write-Host "[INFO] SPNs must be registered AFTER SQL Server FCI installation" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[NEXT STEP] After SQL FCI installation, run:" -ForegroundColor Yellow
    Write-Host "  .\\dc\\05-RegisterSPNs.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "This script provides two options:" -ForegroundColor Cyan
    Write-Host "  1. Manual SPN registration (most secure, recommended)" -ForegroundColor White
    Write-Host "  2. Automatic SPN registration (SQL auto-manages SPNs)" -ForegroundColor White
    Write-Host ""
}

# ============================================================================
# FINAL SUMMARY
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Active Directory Setup Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[SUMMARY]:" -ForegroundColor Green
if ($CreateComputer) {
    Write-Host "  [X] Computer Accounts created (CNO, VCO)" -ForegroundColor Green
}
if ($CreateServiceAccount) {
    Write-Host "  [X] Service Account created ($AccountType)" -ForegroundColor Green
}
if ($CreateGroup) {
    Write-Host "  [X] Admin Group created" -ForegroundColor Green
}
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "Automated (recommended):" -ForegroundColor Cyan
Write-Host "  .\Run-NextStep.ps1" -ForegroundColor White
Write-Host ""
Write-Host "Manual:" -ForegroundColor Cyan
Write-Host "  1. Prepare SQL media: .\dc\02-PrepareSQLMedia.ps1" -ForegroundColor White
Write-Host "  2. Create witness share: .\dc\03-CreateWitnessShare.ps1" -ForegroundColor White
Write-Host "  3. Configure SQL nodes (see install\README.md)" -ForegroundColor White
if ($CreateServiceAccount) {
    Write-Host "  4. Register SPNs (after FCI install): .\dc\05-RegisterSPNs.ps1" -ForegroundColor Yellow
}
Write-Host ""
