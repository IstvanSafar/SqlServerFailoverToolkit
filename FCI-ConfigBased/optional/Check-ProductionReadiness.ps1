<#
.SYNOPSIS
    Production environment readiness check for DNS cutover

.DESCRIPTION
    Validates PRODUCTION environment configuration before DNS cutover.
    Run this script 1-2 weeks before the planned cutover to identify issues.

.NOTES
    Author: István Sáfár
    Date: 2025-02-03
    Run on: Domain Controller or cluster node (with Domain Admin rights)
#>

$ErrorActionPreference = "Continue"  # Don't stop on errors, collect all issues

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  PRODUCTION Readiness Check - DNS Cutover" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CONFIGURATION (UPDATE THESE FOR PRODUCTION!)
# ============================================================================
Write-Host "[STEP 1] Configuration Validation" -ForegroundColor Yellow
Write-Host ""

$OLD_SQL_NAME = Read-Host "Enter OLD SQL DNS name (e.g., OLDSQLFCI)"
$NEW_FCI_NAME = Read-Host "Enter NEW FCI name (e.g., SQLCLUSTER01)"
$DOMAIN = Read-Host "Enter domain (e.g., corp.local)"

Write-Host ""

# ============================================================================
# CHECK 1: DNS Resolution
# ============================================================================
Write-Host "[CHECK 1] DNS Resolution" -ForegroundColor Yellow
Write-Host ""

try {
    $oldDNS = Resolve-DnsName -Name "$OLD_SQL_NAME.$DOMAIN" -Type A -ErrorAction Stop
    Write-Host "  [OK] OLD SQL DNS resolves: $OLD_SQL_NAME.$DOMAIN → $($oldDNS.IPAddress)" -ForegroundColor Green
    $OLD_SQL_IP = $oldDNS.IPAddress
} catch {
    Write-Host "  [ERROR] OLD SQL DNS failed: $($_.Exception.Message)" -ForegroundColor Red
    $OLD_SQL_IP = $null
}

try {
    $newDNS = Resolve-DnsName -Name "$NEW_FCI_NAME.$DOMAIN" -Type A -ErrorAction Stop
    Write-Host "  [OK] NEW FCI DNS resolves: $NEW_FCI_NAME.$DOMAIN → $($newDNS.IPAddress)" -ForegroundColor Green
    $NEW_FCI_IP = $newDNS.IPAddress
} catch {
    Write-Host "  [ERROR] NEW FCI DNS failed: $($_.Exception.Message)" -ForegroundColor Red
    $NEW_FCI_IP = $null
}

# Check DNS TTL
if ($OLD_SQL_IP) {
    $ttl = (Resolve-DnsName -Name "$OLD_SQL_NAME.$DOMAIN").TTL
    Write-Host ""
    Write-Host "  DNS TTL: $ttl seconds" -ForegroundColor White
    if ($ttl -gt 300) {
        Write-Host "  [WARNING] TTL is high ($ttl sec)! Reduce to 60 sec before cutover (T-2 days)" -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] TTL is low ($ttl sec) - good for fast propagation" -ForegroundColor Green
    }
}

Write-Host ""

# ============================================================================
# CHECK 2: SQL Server Connectivity
# ============================================================================
Write-Host "[CHECK 2] SQL Server Connectivity" -ForegroundColor Yellow
Write-Host ""

# Check OLD SQL
Write-Host "  Testing OLD SQL ($OLD_SQL_NAME)..." -ForegroundColor Cyan
try {
    $oldResult = Invoke-Sqlcmd -ServerInstance "$OLD_SQL_NAME.$DOMAIN" `
                                -Query "SELECT @@SERVERNAME AS ServerName, @@VERSION AS Version" `
                                -ConnectionTimeout 10 `
                                -TrustServerCertificate `
                                -ErrorAction Stop
    Write-Host "    [OK] Connected!" -ForegroundColor Green
    Write-Host "    Server: $($oldResult.ServerName)" -ForegroundColor White
    $versionLine = ($oldResult.Version -split "`n")[0]
    Write-Host "    Version: $versionLine" -ForegroundColor Gray
} catch {
    Write-Host "    [ERROR] Connection failed: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""

# Check NEW FCI
Write-Host "  Testing NEW FCI ($NEW_FCI_NAME)..." -ForegroundColor Cyan
try {
    $newResult = Invoke-Sqlcmd -ServerInstance "$NEW_FCI_NAME.$DOMAIN" `
                                -Query "SELECT @@SERVERNAME AS ServerName, @@VERSION AS Version" `
                                -ConnectionTimeout 10 `
                                -TrustServerCertificate `
                                -ErrorAction Stop
    Write-Host "    [OK] Connected!" -ForegroundColor Green
    Write-Host "    Server: $($newResult.ServerName)" -ForegroundColor White
    $versionLine = ($newResult.Version -split "`n")[0]
    Write-Host "    Version: $versionLine" -ForegroundColor Gray
} catch {
    Write-Host "    [ERROR] Connection failed: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# CHECK 3: Service Accounts
# ============================================================================
Write-Host "[CHECK 3] Service Accounts & SPNs" -ForegroundColor Yellow
Write-Host ""

Write-Host "  [MANUAL CHECK REQUIRED] Identify service accounts:" -ForegroundColor Cyan
Write-Host ""
Write-Host "  On OLD SQL server ($OLD_SQL_NAME), run:" -ForegroundColor White
Write-Host "    Get-Service MSSQLSERVER | Select-Object Name, StartName" -ForegroundColor Gray
Write-Host ""
Write-Host "  On NEW FCI ($NEW_FCI_NAME), run:" -ForegroundColor White
Write-Host "    Get-Service MSSQLSERVER | Select-Object Name, StartName" -ForegroundColor Gray
Write-Host ""

$oldServiceAccount = Read-Host "Enter OLD SQL service account (e.g., vinco\svc_sql or press Enter to skip)"
$newServiceAccount = Read-Host "Enter NEW FCI service account (e.g., vinco\sqlsvc or press Enter to skip)"

Write-Host ""

if ($oldServiceAccount) {
    Write-Host "  Checking SPNs for OLD SQL ($oldServiceAccount)..." -ForegroundColor Cyan
    $oldSPNs = & setspn -L $oldServiceAccount 2>&1
    if ($oldSPNs -match "MSSQLSvc") {
        $oldSPNs | Where-Object { $_ -match "MSSQLSvc" } | ForEach-Object {
            Write-Host "    $_" -ForegroundColor White
        }
    } else {
        Write-Host "    [INFO] No SQL SPNs found" -ForegroundColor Gray
    }
    Write-Host ""
}

if ($newServiceAccount) {
    Write-Host "  Checking SPNs for NEW FCI ($newServiceAccount)..." -ForegroundColor Cyan
    $newSPNs = & setspn -L $newServiceAccount 2>&1
    if ($newSPNs -match "MSSQLSvc") {
        $newSPNs | Where-Object { $_ -match "MSSQLSvc" } | ForEach-Object {
            Write-Host "    $_" -ForegroundColor White
        }
    } else {
        Write-Host "    [INFO] No SQL SPNs found" -ForegroundColor Gray
    }
    Write-Host ""
}

# Computer account check (for standalone SQL)
$oldComputerAccount = "$DOMAIN\$OLD_SQL_NAME$"
Write-Host "  Checking OLD SQL computer account ($oldComputerAccount)..." -ForegroundColor Cyan
$computerSPNs = & setspn -L $oldComputerAccount 2>&1
if ($computerSPNs -match "MSSQLSvc") {
    Write-Host "    [FOUND] SQL SPNs on computer account:" -ForegroundColor Yellow
    $computerSPNs | Where-Object { $_ -match "MSSQLSvc" } | ForEach-Object {
        Write-Host "    $_" -ForegroundColor Yellow
    }
    Write-Host "    [ACTION REQUIRED] These must be removed during cutover!" -ForegroundColor Red
} else {
    Write-Host "    [OK] No SQL SPNs on computer account" -ForegroundColor Green
}

Write-Host ""

# Duplicate check
Write-Host "  Checking for duplicate SPNs..." -ForegroundColor Cyan
$duplicates = & setspn -X 2>&1
if ($duplicates -match "found 0") {
    Write-Host "    [OK] No duplicate SPNs" -ForegroundColor Green
} else {
    Write-Host "    [WARNING] Duplicate SPNs detected!" -ForegroundColor Red
    $duplicates | ForEach-Object { Write-Host "    $_" -ForegroundColor Red }
}

Write-Host ""

# ============================================================================
# CHECK 4: Domain Controller
# ============================================================================
Write-Host "[CHECK 4] Domain Controller Access" -ForegroundColor Yellow
Write-Host ""

$isDC = (Get-WmiObject -Class Win32_ComputerSystem).DomainRole -ge 4
if ($isDC) {
    Write-Host "  [OK] Running on Domain Controller" -ForegroundColor Green
    Write-Host "  Computer: $env:COMPUTERNAME" -ForegroundColor White
} else {
    Write-Host "  [INFO] Not running on DC" -ForegroundColor Yellow
    Write-Host "  Computer: $env:COMPUTERNAME" -ForegroundColor White
    Write-Host ""
    Write-Host "  [RECOMMENDATION] Run this script on a Domain Controller for best results" -ForegroundColor Cyan
    Write-Host "  Or ensure you have Domain Admin rights for remote DNS management" -ForegroundColor Cyan
}

Write-Host ""

# Check DNS Server module
try {
    Import-Module DnsServer -ErrorAction Stop
    Write-Host "  [OK] DnsServer PowerShell module available" -ForegroundColor Green
} catch {
    Write-Host "  [WARNING] DnsServer module not available" -ForegroundColor Yellow
    Write-Host "  [INFO] Install with: Install-WindowsFeature RSAT-DNS-Server" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# CHECK 5: Permissions
# ============================================================================
Write-Host "[CHECK 5] Permissions Check" -ForegroundColor Yellow
Write-Host ""

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($isAdmin) {
    Write-Host "  [OK] Running as Administrator" -ForegroundColor Green
} else {
    Write-Host "  [ERROR] NOT running as Administrator!" -ForegroundColor Red
    Write-Host "  [ACTION REQUIRED] Restart PowerShell as Administrator" -ForegroundColor Red
}

Write-Host ""
Write-Host "  Current User: $env:USERNAME" -ForegroundColor White
Write-Host "  Domain: $env:USERDOMAIN" -ForegroundColor White
Write-Host ""
Write-Host "  [MANUAL CHECK] Verify you have Domain Admin rights:" -ForegroundColor Cyan
Write-Host "    net user $env:USERNAME /domain | findstr /C:\"Domain Admins\"" -ForegroundColor Gray

Write-Host ""

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Readiness Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CONFIGURATION]:" -ForegroundColor Cyan
Write-Host "  OLD SQL: $OLD_SQL_NAME.$DOMAIN ($OLD_SQL_IP)" -ForegroundColor White
Write-Host "  NEW FCI: $NEW_FCI_NAME.$DOMAIN ($NEW_FCI_IP)" -ForegroundColor White
Write-Host ""

Write-Host "[ACTION ITEMS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "1. Update Test-DNSCutover-RealNames.ps1 configuration:" -ForegroundColor White
Write-Host "   \$OLD_SQL_NAME = `"$OLD_SQL_NAME`"" -ForegroundColor Gray
Write-Host "   \$OLD_SQL_IP = `"$OLD_SQL_IP`"" -ForegroundColor Gray
Write-Host "   \$NEW_FCI_NAME = `"$NEW_FCI_NAME`"" -ForegroundColor Gray
Write-Host "   \$NEW_FCI_IP = `"$NEW_FCI_IP`"" -ForegroundColor Gray
Write-Host ""

Write-Host "2. Reduce DNS TTL to 60 sec (T-2 days before cutover):" -ForegroundColor White
Write-Host "   Set-DnsServerResourceRecord -ZoneName `"$DOMAIN`" -Name `"$OLD_SQL_NAME`" ``" -ForegroundColor Gray
Write-Host "       -NewTimeToLive (New-TimeSpan -Seconds 60)" -ForegroundColor Gray
Write-Host ""

Write-Host "3. Verify service account names and update script variables" -ForegroundColor White
Write-Host ""

Write-Host "4. Plan SPN cleanup during cutover (if SPNs on computer account)" -ForegroundColor White
Write-Host ""

Write-Host "5. Ensure Domain Admin rights before cutover day" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
Write-Host "  1. Review and fix any [ERROR] or [WARNING] items above" -ForegroundColor White
Write-Host "  2. Update production script with correct configuration" -ForegroundColor White
Write-Host "  3. Schedule cutover maintenance window" -ForegroundColor White
Write-Host "  4. Document rollback procedure" -ForegroundColor White
Write-Host "  5. Brief team on roles and responsibilities" -ForegroundColor White
Write-Host ""

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
