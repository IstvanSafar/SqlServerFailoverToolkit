# Enable Instant File Initialization for SQL Server
# PERMANENT FIX for slow TempDB startup
# Run this on BOTH nodes after SQL is online

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Enable Instant File Initialization (IFI)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
Write-Host ""

Write-Host "[WHAT IS IFI?]:" -ForegroundColor Cyan
Write-Host "  Instant File Initialization allows SQL Server to skip" -ForegroundColor White
Write-Host "  zeroing out data files during creation/growth operations." -ForegroundColor White
Write-Host ""
Write-Host "  WITHOUT IFI: 16GB TempDB takes 3-4 minutes to initialize" -ForegroundColor Yellow
Write-Host "  WITH IFI:    16GB TempDB takes <10 seconds to initialize" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Check Current IFI Status
# ============================================================================
Write-Host "[STEP 1] Check Current IFI Status" -ForegroundColor Green
Write-Host "===================================" -ForegroundColor Green
Write-Host ""

$errorlogPath = "C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG"

if (Test-Path $errorlogPath) {
    $ifiStatus = Get-Content $errorlogPath | Select-String "Database Instant File Initialization" | Select-Object -Last 1

    if ($ifiStatus) {
        Write-Host "Current IFI Status:" -ForegroundColor Cyan
        Write-Host "  $ifiStatus" -ForegroundColor White
        Write-Host ""

        if ($ifiStatus -match 'enabled') {
            Write-Host "[OK] IFI is already enabled - no action needed!" -ForegroundColor Green
            exit 0
        } else {
            Write-Host "[INFO] IFI is currently DISABLED" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[WARNING] Cannot determine IFI status from ERRORLOG" -ForegroundColor Yellow
    }
}

Write-Host ""

# ============================================================================
# STEP 2: Get SQL Service Account
# ============================================================================
Write-Host "[STEP 2] Get SQL Service Account" -ForegroundColor Green
Write-Host "=================================" -ForegroundColor Green
Write-Host ""

$sqlService = Get-WmiObject win32_service | Where-Object {$_.Name -eq 'MSSQLSERVER'}

if ($sqlService) {
    $sqlSvcAccount = $sqlService.StartName
    Write-Host "[INFO] SQL Service Account: $sqlSvcAccount" -ForegroundColor Cyan
    Write-Host ""
} else {
    Write-Host "[ERROR] Cannot find MSSQLSERVER service!" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 3: Grant SE_MANAGE_VOLUME_NAME Privilege
# ============================================================================
Write-Host "[STEP 3] Grant SE_MANAGE_VOLUME_NAME Privilege" -ForegroundColor Green
Write-Host "===============================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] This privilege allows SQL Server to perform Instant File Initialization" -ForegroundColor Cyan
Write-Host ""

# Download and use ntrights.exe (Windows Server 2003 Resource Kit tool)
# OR use secedit.exe (built-in Windows tool)

Write-Host "[METHOD 1]: Using Group Policy Editor (GUI - Recommended for LAB)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Run: secpol.msc" -ForegroundColor White
Write-Host "  2. Navigate to:" -ForegroundColor White
Write-Host "     Local Policies -> User Rights Assignment" -ForegroundColor Gray
Write-Host "  3. Double-click:" -ForegroundColor White
Write-Host "     'Perform volume maintenance tasks'" -ForegroundColor Gray
Write-Host "  4. Click 'Add User or Group'" -ForegroundColor White
Write-Host "  5. Add: $sqlSvcAccount" -ForegroundColor Gray
Write-Host "  6. Click OK" -ForegroundColor White
Write-Host ""
Write-Host "  Press ENTER when done to continue..." -ForegroundColor Cyan
Read-Host

Write-Host ""
Write-Host "[METHOD 2]: Using secedit.exe (Command-line - For PRODUCTION automation)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Run these commands as Administrator:" -ForegroundColor White
Write-Host ""
Write-Host "  # Export current security policy:" -ForegroundColor Gray
Write-Host "  secedit /export /cfg C:\Temp\secpol.cfg" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Edit secpol.cfg - find line starting with:" -ForegroundColor Gray
Write-Host "  # SeManageVolumePrivilege = " -ForegroundColor Gray
Write-Host "  # Add: *S-1-5-80-...(SQL service account SID)" -ForegroundColor Gray
Write-Host ""
Write-Host "  # Import modified policy:" -ForegroundColor Gray
Write-Host "  secedit /configure /db secedit.sdb /cfg C:\Temp\secpol.cfg" -ForegroundColor Gray
Write-Host ""

# ============================================================================
# STEP 4: Verify Privilege Assignment
# ============================================================================
Write-Host "[STEP 4] Verify Privilege Assignment" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Exporting current security policy to verify..." -ForegroundColor Cyan

# Create temp directory if not exists
if (-not (Test-Path "C:\Temp")) {
    New-Item -Path "C:\Temp" -ItemType Directory -Force | Out-Null
}

try {
    secedit /export /cfg "C:\Temp\secpol-verify.cfg" /quiet

    $secPolicy = Get-Content "C:\Temp\secpol-verify.cfg" | Select-String "SeManageVolumePrivilege"

    if ($secPolicy) {
        Write-Host "[INFO] Current SeManageVolumePrivilege assignment:" -ForegroundColor Cyan
        Write-Host "  $secPolicy" -ForegroundColor White
        Write-Host ""

        # Check if SQL service account is included
        # Note: Domain accounts are stored as SIDs in security policy
        # This is just informational - full verification requires SID lookup

        Write-Host "[INFO] If you see your SQL service account SID above, privilege is granted" -ForegroundColor Cyan
    } else {
        Write-Host "[WARNING] Cannot find SeManageVolumePrivilege in security policy" -ForegroundColor Yellow
    }

    Remove-Item "C:\Temp\secpol-verify.cfg" -Force -ErrorAction SilentlyContinue
} catch {
    Write-Host "[WARNING] Cannot verify privilege assignment" -ForegroundColor Yellow
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 5: Restart SQL Server to Apply
# ============================================================================
Write-Host "[STEP 5] Restart SQL Server to Apply IFI" -ForegroundColor Green
Write-Host "=========================================" -ForegroundColor Green
Write-Host ""

Write-Host "[WARNING] This will restart SQL Server!" -ForegroundColor Yellow
Write-Host "[WARNING] All connections will be dropped!" -ForegroundColor Yellow
Write-Host ""

$confirmation = Read-Host "Restart SQL Server now? (yes/no)"

if ($confirmation -ne 'yes') {
    Write-Host ""
    Write-Host "[INFO] Skipping restart - you must restart manually later:" -ForegroundColor Cyan
    Write-Host "  Stop-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
    Write-Host "  Start-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor Gray
    Write-Host ""
    exit 0
}

Write-Host ""
Write-Host "[INFO] Stopping SQL Server cluster group..." -ForegroundColor Cyan

try {
    Stop-ClusterGroup "SQL Server (MSSQLSERVER)" -ErrorAction Stop
    Write-Host "[OK] SQL Server stopped" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to stop SQL Server!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""
Start-Sleep -Seconds 5

Write-Host "[INFO] Starting SQL Server cluster group..." -ForegroundColor Cyan
Write-Host "[INFO] With IFI enabled, startup should be MUCH faster (30-60 seconds)!" -ForegroundColor Green
Write-Host ""

try {
    Start-ClusterGroup "SQL Server (MSSQLSERVER)" -ErrorAction Stop
    Write-Host "[OK] SQL Server start initiated" -ForegroundColor Green
} catch {
    Write-Host "[ERROR] Failed to start SQL Server!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "[INFO] Waiting for SQL Server to come online..." -ForegroundColor Cyan

# Wait up to 2 minutes (should be enough with IFI)
$maxWait = 120
$elapsed = 0

while ($elapsed -lt $maxWait) {
    Start-Sleep -Seconds 10
    $elapsed += 10

    $clusterGroup = Get-ClusterGroup "SQL Server (MSSQLSERVER)"

    Write-Host "  [$elapsed sec] State: $($clusterGroup.State)" -ForegroundColor Cyan

    if ($clusterGroup.State -eq "Online") {
        Write-Host ""
        Write-Host "[OK] SQL Server is ONLINE!" -ForegroundColor Green
        break
    } elseif ($clusterGroup.State -eq "Failed") {
        Write-Host ""
        Write-Host "[ERROR] SQL Server failed to start!" -ForegroundColor Red
        exit 1
    }
}

Write-Host ""

# ============================================================================
# STEP 6: Verify IFI is Enabled
# ============================================================================
Write-Host "[STEP 6] Verify IFI is Enabled" -ForegroundColor Green
Write-Host "===============================" -ForegroundColor Green
Write-Host ""

Start-Sleep -Seconds 5  # Let ERRORLOG populate

Write-Host "[INFO] Checking ERRORLOG for IFI status..." -ForegroundColor Cyan

$ifiStatusNew = Get-Content $errorlogPath | Select-String "Database Instant File Initialization" | Select-Object -Last 1

if ($ifiStatusNew) {
    Write-Host "New IFI Status:" -ForegroundColor Cyan
    Write-Host "  $ifiStatusNew" -ForegroundColor White
    Write-Host ""

    if ($ifiStatusNew -match 'enabled') {
        Write-Host "[OK] IFI is NOW ENABLED!" -ForegroundColor Green
        Write-Host "[OK] SQL Server startup will be MUCH faster from now on!" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] IFI still shows as disabled" -ForegroundColor Yellow
        Write-Host "[WARNING] Verify you granted the privilege to the correct account" -ForegroundColor Yellow
    }
}

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  IFI Configuration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
Write-Host "  Run this script on BOTH nodes (Node1 and Node2)!" -ForegroundColor White
Write-Host ""

Write-Host "[BENEFITS]:" -ForegroundColor Cyan
Write-Host "  - SQL Server startup: 4+ minutes -> 30-60 seconds" -ForegroundColor White
Write-Host "  - TempDB initialization: 3-4 min -> <10 seconds" -ForegroundColor White
Write-Host "  - Data file growth: Much faster" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEP]:" -ForegroundColor Cyan
Write-Host "  Test failover to ensure fast startup on both nodes:" -ForegroundColor White
Write-Host ""
Write-Host "  Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node SQLNODE02" -ForegroundColor Gray
Write-Host "  # Should come online in <1 minute now!" -ForegroundColor Gray
Write-Host ""
