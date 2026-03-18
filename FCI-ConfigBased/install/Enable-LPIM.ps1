<#
.SYNOPSIS
    Enables Lock Pages in Memory (LPIM) for SQL Server service account.

.DESCRIPTION
    Grants SeLockedMemoryPrivilege (Lock pages in memory) to SQL Server
    service account. This prevents SQL Server memory from being paged out
    to disk, improving performance under memory pressure.

    WHEN TO USE:
    - Physical servers with large memory (>64 GB)
    - High memory pressure environments
    - When paging is observed

    WHEN NOT TO USE (config default: False):
    - VMware/Hyper-V with memory reservation (hypervisor prevents paging)
    - Small memory configurations (<32 GB)
    - Virtual environments with dynamic memory

    Run this on BOTH cluster nodes after SQL Server installation.

.PARAMETER Force
    Skip confirmation prompts

.EXAMPLE
    .\Enable-LPIM.ps1
    Interactive mode with confirmations

.EXAMPLE
    .\Enable-LPIM.ps1 -Force
    Automated mode (for scripting)

.NOTES
    Author: István Sáfár
    Date: 2025-12-22
    Prerequisites:
    - SQL Server installed
    - Run on each cluster node
    - Local Administrator rights
    - Requires SQL Server restart to take effect
#>

[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Enable Lock Pages in Memory (LPIM)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT NODE]: $env:COMPUTERNAME" -ForegroundColor Yellow
Write-Host ""

# ============================================================================
# CHECK CONFIG: Should LPIM be enabled?
# ============================================================================
Write-Host "[CONFIG] Reading configuration..." -ForegroundColor Cyan
$Config = Get-Config

$enableLPIM = Get-ConfigValue -Config $Config -Section "WindowsServer" -Key "EnableLockPagesInMemory" -Default "False"

if ($enableLPIM -eq "False" -or $enableLPIM -eq "0") {
    Write-Host ""
    Write-Host "[INFO] Lock Pages in Memory is DISABLED in config.ini" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  Config setting: [WindowsServer]" -ForegroundColor Gray
    Write-Host "                  EnableLockPagesInMemory=False" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[WHY DISABLED?]:" -ForegroundColor Cyan
    Write-Host "  - You're using VMware/Hyper-V with memory reservation" -ForegroundColor White
    Write-Host "  - Memory reservation prevents paging at hypervisor level" -ForegroundColor White
    Write-Host "  - LPIM provides minimal benefit in virtualized environments" -ForegroundColor White
    Write-Host ""
    Write-Host "[WHEN TO ENABLE?]:" -ForegroundColor Cyan
    Write-Host "  - Physical servers" -ForegroundColor White
    Write-Host "  - Large memory configurations (>64 GB)" -ForegroundColor White
    Write-Host "  - Observed paging/memory pressure issues" -ForegroundColor White
    Write-Host ""

    if (-not $Force) {
        $override = Read-Host "Enable LPIM anyway? (Type 'YES' to override config)"

        if ($override -ne 'YES') {
            Write-Host ""
            Write-Host "[SKIPPED] LPIM not enabled (config setting respected)" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "[INFO] To enable LPIM in the future:" -ForegroundColor Cyan
            Write-Host "  1. Edit config.ini: EnableLockPagesInMemory=True" -ForegroundColor White
            Write-Host "  2. Re-run this script" -ForegroundColor White
            Write-Host ""
            exit 0
        }

        Write-Host ""
        Write-Host "[WARNING] Overriding config.ini setting!" -ForegroundColor Yellow
        Write-Host ""
    }
}

Write-Host "[OK] Lock Pages in Memory will be enabled" -ForegroundColor Green
Write-Host ""

# ============================================================================
# WHAT IS LPIM?
# ============================================================================
Write-Host "[WHAT IS LPIM?]:" -ForegroundColor Cyan
Write-Host "  Lock Pages in Memory (LPIM) prevents the Windows operating" -ForegroundColor White
Write-Host "  system from paging SQL Server memory to disk." -ForegroundColor White
Write-Host ""
Write-Host "  WITHOUT LPIM: SQL memory can be paged out under memory pressure" -ForegroundColor Yellow
Write-Host "                (causes severe performance degradation)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  WITH LPIM:    SQL memory stays in physical RAM" -ForegroundColor Green
Write-Host "                (consistent performance under load)" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Check if LPIM is already enabled
# ============================================================================
Write-Host "[STEP 1] Check Current LPIM Status" -ForegroundColor Green
Write-Host "===================================" -ForegroundColor Green
Write-Host ""

# Check SQL Server ERRORLOG for locked pages message
$sqlInstances = @("MSSQLSERVER", "MSSQL`$*")
$errorlogPath = $null

foreach ($instance in $sqlInstances) {
    $testPath = "C:\Program Files\Microsoft SQL Server\MSSQL*.${instance}\MSSQL\Log\ERRORLOG"
    $found = Get-ChildItem $testPath -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($found) {
        $errorlogPath = $found.FullName
        break
    }
}

if ($errorlogPath -and (Test-Path $errorlogPath)) {
    Write-Host "[INFO] Checking SQL ERRORLOG: $errorlogPath" -ForegroundColor Cyan

    # Look for "locked pages" message
    $lpimStatus = Get-Content $errorlogPath | Select-String "locked pages" | Select-Object -Last 1

    if ($lpimStatus) {
        Write-Host "[INFO] Current LPIM Status:" -ForegroundColor Cyan
        Write-Host "  $lpimStatus" -ForegroundColor White
        Write-Host ""

        if ($lpimStatus -match 'enabled|allocated') {
            Write-Host "[OK] LPIM is already enabled - no action needed!" -ForegroundColor Green
            Write-Host ""
            Write-Host "[INFO] SQL Server is using locked pages in memory" -ForegroundColor Green
            exit 0
        } else {
            Write-Host "[INFO] LPIM is currently DISABLED" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[WARNING] Cannot determine LPIM status from ERRORLOG" -ForegroundColor Yellow
        Write-Host "[INFO] Will proceed with configuration" -ForegroundColor Cyan
    }
} else {
    Write-Host "[WARNING] SQL ERRORLOG not found - cannot check current status" -ForegroundColor Yellow
    Write-Host "[INFO] Will proceed with configuration" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# STEP 2: Get SQL Service Account
# ============================================================================
Write-Host "[STEP 2] Get SQL Service Account" -ForegroundColor Green
Write-Host "=================================" -ForegroundColor Green
Write-Host ""

# Try MSSQLSERVER first, then look for other instances
$sqlService = Get-WmiObject win32_service | Where-Object {$_.Name -like 'MSSQL*' -and $_.Name -notlike '*Agent*'} | Select-Object -First 1

if ($sqlService) {
    $sqlSvcAccount = $sqlService.StartName
    Write-Host "[INFO] SQL Service Name:    $($sqlService.Name)" -ForegroundColor Cyan
    Write-Host "[INFO] SQL Service Account: $sqlSvcAccount" -ForegroundColor Cyan
    Write-Host ""

    # Validate account format
    if ($sqlSvcAccount -like 'NT SERVICE\*' -or $sqlSvcAccount -eq 'LocalSystem') {
        Write-Host "[WARNING] SQL is running as a local account: $sqlSvcAccount" -ForegroundColor Yellow
        Write-Host "[INFO] LPIM can still be granted to this account" -ForegroundColor Cyan
        Write-Host ""
    } elseif ($sqlSvcAccount -like '*\*') {
        Write-Host "[OK] SQL is running as a domain account" -ForegroundColor Green
        Write-Host ""
    } else {
        Write-Host "[WARNING] Unexpected account format: $sqlSvcAccount" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[ERROR] Cannot find SQL Server service!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] Ensure SQL Server is installed before running this script" -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 3: Grant SeLockedMemoryPrivilege
# ============================================================================
Write-Host "[STEP 3] Grant Lock Pages in Memory Privilege" -ForegroundColor Green
Write-Host "==============================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] This privilege (SeLockedMemoryPrivilege) allows SQL Server" -ForegroundColor Cyan
Write-Host "       to lock pages in physical memory (prevent paging)" -ForegroundColor Cyan
Write-Host ""

Write-Host "[METHOD 1]: Using Group Policy Editor (GUI - Recommended)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Run: secpol.msc" -ForegroundColor White
Write-Host "  2. Navigate to:" -ForegroundColor White
Write-Host "     Local Policies -> User Rights Assignment" -ForegroundColor Gray
Write-Host "  3. Double-click:" -ForegroundColor White
Write-Host "     'Lock pages in memory'" -ForegroundColor Gray
Write-Host "  4. Click 'Add User or Group'" -ForegroundColor White
Write-Host "  5. Add: $sqlSvcAccount" -ForegroundColor Gray
Write-Host "  6. Click OK, then OK again" -ForegroundColor White
Write-Host ""

if (-not $Force) {
    Write-Host "  Press ENTER when done to continue..." -ForegroundColor Cyan
    Read-Host
}

Write-Host ""
Write-Host "[METHOD 2]: Using PowerShell (Automated)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Attempting automated configuration via secedit..." -ForegroundColor Cyan
Write-Host ""

# Create temp directory
if (-not (Test-Path "C:\Temp")) {
    New-Item -Path "C:\Temp" -ItemType Directory -Force | Out-Null
}

try {
    # Export current security policy
    $secpolPath = "C:\Temp\secpol_lpim.cfg"
    secedit /export /cfg $secpolPath /quiet | Out-Null

    if (Test-Path $secpolPath) {
        Write-Host "  [OK] Exported current security policy" -ForegroundColor Green

        # Read current policy
        $secpolContent = Get-Content $secpolPath

        # Find SeLockedMemoryPrivilege line
        $lpimLine = $secpolContent | Where-Object { $_ -match '^SeLockedMemoryPrivilege\s*=' }

        # Get account SID
        if ($sqlSvcAccount -like 'NT SERVICE\*') {
            # NT SERVICE accounts use well-known SIDs
            $accountSID = "*$($sqlSvcAccount.Replace('\', '-'))"
        } elseif ($sqlSvcAccount -eq 'LocalSystem') {
            $accountSID = "*S-1-5-18"
        } else {
            # Domain account - get SID
            try {
                $ntAccount = New-Object System.Security.Principal.NTAccount($sqlSvcAccount)
                $sid = $ntAccount.Translate([System.Security.Principal.SecurityIdentifier])
                $accountSID = "*$($sid.Value)"
            } catch {
                Write-Host "  [WARNING] Cannot resolve account SID automatically" -ForegroundColor Yellow
                Write-Host "  [INFO] Please use METHOD 1 (GUI) instead" -ForegroundColor Yellow
                $accountSID = $null
            }
        }

        if ($accountSID) {
            # Modify security policy
            $newContent = @()
            $modified = $false

            foreach ($line in $secpolContent) {
                if ($line -match '^SeLockedMemoryPrivilege\s*=') {
                    # Add account to existing line
                    if ($line -notlike "*$accountSID*") {
                        $newLine = $line.TrimEnd() + ",$accountSID"
                        $newContent += $newLine
                        $modified = $true
                        Write-Host "  [OK] Added $sqlSvcAccount to SeLockedMemoryPrivilege" -ForegroundColor Green
                    } else {
                        $newContent += $line
                        Write-Host "  [INFO] $sqlSvcAccount already in SeLockedMemoryPrivilege" -ForegroundColor Cyan
                    }
                } else {
                    $newContent += $line
                }
            }

            # If SeLockedMemoryPrivilege line doesn't exist, add it
            if (-not ($secpolContent | Where-Object { $_ -match '^SeLockedMemoryPrivilege' })) {
                # Find [Privilege Rights] section
                for ($i = 0; $i -lt $newContent.Count; $i++) {
                    if ($newContent[$i] -match '^\[Privilege Rights\]') {
                        $newContent = $newContent[0..$i] + "SeLockedMemoryPrivilege = $accountSID" + $newContent[($i+1)..($newContent.Count-1)]
                        $modified = $true
                        Write-Host "  [OK] Created SeLockedMemoryPrivilege entry" -ForegroundColor Green
                        break
                    }
                }
            }

            if ($modified) {
                # Save modified policy
                Set-Content -Path $secpolPath -Value $newContent -Encoding Unicode

                # Import modified policy
                Write-Host "  [INFO] Applying security policy changes..." -ForegroundColor Cyan
                secedit /configure /db secedit.sdb /cfg $secpolPath /quiet | Out-Null

                Write-Host "  [OK] Security policy updated successfully" -ForegroundColor Green
            }
        }

        # Cleanup
        Remove-Item $secpolPath -Force -ErrorAction SilentlyContinue

    } else {
        Write-Host "  [WARNING] Could not export security policy" -ForegroundColor Yellow
        Write-Host "  [INFO] Please use METHOD 1 (GUI) instead" -ForegroundColor Yellow
    }

} catch {
    Write-Host "  [WARNING] Automated configuration failed: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "  [INFO] Please use METHOD 1 (GUI) instead" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 4: Verify Privilege Assignment
# ============================================================================
Write-Host "[STEP 4] Verify Privilege Assignment" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Exporting current security policy to verify..." -ForegroundColor Cyan

try {
    $verifyPath = "C:\Temp\secpol-verify.cfg"
    secedit /export /cfg $verifyPath /quiet | Out-Null

    $lpimPolicy = Get-Content $verifyPath | Select-String "SeLockedMemoryPrivilege"

    if ($lpimPolicy) {
        Write-Host "[INFO] Current SeLockedMemoryPrivilege assignment:" -ForegroundColor Cyan
        Write-Host "  $lpimPolicy" -ForegroundColor White
        Write-Host ""
        Write-Host "[INFO] Accounts/Groups with Lock Pages in Memory privilege:" -ForegroundColor Cyan

        # Parse SIDs and resolve to names
        $sids = ($lpimPolicy -split '=')[1] -split ',' | ForEach-Object { $_.Trim().TrimStart('*') }

        foreach ($sid in $sids) {
            if ($sid) {
                try {
                    if ($sid -like 'S-1-*') {
                        $sidObj = New-Object System.Security.Principal.SecurityIdentifier($sid)
                        $account = $sidObj.Translate([System.Security.Principal.NTAccount])
                        Write-Host "  - $($account.Value) (SID: $sid)" -ForegroundColor White
                    } else {
                        Write-Host "  - $sid" -ForegroundColor White
                    }
                } catch {
                    Write-Host "  - $sid (cannot resolve)" -ForegroundColor Gray
                }
            }
        }

        Write-Host ""
    } else {
        Write-Host "[WARNING] SeLockedMemoryPrivilege not found in security policy" -ForegroundColor Yellow
        Write-Host "[ACTION] Please verify using secpol.msc (METHOD 1)" -ForegroundColor Yellow
    }

    Remove-Item $verifyPath -Force -ErrorAction SilentlyContinue

} catch {
    Write-Host "[WARNING] Cannot verify privilege assignment" -ForegroundColor Yellow
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 5: Restart SQL Server to Apply
# ============================================================================
Write-Host "[STEP 5] Restart SQL Server to Apply LPIM" -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green
Write-Host ""

Write-Host "[WARNING] SQL Server must be restarted for LPIM to take effect!" -ForegroundColor Yellow
Write-Host "[WARNING] All connections will be dropped!" -ForegroundColor Yellow
Write-Host ""

if (-not $Force) {
    $confirmation = Read-Host "Restart SQL Server now? (yes/no)"

    if ($confirmation -ne 'yes') {
        Write-Host ""
        Write-Host "[INFO] Skipping restart - you must restart manually later:" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  For FCI (cluster resource):" -ForegroundColor Yellow
        Write-Host "    Stop-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
        Write-Host "    Start-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
        Write-Host ""
        Write-Host "  For standalone instance:" -ForegroundColor Yellow
        Write-Host "    Restart-Service MSSQLSERVER" -ForegroundColor White
        Write-Host ""
        Write-Host "[IMPORTANT] LPIM will NOT be active until SQL Server is restarted!" -ForegroundColor Yellow
        Write-Host ""
        exit 0
    }
}

Write-Host ""

# Try cluster restart first (FCI), fallback to standalone restart
try {
    Write-Host "[INFO] Attempting cluster-aware restart (FCI)..." -ForegroundColor Cyan

    $clusterGroup = Get-ClusterGroup "SQL Server ($($sqlService.Name.Replace('MSSQL$','')))" -ErrorAction SilentlyContinue

    if ($clusterGroup) {
        Write-Host "[INFO] Stopping SQL Server cluster group..." -ForegroundColor Cyan
        Stop-ClusterGroup $clusterGroup.Name -ErrorAction Stop
        Write-Host "[OK] SQL Server stopped" -ForegroundColor Green

        Start-Sleep -Seconds 5

        Write-Host "[INFO] Starting SQL Server cluster group..." -ForegroundColor Cyan
        Start-ClusterGroup $clusterGroup.Name -ErrorAction Stop
        Write-Host "[OK] SQL Server started" -ForegroundColor Green

        # Wait for online state
        $maxWait = 120
        $elapsed = 0

        while ($elapsed -lt $maxWait) {
            Start-Sleep -Seconds 10
            $elapsed += 10

            $clusterGroup = Get-ClusterGroup $clusterGroup.Name

            Write-Host "  [$elapsed sec] State: $($clusterGroup.State)" -ForegroundColor Cyan

            if ($clusterGroup.State -eq "Online") {
                Write-Host "[OK] SQL Server is ONLINE!" -ForegroundColor Green
                break
            } elseif ($clusterGroup.State -eq "Failed") {
                Write-Host "[ERROR] SQL Server failed to start!" -ForegroundColor Red
                break
            }
        }
    } else {
        # Not a cluster, restart standalone service
        Write-Host "[INFO] Not a cluster resource, restarting standalone service..." -ForegroundColor Cyan
        Restart-Service $sqlService.Name -Force -ErrorAction Stop
        Write-Host "[OK] SQL Server restarted" -ForegroundColor Green
    }

} catch {
    Write-Host "[ERROR] Failed to restart SQL Server!" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION] Restart SQL Server manually and verify LPIM is active" -ForegroundColor Yellow
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 6: Verify LPIM is Active
# ============================================================================
Write-Host "[STEP 6] Verify LPIM is Active" -ForegroundColor Green
Write-Host "===============================" -ForegroundColor Green
Write-Host ""

Start-Sleep -Seconds 10  # Let ERRORLOG populate

Write-Host "[INFO] Checking ERRORLOG for locked pages message..." -ForegroundColor Cyan

if ($errorlogPath -and (Test-Path $errorlogPath)) {
    $lpimStatusNew = Get-Content $errorlogPath | Select-String "locked pages" | Select-Object -Last 1

    if ($lpimStatusNew) {
        Write-Host "[INFO] New LPIM Status:" -ForegroundColor Cyan
        Write-Host "  $lpimStatusNew" -ForegroundColor White
        Write-Host ""

        if ($lpimStatusNew -match 'enabled|allocated') {
            Write-Host "[OK] LPIM is NOW ACTIVE!" -ForegroundColor Green
            Write-Host "[OK] SQL Server is using locked pages in memory!" -ForegroundColor Green
        } else {
            Write-Host "[WARNING] LPIM still not active" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
            Write-Host "  1. Verify privilege was granted to correct account (secpol.msc)" -ForegroundColor White
            Write-Host "  2. Check SQL Server was restarted (not just service, but full restart)" -ForegroundColor White
            Write-Host "  3. For FCI, ensure failover completed successfully" -ForegroundColor White
            Write-Host "  4. Check Windows Event Log for privilege errors" -ForegroundColor White
        }
    } else {
        Write-Host "[WARNING] Cannot find locked pages message in ERRORLOG" -ForegroundColor Yellow
        Write-Host "[INFO] Check ERRORLOG manually for LPIM status" -ForegroundColor Cyan
    }
} else {
    Write-Host "[WARNING] Cannot access ERRORLOG - verify manually" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  LPIM Configuration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
Write-Host "  Run this script on BOTH cluster nodes (Node1 and Node2)!" -ForegroundColor White
Write-Host "  LPIM is a LOCAL machine setting, not cluster-wide!" -ForegroundColor White
Write-Host ""

Write-Host "[BENEFITS]:" -ForegroundColor Cyan
Write-Host "  - SQL Server memory protected from paging" -ForegroundColor White
Write-Host "  - Consistent performance under memory pressure" -ForegroundColor White
Write-Host "  - Reduced I/O from paging operations" -ForegroundColor White
Write-Host ""

Write-Host "[VERIFICATION]:" -ForegroundColor Cyan
Write-Host "  Check SQL ERRORLOG for message:" -ForegroundColor White
Write-Host "    'Using locked pages in the memory manager'" -ForegroundColor Gray
Write-Host ""
Write-Host "  Or run query in SQL Server Management Studio:" -ForegroundColor White
Write-Host "    SELECT * FROM sys.dm_os_process_memory" -ForegroundColor Gray
Write-Host "    -- Look for locked_page_allocations_kb > 0" -ForegroundColor Gray
Write-Host ""

Write-Host "[NEXT STEP]:" -ForegroundColor Cyan
Write-Host "  Test failover to verify LPIM works on both nodes:" -ForegroundColor White
Write-Host ""
Write-Host "  Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node SQLNODE02" -ForegroundColor Gray
Write-Host "  # Check ERRORLOG on Node2 for locked pages message" -ForegroundColor Gray
Write-Host ""
