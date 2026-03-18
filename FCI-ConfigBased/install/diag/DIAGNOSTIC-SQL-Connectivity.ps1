# ============================================================================
# DIAGNOSTIC: SQL Server Connectivity Issues
# ============================================================================
# Diagnoses slow SQL connections (DC → SQL FCI)
# Tests: DNS, Firewall, Kerberos SPN, Network latency
# ============================================================================

param(
    [Parameter(Mandatory=$false)]
    [string]$FCIName = "",  # SQL FCI Virtual Name (e.g., FCIDB02)

    [Parameter(Mandatory=$false)]
    [string]$TestFromDC = ""  # DC hostname to test FROM
)

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSTIC: SQL Server Connectivity" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Get FCI name from cluster if not provided
if ([string]::IsNullOrEmpty($FCIName)) {
    try {
        Import-Module FailoverClusters -ErrorAction Stop
        $networkName = Get-ClusterResource | Where-Object {
            $_.ResourceType -eq 'Network Name' -and
            $_.OwnerGroup -like '*SQL*'
        } | Select-Object -First 1

        if ($networkName) {
            $FCIName = (Get-ClusterParameter -InputObject $networkName -Name DnsName).Value
            Write-Host "[INFO] Auto-detected FCI Name: $FCIName" -ForegroundColor Green
        }
    } catch {
        Write-Host "[ERROR] Cannot detect FCI name. Please specify -FCIName parameter" -ForegroundColor Red
        exit 1
    }
}

Write-Host "[INFO] Testing connectivity to: $FCIName" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: DNS Resolution
# ============================================================================

Write-Host "[STEP 1] DNS Resolution Test" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "Testing DNS resolution speed..." -ForegroundColor Yellow

$dnsTime = Measure-Command {
    $dnsResult = Resolve-DnsName -Name $FCIName -ErrorAction SilentlyContinue
}

$dnsMs = [Math]::Round($dnsTime.TotalMilliseconds, 0)

if ($dnsResult) {
    $color = if ($dnsMs -lt 100) { "Green" } elseif ($dnsMs -lt 500) { "Yellow" } else { "Red" }
    $status = if ($dnsMs -lt 100) { "FAST" } elseif ($dnsMs -lt 500) { "SLOW" } else { "VERY SLOW" }

    Write-Host "[$status] DNS resolution: $dnsMs ms" -ForegroundColor $color
    Write-Host ""
    Write-Host "DNS Result:" -ForegroundColor Cyan
    $dnsResult | Format-Table Name, IPAddress, Type -AutoSize
    Write-Host ""

    if ($dnsMs -gt 500) {
        Write-Host "[WARNING] DNS resolution is very slow (>500ms)" -ForegroundColor Yellow
        Write-Host "[CAUSE] Possible DNS server issues or network latency" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[ERROR] DNS resolution FAILED! Cannot resolve: $FCIName" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION] Check:" -ForegroundColor Yellow
    Write-Host "  1. Is FCI Network Name resource Online?" -ForegroundColor White
    Write-Host "  2. Is DNS registration enabled on FCI network adapter?" -ForegroundColor White
    Write-Host "  3. Check DNS server: nslookup $FCIName" -ForegroundColor White
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 2: Network Connectivity (Ping + Port 1433)
# ============================================================================

Write-Host "[STEP 2] Network Connectivity Test" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Ping test
Write-Host "Testing ICMP (ping)..." -ForegroundColor Yellow
$pingTime = Measure-Command {
    $pingResult = Test-Connection -ComputerName $FCIName -Count 4 -Quiet
}

if ($pingResult) {
    $pingAvg = [Math]::Round($pingTime.TotalMilliseconds / 4, 0)
    $color = if ($pingAvg -lt 10) { "Green" } else { "Yellow" }
    Write-Host "[OK] Ping successful (~$pingAvg ms average)" -ForegroundColor $color
} else {
    Write-Host "[WARNING] Ping failed (ICMP may be blocked)" -ForegroundColor Yellow
}
Write-Host ""

# TCP Port 1433 test
Write-Host "Testing TCP port 1433..." -ForegroundColor Yellow
$portTestTime = Measure-Command {
    $portTest = Test-NetConnection -ComputerName $FCIName -Port 1433 -WarningAction SilentlyContinue
}

$portMs = [Math]::Round($portTestTime.TotalMilliseconds, 0)

if ($portTest.TcpTestSucceeded) {
    $color = if ($portMs -lt 100) { "Green" } elseif ($portMs -lt 1000) { "Yellow" } else { "Red" }
    $status = if ($portMs -lt 100) { "FAST" } elseif ($portMs -lt 1000) { "SLOW" } else { "VERY SLOW" }

    Write-Host "[$status] Port 1433 test: $portMs ms" -ForegroundColor $color
    Write-Host "  Remote Address: $($portTest.RemoteAddress)" -ForegroundColor Gray
    Write-Host "  Source Address: $($portTest.SourceAddress.IPAddress)" -ForegroundColor Gray
    Write-Host ""

    if ($portMs -gt 1000) {
        Write-Host "[WARNING] TCP connection is very slow (>1 second!)" -ForegroundColor Yellow
        Write-Host "[CAUSE] Possible firewall delay, network latency, or SQL Server overload" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[ERROR] Port 1433 test FAILED!" -ForegroundColor Red
    Write-Host "  Ping succeeded: $($portTest.PingSucceeded)" -ForegroundColor Gray
    Write-Host "  TCP test: FAILED" -ForegroundColor Red
    Write-Host ""
    Write-Host "[CAUSE] Firewall blocking port 1433 OR SQL Server not listening" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 3: Firewall Rules Check (Local)
# ============================================================================

Write-Host "[STEP 3] Local Firewall Rules" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$firewallProfile = Get-NetFirewallProfile -Profile Domain -ErrorAction SilentlyContinue

if ($firewallProfile) {
    $fwStatus = if ($firewallProfile.Enabled) { "ENABLED" } else { "DISABLED" }
    $color = if ($firewallProfile.Enabled) { "Green" } else { "Yellow" }

    Write-Host "Domain Firewall: $fwStatus" -ForegroundColor $color
    Write-Host ""

    if ($firewallProfile.Enabled) {
        # Check SQL Server rules
        $sqlRules = Get-NetFirewallRule -DisplayName "*SQL*" -ErrorAction SilentlyContinue |
                    Where-Object {$_.Enabled -eq $true}

        if ($sqlRules) {
            Write-Host "Active SQL Firewall Rules:" -ForegroundColor Cyan
            $sqlRules | Format-Table DisplayName, Direction, Action -AutoSize
            Write-Host ""
        } else {
            Write-Host "[WARNING] No enabled SQL firewall rules found!" -ForegroundColor Yellow
            Write-Host "[INFO] SQL installer should have created these rules automatically" -ForegroundColor Cyan
            Write-Host ""
        }
    }
} else {
    Write-Host "[WARNING] Cannot query firewall status" -ForegroundColor Yellow
}

# ============================================================================
# STEP 4: Kerberos SPN Check
# ============================================================================

Write-Host "[STEP 4] Kerberos SPN Check" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "Checking SPN registration for $FCIName..." -ForegroundColor Yellow
Write-Host ""

# Try to get SQL service account from registry (if running locally)
$sqlServiceAccount = $null
try {
    $sqlService = Get-WmiObject -Class Win32_Service -Filter "Name='MSSQLSERVER'" -ErrorAction SilentlyContinue
    if ($sqlService) {
        $sqlServiceAccount = $sqlService.StartName
        Write-Host "[INFO] SQL Service Account: $sqlServiceAccount" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[INFO] Cannot detect SQL service account (may be running on remote node)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Expected SPNs for SQL FCI:" -ForegroundColor Cyan
Write-Host "  MSSQLSvc/$FCIName`:1433" -ForegroundColor White
Write-Host "  MSSQLSvc/$FCIName.domain.local:1433" -ForegroundColor White
Write-Host ""

if ($sqlServiceAccount) {
    Write-Host "[ACTION] To check SPNs, run on DC:" -ForegroundColor Yellow
    Write-Host "  setspn -L $sqlServiceAccount" -ForegroundColor White
} else {
    Write-Host "[ACTION] To check SPNs, run on DC:" -ForegroundColor Yellow
    Write-Host "  setspn -Q MSSQLSvc/$FCIName" -ForegroundColor White
}

Write-Host ""
Write-Host "[INFO] If SPNs are missing, SQL will use NTLM (slow!)" -ForegroundColor Yellow
Write-Host "[INFO] Kerberos requires SPN registration for optimal performance" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# STEP 5: SQL Server Connection Test (if sqlcmd available)
# ============================================================================

Write-Host "[STEP 5] SQL Server Connection Test" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlcmd = Get-Command sqlcmd.exe -ErrorAction SilentlyContinue

if ($sqlcmd) {
    Write-Host "Testing SQL connection with Windows Authentication..." -ForegroundColor Yellow
    Write-Host ""

    $sqlTestTime = Measure-Command {
        $sqlResult = & sqlcmd -S $FCIName -E -Q "SELECT @@SERVERNAME AS ServerName, @@VERSION AS Version" -h -1 -W -ErrorAction SilentlyContinue
    }

    $sqlMs = [Math]::Round($sqlTestTime.TotalMilliseconds, 0)

    if ($LASTEXITCODE -eq 0) {
        $color = if ($sqlMs -lt 1000) { "Green" } elseif ($sqlMs -lt 5000) { "Yellow" } else { "Red" }
        $status = if ($sqlMs -lt 1000) { "FAST" } elseif ($sqlMs -lt 5000) { "SLOW" } else { "VERY SLOW" }

        Write-Host "[$status] SQL connection: $sqlMs ms" -ForegroundColor $color
        Write-Host ""
        Write-Host "SQL Server Info:" -ForegroundColor Cyan
        Write-Host $sqlResult
        Write-Host ""

        if ($sqlMs -gt 5000) {
            Write-Host "[WARNING] SQL connection is VERY slow (>5 seconds!)" -ForegroundColor Red
            Write-Host ""
            Write-Host "[POSSIBLE CAUSES]:" -ForegroundColor Yellow
            Write-Host "  1. Kerberos SPN not registered (NTLM fallback = slow)" -ForegroundColor White
            Write-Host "  2. Firewall first-packet delay" -ForegroundColor White
            Write-Host "  3. DNS reverse lookup timeout" -ForegroundColor White
            Write-Host "  4. Network latency" -ForegroundColor White
            Write-Host ""
        }
    } else {
        Write-Host "[ERROR] SQL connection FAILED!" -ForegroundColor Red
        Write-Host "Error: $sqlResult" -ForegroundColor Red
        Write-Host ""
    }
} else {
    Write-Host "[INFO] sqlcmd.exe not found - skipping SQL connection test" -ForegroundColor Yellow
    Write-Host "[INFO] Install SQL Server Client Tools to enable this test" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# STEP 6: Summary & Recommendations
# ============================================================================

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  SUMMARY & RECOMMENDATIONS" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$slowIssues = @()

if ($dnsMs -gt 500) { $slowIssues += "DNS resolution is slow ($dnsMs ms)" }
if ($portMs -gt 1000) { $slowIssues += "TCP port connection is slow ($portMs ms)" }
if ($sqlMs -gt 5000) { $slowIssues += "SQL connection is very slow ($sqlMs ms)" }

if ($slowIssues.Count -eq 0) {
    Write-Host "[OK] Connectivity appears normal!" -ForegroundColor Green
    Write-Host ""
} else {
    Write-Host "[PERFORMANCE ISSUES DETECTED]:" -ForegroundColor Yellow
    Write-Host ""
    foreach ($issue in $slowIssues) {
        Write-Host "  ⚠️ $issue" -ForegroundColor Yellow
    }
    Write-Host ""

    Write-Host "[RECOMMENDED ACTIONS]:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "1. CHECK KERBEROS SPN (most common cause of slow connections):" -ForegroundColor Yellow
    Write-Host "   Run on DC: setspn -Q MSSQLSvc/$FCIName" -ForegroundColor White
    Write-Host "   If missing, register: setspn -S MSSQLSvc/${FCIName}:1433 domain\sqlsvc" -ForegroundColor White
    Write-Host ""

    Write-Host "2. TEST FIREWALL IMPACT:" -ForegroundColor Yellow
    Write-Host "   Temporarily disable firewall (5 minutes, test only!):" -ForegroundColor White
    Write-Host "     Set-NetFirewallProfile -Profile Domain -Enabled False" -ForegroundColor Gray
    Write-Host "   Re-run this diagnostic" -ForegroundColor White
    Write-Host "   Re-enable firewall:" -ForegroundColor White
    Write-Host "     Set-NetFirewallProfile -Profile Domain -Enabled True" -ForegroundColor Gray
    Write-Host ""

    Write-Host "3. CHECK DNS CONFIGURATION:" -ForegroundColor Yellow
    Write-Host "   Verify DNS server responsiveness" -ForegroundColor White
    Write-Host "   Check for DNS reverse lookup zones" -ForegroundColor White
    Write-Host ""

    Write-Host "4. NETWORK LATENCY:" -ForegroundColor Yellow
    Write-Host "   If on same subnet, latency should be <10ms" -ForegroundColor White
    Write-Host "   Check switch/VLAN configuration" -ForegroundColor White
    Write-Host ""
}

Write-Host ""
