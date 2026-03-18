# SQL Server FCI Startup Diagnostic and Fix
# Run this on the ACTIVE node (owner of SQL Server cluster group)

$ErrorActionPreference = "Continue"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI Startup Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# STEP 1: Current Status
# ============================================================================
Write-Host "[STEP 1] Current SQL Server Status" -ForegroundColor Green
Write-Host "====================================" -ForegroundColor Green
Write-Host ""

Write-Host "Cluster Group Status:" -ForegroundColor Cyan
Get-ClusterGroup "SQL Server (MSSQLSERVER)" | Format-Table Name, State, OwnerNode -AutoSize

Write-Host ""
Write-Host "Service Status:" -ForegroundColor Cyan
Get-Service MSSQLSERVER -ErrorAction SilentlyContinue | Format-Table Name, Status, StartType -AutoSize

Write-Host ""
Write-Host "Cluster Resources:" -ForegroundColor Cyan
Get-ClusterResource | Where-Object { $_.OwnerGroup -like '*SQL*' } |
    Format-Table Name, State, ResourceType -AutoSize

# ============================================================================
# STEP 2: Check PendingTimeout
# ============================================================================
Write-Host ""
Write-Host "[STEP 2] Check Cluster Resource Timeouts" -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green
Write-Host ""

$sqlResource = Get-ClusterResource "SQL Server"
if ($sqlResource) {
    $pendingTimeout = ($sqlResource | Get-ClusterParameter -Name PendingTimeout).Value
    Write-Host "SQL Server resource PendingTimeout: $pendingTimeout ms" -ForegroundColor Cyan

    if ($pendingTimeout -lt 300000) {
        Write-Host "[WARNING] PendingTimeout is too short for slow startup!" -ForegroundColor Yellow
        Write-Host "  Current: $pendingTimeout ms ($([math]::Round($pendingTimeout/1000)) seconds)" -ForegroundColor White
        Write-Host "  Recommended: 600000 ms (10 minutes)" -ForegroundColor White
    } else {
        Write-Host "[OK] PendingTimeout is adequate" -ForegroundColor Green
    }
} else {
    Write-Host "[ERROR] Cannot find 'SQL Server' cluster resource!" -ForegroundColor Red
}

# ============================================================================
# STEP 3: Check ERRORLOG for Restart Loop
# ============================================================================
Write-Host ""
Write-Host "[STEP 3] Check ERRORLOG for Recent Activity" -ForegroundColor Green
Write-Host "=============================================" -ForegroundColor Green
Write-Host ""

$errorlogPath = "C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG"

if (Test-Path $errorlogPath) {
    Write-Host "Last 30 lines of ERRORLOG:" -ForegroundColor Cyan
    Get-Content $errorlogPath -Tail 30 | ForEach-Object {
        if ($_ -match 'ready for client connections') {
            Write-Host $_ -ForegroundColor Green
        } elseif ($_ -match 'terminating|stopping|shutting down') {
            Write-Host $_ -ForegroundColor Red
        } elseif ($_ -match 'error|failed') {
            Write-Host $_ -ForegroundColor Yellow
        } else {
            Write-Host $_ -ForegroundColor White
        }
    }
} else {
    Write-Host "[WARNING] Cannot find ERRORLOG at $errorlogPath" -ForegroundColor Yellow
}

# ============================================================================
# STEP 4: Instant File Initialization Check
# ============================================================================
Write-Host ""
Write-Host "[STEP 4] Check Instant File Initialization" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Green
Write-Host ""

# Check if SQL service account has SE_MANAGE_VOLUME_NAME privilege
$sqlSvcAccount = (Get-WmiObject win32_service | Where-Object {$_.Name -eq 'MSSQLSERVER'}).StartName

Write-Host "SQL Service Account: $sqlSvcAccount" -ForegroundColor Cyan

# Check ERRORLOG for IFI status
$ifiStatus = Get-Content $errorlogPath | Select-String "Database Instant File Initialization" | Select-Object -Last 1

if ($ifiStatus) {
    Write-Host "IFI Status: $ifiStatus" -ForegroundColor White

    if ($ifiStatus -match 'disabled') {
        Write-Host "[WARNING] Instant File Initialization is DISABLED" -ForegroundColor Yellow
        Write-Host "  This causes SLOW TempDB startup on iSCSI storage!" -ForegroundColor Yellow
    } else {
        Write-Host "[OK] Instant File Initialization is enabled" -ForegroundColor Green
    }
}

# ============================================================================
# STEP 5: Memory Status
# ============================================================================
Write-Host ""
Write-Host "[STEP 5] Memory Status" -ForegroundColor Green
Write-Host "======================" -ForegroundColor Green
Write-Host ""

$os = Get-WmiObject Win32_OperatingSystem
$totalRAM = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
$freeRAM = [math]::Round($os.FreePhysicalMemory / 1MB, 2)

Write-Host "Total RAM: $totalRAM GB" -ForegroundColor Cyan
Write-Host "Free RAM:  $freeRAM GB" -ForegroundColor Cyan

if ($freeRAM -lt 4) {
    Write-Host "[WARNING] Low memory! SQL Server may struggle to start" -ForegroundColor Yellow
    Write-Host "  Check ERRORLOG for 'Failed to commit page exclusion bitmap' errors" -ForegroundColor Yellow
}

# ============================================================================
# RECOMMENDED ACTIONS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Recommended Actions" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[DIAGNOSIS]:" -ForegroundColor Yellow
Write-Host "  SQL Server is taking 4+ minutes to start due to:" -ForegroundColor White
Write-Host "    - TempDB initialization (8 files x 2GB = 16GB)" -ForegroundColor White
Write-Host "    - Slow iSCSI storage" -ForegroundColor White
Write-Host "    - Instant File Initialization disabled" -ForegroundColor White
Write-Host "    - Cluster PendingTimeout too short" -ForegroundColor White
Write-Host ""

Write-Host "[FIX #1]: Increase Cluster PendingTimeout (IMMEDIATE FIX)" -ForegroundColor Cyan
Write-Host "  Run these commands on Node1:" -ForegroundColor White
Write-Host ""
Write-Host "  # Stop SQL cluster group (stop restart loop):" -ForegroundColor Gray
Write-Host "  Stop-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Increase timeout to 10 minutes:" -ForegroundColor Gray
Write-Host "  Get-ClusterResource 'SQL Server' | Set-ClusterParameter -Name PendingTimeout -Value 600000" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Start SQL cluster group and WAIT 10 minutes:" -ForegroundColor Gray
Write-Host "  Start-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Monitor ERRORLOG in real-time:" -ForegroundColor Gray
Write-Host "  Get-Content 'C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG' -Wait -Tail 20" -ForegroundColor Gray
Write-Host ""

Write-Host "[FIX #2]: Enable Instant File Initialization (PERMANENT FIX)" -ForegroundColor Cyan
Write-Host "  After SQL is online, enable IFI to prevent future slow startups:" -ForegroundColor White
Write-Host ""
Write-Host "  # Grant SE_MANAGE_VOLUME_NAME privilege:" -ForegroundColor Gray
Write-Host "  secpol.msc -> Local Policies -> User Rights Assignment" -ForegroundColor Gray
Write-Host "    -> Perform volume maintenance tasks" -ForegroundColor Gray
Write-Host "    -> Add: $sqlSvcAccount" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Restart SQL to apply:" -ForegroundColor Gray
Write-Host "  Stop-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
Write-Host "  Start-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
Write-Host ""

Write-Host "[VERIFICATION]:" -ForegroundColor Cyan
Write-Host "  After SQL comes online, test connectivity:" -ForegroundColor White
Write-Host ""
Write-Host "  sqlcmd -S SQLFCI01 -Q `"SELECT @@SERVERNAME, @@VERSION`"" -ForegroundColor Gray
Write-Host ""
