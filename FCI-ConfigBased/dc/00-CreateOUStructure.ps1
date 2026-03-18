<#
.SYNOPSIS
    Creates Active Directory OU structure for SQL FCI environment.

.DESCRIPTION
    Creates the following OU hierarchy (if not exists):

    corp.local (configured domain)
    └── Computers (OU)
        └── Servers (OU)
            └── SQL (OU) ← SQL FCI servers (LAB and PRODUCTION)

.NOTES
    Author: István Sáfár
    Date: 2025-12-19
    Prerequisites:
    - Run on Domain Controller
    - Domain Admin rights
    - ActiveDirectory PowerShell module
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Create AD OU Structure" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config
$DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
$ComputerOU = Get-ConfigValue -Config $Config -Section "General" -Key "ComputerOU"

Write-Host "[CONFIG] Domain: $DomainName" -ForegroundColor Green
Write-Host "[CONFIG] Target OU: $ComputerOU" -ForegroundColor Green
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
# Parse OU structure from ComputerOU path
# ============================================================================
Write-Host "[INFO] Parsing OU structure..." -ForegroundColor Cyan
Write-Host ""

# Example: OU=Servers,OU=Computers,DC=corp,DC=local
# We need to create OUs from bottom-up: Computers -> Servers

$ouComponents = $ComputerOU -split ',' | Where-Object { $_ -like 'OU=*' }
$dcComponents = $ComputerOU -split ',' | Where-Object { $_ -like 'DC=*' }

$domainDN = $dcComponents -join ','
Write-Host "[INFO] Domain DN: $domainDN" -ForegroundColor Cyan

# Reverse OU components (bottom-up creation)
[array]::Reverse($ouComponents)

Write-Host "[INFO] OU hierarchy (bottom-up):" -ForegroundColor Cyan
$ouComponents | ForEach-Object { Write-Host "  - $_" -ForegroundColor Gray }
Write-Host ""

# ============================================================================
# Create OUs (bottom-up)
# ============================================================================
Write-Host "[STEP 1] Creating OU structure..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$currentPath = $domainDN

foreach ($ouComponent in $ouComponents) {
    $ouName = $ouComponent -replace '^OU=', ''
    $ouPath = "$ouComponent,$currentPath"

    try {
        # Check if OU exists
        $existingOU = Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction Stop
        Write-Host "[OK] OU already exists: $ouName" -ForegroundColor Yellow
        Write-Host "     Path: $ouPath" -ForegroundColor Gray
    } catch {
        # OU doesn't exist, create it
        Write-Host "[INFO] Creating OU: $ouName" -ForegroundColor Cyan
        Write-Host "       Path: $ouPath" -ForegroundColor Gray

        try {
            New-ADOrganizationalUnit -Name $ouName -Path $currentPath -ErrorAction Stop
            Write-Host "[OK] OU created successfully: $ouName" -ForegroundColor Green
        } catch {
            Write-Host "[ERROR] Failed to create OU: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    # Move to next level
    $currentPath = $ouPath
    Write-Host ""
}

# ============================================================================
# Verification
# ============================================================================
Write-Host "[STEP 2] Verification" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $finalOU = Get-ADOrganizationalUnit -Identity $ComputerOU -ErrorAction Stop
    Write-Host "[OK] Target OU exists and is ready:" -ForegroundColor Green
    Write-Host "     Name: $($finalOU.Name)" -ForegroundColor White
    Write-Host "     DistinguishedName: $($finalOU.DistinguishedName)" -ForegroundColor White
} catch {
    Write-Host "[ERROR] Target OU verification failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  OU Structure Created Successfully!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Computer objects will be created in:" -ForegroundColor Cyan
Write-Host "  $ComputerOU" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEP] Create AD accounts:" -ForegroundColor Yellow
Write-Host "  .\dc\01-CreateADAccounts.ps1" -ForegroundColor White
Write-Host ""
