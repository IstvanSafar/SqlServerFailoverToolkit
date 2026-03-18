# SQL Server FCI Startup Timeout Fix
# IMMEDIATE FIX for OnlinePending / restart loop issue
# Run this on Node1 (SQLNODE01)

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI Startup Timeout Fix" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[PROBLEM]: SQL Server takes 4+ minutes to start" -ForegroundColor Yellow
Write-Host "           Cluster timeout (3 min) kills it before startup completes" -ForegroundColor Yellow
Write-Host "           SQL restarts in endless loop" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# STEP 1: Stop SQL Cluster Group (stop restart loop)
# ============================================================================
Write-Host "[STEP 1] Stop SQL Server cluster group" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Stopping SQL Server cluster group to halt restart loop..." -ForegroundColor Cyan

try {
    Stop-ClusterGroup "SQL Server (MSSQLSERVER)" -ErrorAction Stop
    Write-Host "[OK] SQL Server cluster group stopped" -ForegroundColor Green
} catch {
    Write-Host "[WARNING] Failed to stop cluster group (may already be stopped)" -ForegroundColor Yellow
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""
Start-Sleep -Seconds 5

# ============================================================================
# STEP 2: Increase PendingTimeout to 10 minutes
# ============================================================================
Write-Host "[STEP 2] Increase PendingTimeout to 10 minutes" -ForegroundColor Green
Write-Host "===============================================" -ForegroundColor Green
Write-Host ""

$sqlResource = Get-ClusterResource "SQL Server"

if ($sqlResource) {
    $currentTimeout = ($sqlResource | Get-ClusterParameter -Name PendingTimeout).Value
    Write-Host "[INFO] Current PendingTimeout: $currentTimeout ms ($([math]::Round($currentTimeout/1000)) seconds)" -ForegroundColor Cyan

    if ($currentTimeout -lt 600000) {
        Write-Host "[INFO] Increasing PendingTimeout to 600000 ms (10 minutes)..." -ForegroundColor Cyan

        $sqlResource | Set-ClusterParameter -Name PendingTimeout -Value 600000

        $newTimeout = ($sqlResource | Get-ClusterParameter -Name PendingTimeout).Value
        Write-Host "[OK] PendingTimeout set to: $newTimeout ms ($([math]::Round($newTimeout/1000)) seconds)" -ForegroundColor Green
    } else {
        Write-Host "[INFO] PendingTimeout already adequate: $currentTimeout ms" -ForegroundColor Green
    }
} else {
    Write-Host "[ERROR] Cannot find 'SQL Server' cluster resource!" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 3: Start SQL Cluster Group and WAIT
# ============================================================================
Write-Host "[STEP 3] Start SQL Server cluster group" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Starting SQL Server cluster group..." -ForegroundColor Cyan
Write-Host "[INFO] This will take 5-10 MINUTES due to slow TempDB initialization!" -ForegroundColor Yellow
Write-Host "[INFO] DO NOT INTERRUPT - Let it complete!" -ForegroundColor Yellow
Write-Host ""

try {
    Start-ClusterGroup "SQL Server (MSSQLSERVER)" -ErrorAction Stop
    Write-Host "[OK] SQL Server cluster group start initiated" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to start cluster group!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "[INFO] Monitoring SQL Server startup progress..." -ForegroundColor Cyan
Write-Host "[INFO] Checking cluster resource state every 30 seconds..." -ForegroundColor Cyan
Write-Host ""

# Monitor for up to 12 minutes (720 seconds)
$maxWaitSeconds = 720
$elapsedSeconds = 0
$checkInterval = 30

while ($elapsedSeconds -lt $maxWaitSeconds) {
    Start-Sleep -Seconds $checkInterval
    $elapsedSeconds += $checkInterval

    $clusterGroup = Get-ClusterGroup "SQL Server (MSSQLSERVER)"
    $sqlResourceState = (Get-ClusterResource "SQL Server").State

    $minutes = [math]::Floor($elapsedSeconds / 60)
    $seconds = $elapsedSeconds % 60

    Write-Host "  [${minutes}m ${seconds}s] Cluster Group: $($clusterGroup.State) | SQL Resource: $sqlResourceState" -ForegroundColor Cyan

    if ($clusterGroup.State -eq "Online" -and $sqlResourceState -eq "Online") {
        Write-Host ""
        Write-Host "[OK] SQL Server is ONLINE!" -ForegroundColor Green
        break
    } elseif ($clusterGroup.State -eq "Failed" -or $clusterGroup.State -eq "Offline") {
        Write-Host ""
        Write-Host "[ERROR] SQL Server cluster group failed to start!" -ForegroundColor Red
        Write-Host "[INFO] Check ERRORLOG for details:" -ForegroundColor Yellow
        Write-Host "  Get-Content 'C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG' -Tail 50" -ForegroundColor Gray
        exit 1
    }
}

if ($elapsedSeconds -ge $maxWaitSeconds) {
    Write-Host ""
    Write-Host "[WARNING] SQL Server did not come online within 12 minutes!" -ForegroundColor Yellow
    Write-Host "[INFO] Check ERRORLOG manually:" -ForegroundColor Yellow
    Write-Host "  Get-Content 'C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG' -Wait -Tail 20" -ForegroundColor Gray
    exit 1
}

# ============================================================================
# STEP 4: Verify Connectivity
# ============================================================================
Write-Host ""
Write-Host "[STEP 4] Verify SQL Server connectivity" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Testing SQL Server connection..." -ForegroundColor Cyan

Start-Sleep -Seconds 5  # Give SQL a few more seconds to accept connections

try {
    $result = sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME AS ServerName, @@VERSION AS Version" -ErrorAction Stop
    Write-Host "[OK] SQL Server is accessible!" -ForegroundColor Green
    Write-Host ""
    Write-Host $result
} catch {
    Write-Host "[WARNING] SQL Server may not be ready yet" -ForegroundColor Yellow
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] Try again in 1-2 minutes:" -ForegroundColor Cyan
    Write-Host "  sqlcmd -S SQLFCI01 -Q `"SELECT @@SERVERNAME`"" -ForegroundColor Gray
}

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  SQL Server Startup Timeout Fix Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[CHANGES MADE]:" -ForegroundColor Cyan
Write-Host "  PendingTimeout: 180000 ms (3 min) -> 600000 ms (10 min)" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "1. PERMANENT FIX - Enable Instant File Initialization:" -ForegroundColor Cyan
Write-Host "   - Prevents future slow startups" -ForegroundColor White
Write-Host "   - See: C:\SQLFCIToolkit\FCI-ConfigBased\install\Enable-IFI.ps1" -ForegroundColor Gray
Write-Host ""

Write-Host "2. Test Failover:" -ForegroundColor Cyan
Write-Host "   Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node SQLNODE02" -ForegroundColor Gray
Write-Host "   # Wait 10 minutes for startup on Node2" -ForegroundColor Gray
Write-Host "   sqlcmd -S SQLFCI01 -Q `"SELECT @@SERVERNAME`"" -ForegroundColor Gray
Write-Host ""

Write-Host "3. Install Cumulative Updates:" -ForegroundColor Cyan
Write-Host "   .\09-InstallSQLCU.ps1  # On Node2 first (passive node)" -ForegroundColor Gray
Write-Host "   # Failover to Node2" -ForegroundColor Gray
Write-Host "   .\09-InstallSQLCU.ps1  # On Node1 (now passive)" -ForegroundColor Gray
Write-Host ""
