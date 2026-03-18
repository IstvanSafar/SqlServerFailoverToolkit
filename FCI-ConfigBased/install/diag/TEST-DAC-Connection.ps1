# ============================================================================
# Quick Test: DAC (Dedicated Admin Connection)
# ============================================================================
# Tests if DAC is properly configured and accessible
# ============================================================================

param(
    [Parameter(Mandatory=$false)]
    [string]$SQLServer = "localhost"
)

Write-Host ""
Write-Host "=== DAC Connection Test ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Target: $SQLServer" -ForegroundColor White
Write-Host ""

# ============================================================================
# TEST 1: Check if remote admin connections is enabled
# ============================================================================
Write-Host "[TEST 1] Remote Admin Connections Setting" -ForegroundColor Yellow
Write-Host ""

try {
    $result = sqlcmd -S $SQLServer -E -Q "SELECT name, value_in_use FROM sys.configurations WHERE name = 'remote admin connections'" -h -1 -W 2>$null

    if ($LASTEXITCODE -eq 0) {
        if ($result -like "*1*") {
            Write-Host "  [OK] Remote admin connections: ENABLED" -ForegroundColor Green
        } else {
            Write-Host "  [WARNING] Remote admin connections: DISABLED" -ForegroundColor Yellow
            Write-Host "  [INFO] DAC only works locally (127.0.0.1) on the active node" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [ACTION] To enable remote DAC:" -ForegroundColor Yellow
            Write-Host "    sqlcmd -S $SQLServer -E -Q `"EXEC sp_configure 'remote admin connections', 1; RECONFIGURE;`"" -ForegroundColor Gray
        }
    }
} catch {
    Write-Host "  [ERROR] Cannot check remote admin connections setting" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 2: Find DAC port from SQL Server Error Log
# ============================================================================
Write-Host "[TEST 2] DAC Port Discovery" -ForegroundColor Yellow
Write-Host ""

# Try to find SQL Server error log
$errorLogPaths = @(
    "C:\Program Files\Microsoft SQL Server\MSSQL16.MSSQLSERVER\MSSQL\Log\ERRORLOG",
    "C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG",
    "C:\Program Files\Microsoft SQL Server\MSSQL14.MSSQLSERVER\MSSQL\Log\ERRORLOG"
)

$dacPort = $null
foreach ($logPath in $errorLogPaths) {
    if (Test-Path $logPath) {
        Write-Host "  [INFO] Checking error log: $logPath" -ForegroundColor Cyan

        $dacLine = Get-Content $logPath | Select-String -Pattern "Dedicated admin.*listening.*port" | Select-Object -First 1

        if ($dacLine) {
            Write-Host "  [FOUND] $dacLine" -ForegroundColor Green

            # Extract port number
            if ($dacLine -match "port (\d+)") {
                $dacPort = $matches[1]
                Write-Host "  [INFO] DAC Port: $dacPort" -ForegroundColor Green
            }
        }
        break
    }
}

if (-not $dacPort) {
    Write-Host "  [WARNING] Could not find DAC port in error log" -ForegroundColor Yellow
    Write-Host "  [INFO] DAC port is typically 1434 (TCP)" -ForegroundColor Cyan
    $dacPort = "1434"
}

Write-Host ""

# ============================================================================
# TEST 3: Try DAC connections
# ============================================================================
Write-Host "[TEST 3] DAC Connection Attempts" -ForegroundColor Yellow
Write-Host ""

$connectionTests = @(
    @{Method="ADMIN prefix (local)"; Command="sqlcmd -S ADMIN:127.0.0.1 -E -Q `"SELECT @@SERVERNAME AS Server, GETDATE() AS Time`" -h -1 -W"},
    @{Method="ADMIN prefix (server)"; Command="sqlcmd -S ADMIN:$SQLServer -E -Q `"SELECT @@SERVERNAME AS Server, GETDATE() AS Time`" -h -1 -W"},
    @{Method="-A flag"; Command="sqlcmd -S $SQLServer -A -E -Q `"SELECT @@SERVERNAME AS Server, GETDATE() AS Time`" -h -1 -W"},
    @{Method="Explicit port ${dacPort}"; Command="sqlcmd -S 127.0.0.1,$dacPort -A -E -Q `"SELECT @@SERVERNAME AS Server, GETDATE() AS Time`" -h -1 -W"}
)

$successCount = 0

foreach ($test in $connectionTests) {
    Write-Host "  Testing: $($test.Method)" -ForegroundColor Cyan

    try {
        $output = Invoke-Expression $test.Command 2>$null

        if ($LASTEXITCODE -eq 0) {
            Write-Host "    [OK] Connection successful!" -ForegroundColor Green
            $successCount++
        } else {
            Write-Host "    [FAIL] Connection failed" -ForegroundColor Red
        }
    } catch {
        Write-Host "    [FAIL] Connection failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}

Write-Host ""

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host "=== SUMMARY ===" -ForegroundColor Cyan
Write-Host ""

if ($successCount -gt 0) {
    Write-Host "[OK] DAC is accessible ($successCount/$($connectionTests.Count) methods worked)" -ForegroundColor Green
    Write-Host ""
    Write-Host "[RECOMMENDED] Use this connection string:" -ForegroundColor Cyan
    Write-Host "  sqlcmd -S ADMIN:$SQLServer -E" -ForegroundColor White
} else {
    Write-Host "[ISSUE] DAC is NOT accessible!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Enable remote admin connections:" -ForegroundColor White
    Write-Host "     sqlcmd -S $SQLServer -E -Q `"EXEC sp_configure 'remote admin connections', 1; RECONFIGURE;`"" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Check firewall (port $dacPort TCP):" -ForegroundColor White
    Write-Host "     Get-NetFirewallRule -DisplayName '*DAC*'" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Verify SQL Server is running:" -ForegroundColor White
    Write-Host "     Get-Service MSSQLSERVER" -ForegroundColor Gray
}

Write-Host ""
