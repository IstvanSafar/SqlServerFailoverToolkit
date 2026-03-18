<#
.SYNOPSIS
    Quick SPN diagnostic for DNS cutover issue

.DESCRIPTION
    Checks SPN configuration to diagnose "target principal name incorrect" error
#>

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SPN Quick Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$OLD_SQL_NAME = "OLDSQLFCI"
$NEW_FCI_NAME = "SQLFCI01"
$DOMAIN = "corp.local"

# Common service account patterns
$possibleAccounts = @(
    "vinco\sqlsvc",
    "CORP\svc_sql",
    "vinco\svc_sql",
    "$env:COMPUTERNAME$"
)

Write-Host "[INFO] Checking SPNs for OLDSQLFCI..." -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# 1. Check for duplicate SPNs
# ============================================================================
Write-Host "[1] Duplicate SPN Check" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Running: setspn -X" -ForegroundColor Gray
Write-Host ""

$duplicateCheck = & setspn -X 2>&1
$hasDuplicates = $false

$duplicateCheck | ForEach-Object {
    if ($_ -match "found.*duplicate" -or $_ -match "OLDSQLFCI") {
        Write-Host "  $_" -ForegroundColor Red
        $hasDuplicates = $true
    }
}

if (-not $hasDuplicates) {
    Write-Host "  [OK] No duplicate SPNs found" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "  [ERROR] Duplicate SPNs detected!" -ForegroundColor Red
    Write-Host "  This causes 'target principal name incorrect' error!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# 2. Find which account(s) have OLDSQLFCI SPNs
# ============================================================================
Write-Host "[2] SPN Registration Check" -ForegroundColor Yellow
Write-Host ""

$requiredSPNs = @(
    "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN`:1433",
    "MSSQLSvc/$OLD_SQL_NAME`:1433"
)

foreach ($spn in $requiredSPNs) {
    Write-Host "  Checking: $spn" -ForegroundColor Cyan

    $queryResult = & setspn -Q $spn 2>&1

    if ($queryResult -match "No such SPN found") {
        Write-Host "    [MISSING] Not registered!" -ForegroundColor Red
    } elseif ($queryResult -match "Existing SPN found") {
        # Parse account name from output
        $accountLine = $queryResult | Where-Object { $_ -match "CN=" }
        if ($accountLine) {
            Write-Host "    [FOUND] Registered" -ForegroundColor Green
            Write-Host "    Account: $accountLine" -ForegroundColor Gray
        } else {
            Write-Host "    [FOUND] Registered (account unknown)" -ForegroundColor Yellow
        }
    }
}

Write-Host ""

# ============================================================================
# 3. Check specific accounts
# ============================================================================
Write-Host "[3] Service Account SPN Lists" -ForegroundColor Yellow
Write-Host ""

foreach ($account in $possibleAccounts) {
    Write-Host "  Account: $account" -ForegroundColor Cyan

    $accountSPNs = & setspn -L $account 2>&1

    if ($accountSPNs -match "No such object" -or $accountSPNs -match "Cannot find") {
        Write-Host "    [SKIP] Account not found" -ForegroundColor Gray
    } else {
        $relevantSPNs = $accountSPNs | Where-Object { $_ -match "MSSQLSvc" -and $_ -match "FCI" }

        if ($relevantSPNs) {
            foreach ($spn in $relevantSPNs) {
                Write-Host "    $spn" -ForegroundColor White
            }
        } else {
            Write-Host "    [INFO] No SQL Server SPNs found" -ForegroundColor Gray
        }
    }
    Write-Host ""
}

# ============================================================================
# 4. Current DNS state
# ============================================================================
Write-Host "[4] Current DNS Configuration" -ForegroundColor Yellow
Write-Host ""

$dnsResult = Resolve-DnsName -Name "$OLD_SQL_NAME.$DOMAIN" -Type A
Write-Host "  DNS: $OLD_SQL_NAME.$DOMAIN → $($dnsResult.IPAddress)" -ForegroundColor White

if ($dnsResult.IPAddress -eq "192.168.1.14") {
    Write-Host "  [INFO] Points to NEW FCI (192.168.1.14)" -ForegroundColor Cyan
} elseif ($dnsResult.IPAddress -eq "192.168.1.111") {
    Write-Host "  [INFO] Points to OLD SQL (192.168.1.111)" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# 5. Diagnosis
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnosis & Recommendations" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($hasDuplicates) {
    Write-Host "[PROBLEM] Duplicate SPNs detected!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  The SPN 'MSSQLSvc/OLDSQLFCI:1433' is registered on MULTIPLE accounts." -ForegroundColor Yellow
    Write-Host "  Kerberos cannot determine which one to use → authentication fails!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[SOLUTION]:" -ForegroundColor Cyan
    Write-Host "  1. Identify which accounts have the duplicate SPN (see above)" -ForegroundColor White
    Write-Host "  2. Remove SPN from OLD SQL service account:" -ForegroundColor White
    Write-Host "     setspn -D MSSQLSvc/OLDSQLFCI.corp.local:1433 DOMAIN\OLD_ACCOUNT" -ForegroundColor Gray
    Write-Host "  3. Keep SPN only on NEW FCI service account (vinco\sqlsvc)" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[INFO] No duplicate SPNs detected" -ForegroundColor Green
    Write-Host ""
    Write-Host "  If you still get 'target principal name incorrect' error:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  1. Clear Kerberos ticket cache:" -ForegroundColor White
    Write-Host "     klist purge" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Flush DNS cache:" -ForegroundColor White
    Write-Host "     ipconfig /flushdns" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Open NEW PowerShell session (fresh connection pool)" -ForegroundColor White
    Write-Host ""
    Write-Host "  4. Or use SQL Authentication as workaround:" -ForegroundColor White
    Write-Host "     .\Test-DNSCutover-SQLAuth.ps1" -ForegroundColor Gray
    Write-Host ""
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
