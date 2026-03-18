# ============================================================================
# Quick Test: SQL Connection Speed
# ============================================================================
# Simple test script to measure SQL connection time from DC or client
# ============================================================================

param(
    [Parameter(Mandatory=$false)]
    [string]$SQLServer = "FCIDB02",  # FCI Virtual Name

    [Parameter(Mandatory=$false)]
    [int]$TestCount = 5
)

Write-Host ""
Write-Host "=== SQL Connection Speed Test ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Target: $SQLServer" -ForegroundColor White
Write-Host "Test Count: $TestCount" -ForegroundColor White
Write-Host ""

# ============================================================================
# TEST 1: DNS Resolution
# ============================================================================

Write-Host "[TEST 1] DNS Resolution" -ForegroundColor Yellow
Write-Host ""

$dnsTests = @()
for ($i = 1; $i -le $TestCount; $i++) {
    $time = Measure-Command {
        $result = Resolve-DnsName -Name $SQLServer -ErrorAction SilentlyContinue
    }
    $dnsTests += [Math]::Round($time.TotalMilliseconds, 0)
    Write-Host "  Attempt $i : $($dnsTests[-1]) ms" -ForegroundColor Gray
}

$dnsAvg = [Math]::Round(($dnsTests | Measure-Object -Average).Average, 0)
$dnsColor = if ($dnsAvg -lt 50) { "Green" } elseif ($dnsAvg -lt 200) { "Yellow" } else { "Red" }

Write-Host ""
Write-Host "DNS Average: $dnsAvg ms" -ForegroundColor $dnsColor

if ($dnsAvg -gt 200) {
    Write-Host "[ISSUE] DNS resolution is slow! Check DNS server performance." -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 2: TCP Port 1433 Connection
# ============================================================================

Write-Host "[TEST 2] TCP Port 1433 Connection" -ForegroundColor Yellow
Write-Host ""

$portTests = @()
for ($i = 1; $i -le $TestCount; $i++) {
    $time = Measure-Command {
        $result = Test-NetConnection -ComputerName $SQLServer -Port 1433 -WarningAction SilentlyContinue
    }
    $portTests += [Math]::Round($time.TotalMilliseconds, 0)
    Write-Host "  Attempt $i : $($portTests[-1]) ms" -ForegroundColor Gray
}

$portAvg = [Math]::Round(($portTests | Measure-Object -Average).Average, 0)
$portColor = if ($portAvg -lt 100) { "Green" } elseif ($portAvg -lt 1000) { "Yellow" } else { "Red" }

Write-Host ""
Write-Host "Port 1433 Average: $portAvg ms" -ForegroundColor $portColor

if ($portAvg -gt 1000) {
    Write-Host "[ISSUE] TCP connection is very slow! Firewall or network issue." -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 3: SQL Connection (if sqlcmd available)
# ============================================================================

$sqlcmd = Get-Command sqlcmd.exe -ErrorAction SilentlyContinue

if ($sqlcmd) {
    Write-Host "[TEST 3] SQL Connection (Windows Auth)" -ForegroundColor Yellow
    Write-Host ""

    $sqlTests = @()
    for ($i = 1; $i -le $TestCount; $i++) {
        $time = Measure-Command {
            $result = & sqlcmd -S $SQLServer -E -Q "SELECT 1" -h -1 -W 2>$null
        }
        $sqlTests += [Math]::Round($time.TotalMilliseconds, 0)
        Write-Host "  Attempt $i : $($sqlTests[-1]) ms" -ForegroundColor Gray
    }

    $sqlAvg = [Math]::Round(($sqlTests | Measure-Object -Average).Average, 0)
    $sqlColor = if ($sqlAvg -lt 1000) { "Green" } elseif ($sqlAvg -lt 5000) { "Yellow" } else { "Red" }

    Write-Host ""
    Write-Host "SQL Connection Average: $sqlAvg ms" -ForegroundColor $sqlColor

    if ($sqlAvg -gt 5000) {
        Write-Host "[ISSUE] SQL connection is VERY slow! Likely Kerberos SPN issue (NTLM fallback)." -ForegroundColor Red
    }

    Write-Host ""

} else {
    Write-Host "[INFO] sqlcmd.exe not found - skipping SQL connection test" -ForegroundColor Yellow
    Write-Host "[INFO] Install SQL Server Client Tools to enable this test" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# SUMMARY
# ============================================================================

Write-Host "=== SUMMARY ===" -ForegroundColor Cyan
Write-Host ""

Write-Host "DNS Resolution:  $dnsAvg ms" -ForegroundColor $dnsColor
Write-Host "TCP Port 1433:   $portAvg ms" -ForegroundColor $portColor
if ($sqlcmd) {
    Write-Host "SQL Connection:  $sqlAvg ms" -ForegroundColor $sqlColor
}

Write-Host ""

# ============================================================================
# DIAGNOSIS
# ============================================================================

Write-Host "=== DIAGNOSIS ===" -ForegroundColor Cyan
Write-Host ""

$issues = @()

if ($dnsAvg -gt 200) {
    $issues += "DNS resolution is slow ($dnsAvg ms) - check DNS server"
}

if ($portAvg -gt 1000) {
    $issues += "TCP port connection is slow ($portAvg ms) - check firewall/network"
}

if ($sqlcmd -and $sqlAvg -gt 5000) {
    $issues += "SQL connection is VERY slow ($sqlAvg ms) - likely Kerberos SPN missing"
}

if ($issues.Count -eq 0) {
    Write-Host "[OK] Connection performance is acceptable!" -ForegroundColor Green
    Write-Host ""
} else {
    Write-Host "[PERFORMANCE ISSUES]:" -ForegroundColor Red
    Write-Host ""
    foreach ($issue in $issues) {
        Write-Host "  ⚠️ $issue" -ForegroundColor Yellow
    }
    Write-Host ""

    Write-Host "[RECOMMENDED ACTIONS]:" -ForegroundColor Yellow
    Write-Host ""

    if ($sqlcmd -and $sqlAvg -gt 5000) {
        Write-Host "1. CHECK KERBEROS SPN (most likely cause):" -ForegroundColor Cyan
        Write-Host "   On DC, run:" -ForegroundColor White
        Write-Host "     setspn -Q MSSQLSvc/$SQLServer" -ForegroundColor Gray
        Write-Host ""
        Write-Host "   If missing, register SPN:" -ForegroundColor White
        Write-Host "     setspn -S MSSQLSvc/${SQLServer}:1433 domain\sqlsvc" -ForegroundColor Gray
        Write-Host "     setspn -S MSSQLSvc/${SQLServer}.domain.local:1433 domain\sqlsvc" -ForegroundColor Gray
        Write-Host ""
    }

    if ($portAvg -gt 1000) {
        Write-Host "2. TEST FIREWALL IMPACT:" -ForegroundColor Cyan
        Write-Host "   On SQL nodes (Node1 + Node2), temporarily disable firewall:" -ForegroundColor White
        Write-Host "     Set-NetFirewallProfile -Profile Domain -Enabled False" -ForegroundColor Gray
        Write-Host "   Re-run this test, then re-enable firewall:" -ForegroundColor White
        Write-Host "     Set-NetFirewallProfile -Profile Domain -Enabled True" -ForegroundColor Gray
        Write-Host ""
    }

    if ($dnsAvg -gt 200) {
        Write-Host "3. CHECK DNS CONFIGURATION:" -ForegroundColor Cyan
        Write-Host "   - Verify DNS server is responsive" -ForegroundColor White
        Write-Host "   - Check DNS client cache: ipconfig /displaydns" -ForegroundColor White
        Write-Host "   - Flush DNS cache: ipconfig /flushdns" -ForegroundColor White
        Write-Host ""
    }
}

Write-Host ""
