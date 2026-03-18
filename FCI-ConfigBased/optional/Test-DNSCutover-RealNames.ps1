<#
.SYNOPSIS
    DNS Cutover Test - Using REAL Server Names (OLDSQLFCI)

.DESCRIPTION
    This script tests DNS cutover using the actual production server names:
    - OLD SQL: OLDSQLFCI (192.168.1.111) - standalone SQL Server
    - NEW FCI: SQLFCI01 (192.168.1.14) - new clustered FCI

    This is a REAL test - it will actually switch the OLDSQLFCI DNS record!
    Use this in LAB environment to practice the exact production procedure.

.PARAMETER Mode
    Test mode:
    - PreCheck: Verify current state only (safe)
    - FullTest: Perform complete cutover test (switches DNS!)
    - Rollback: Roll back to old IP

.EXAMPLE
    .\Test-DNSCutover-RealNames.ps1 -Mode PreCheck
    # Check current DNS and SQL connectivity

.EXAMPLE
    .\Test-DNSCutover-RealNames.ps1 -Mode FullTest
    # Perform full cutover test (switches DNS to new FCI)

.EXAMPLE
    .\Test-DNSCutover-RealNames.ps1 -Mode Rollback
    # Roll back DNS to old SQL Server

.NOTES
    Author: István Sáfár
    Date: 2025-02-03
    Run on: LAB-DC or any domain-joined machine with DNS admin rights
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('PreCheck', 'FullTest', 'Rollback')]
    [string]$Mode
)

$ErrorActionPreference = "Stop"

# ============================================================================
# CONFIGURATION (from your actual LAB environment)
# ============================================================================
$OLD_SQL_NAME = "OLDSQLFCI"
$OLD_SQL_IP = "x.x.x.OLD"

$NEW_FCI_NAME = "SQLCLUSTER01"
$NEW_FCI_IP = "x.x.x.NEW"

$DOMAIN = "corp.local"
$DC_NAME = "FCIDC01"
$DC_IP = "x.x.x.DC"

# ============================================================================
# Check SQL Tools Availability
# ============================================================================
$hasPowerShellModule = $false
$hasSqlCmd = $false

if (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue) {
    $hasPowerShellModule = $true
}

if (Get-Command sqlcmd -ErrorAction SilentlyContinue) {
    $hasSqlCmd = $true
}

if (-not $hasPowerShellModule -and -not $hasSqlCmd) {
    Write-Host ""
    Write-Host "[WARNING] SQL Server tools not found!" -ForegroundColor Red
    Write-Host ""
    Write-Host "This script requires either:" -ForegroundColor Yellow
    Write-Host "  1. SqlServer PowerShell module (Invoke-Sqlcmd)" -ForegroundColor White
    Write-Host "  2. sqlcmd.exe (SQL Server Client Tools)" -ForegroundColor White
    Write-Host ""
    Write-Host "[SOLUTION] Install SqlServer PowerShell module:" -ForegroundColor Cyan
    Write-Host "  .\Install-SqlServerModule.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "Or install SQL Server Management Studio (includes both)" -ForegroundColor Cyan
    Write-Host ""
    exit 1
}

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================
function Write-Header {
    param([string]$Title)
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
}

function Test-DNSResolution {
    param([string]$Name, [string]$ExpectedIP = $null)

    Write-Host "[TEST] DNS Resolution: $Name.$DOMAIN" -ForegroundColor Cyan
    try {
        $result = Resolve-DnsName -Name "$Name.$DOMAIN" -Type A -ErrorAction Stop
        $actualIP = $result.IPAddress

        Write-Host "  Resolved to: $actualIP" -ForegroundColor White

        if ($ExpectedIP) {
            if ($actualIP -eq $ExpectedIP) {
                Write-Host "  [OK] Matches expected IP: $ExpectedIP" -ForegroundColor Green
                return $true
            } else {
                Write-Host "  [WARNING] Expected: $ExpectedIP" -ForegroundColor Yellow
                return $false
            }
        }
        return $true
    } catch {
        Write-Host "  [ERROR] DNS resolution failed: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Test-SQLConnection {
    param([string]$ServerName, [string]$ExpectedServerName = $null)

    Write-Host "[TEST] SQL Connection: $ServerName.$DOMAIN" -ForegroundColor Cyan

    # Try using Invoke-Sqlcmd first (if SqlServer module available)
    $usePowerShell = $false
    if (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue) {
        $usePowerShell = $true
    }

    try {
        if ($usePowerShell) {
            # Use Invoke-Sqlcmd (PowerShell)
            # Note: TrustServerCertificate is required in LAB with self-signed certificates
            $query = "SELECT @@SERVERNAME AS ServerName, @@VERSION AS Version"
            $result = Invoke-Sqlcmd -ServerInstance "$ServerName.$DOMAIN" -Query $query -ConnectionTimeout 10 -TrustServerCertificate -ErrorAction Stop

            Write-Host "  [OK] Connection successful!" -ForegroundColor Green
            Write-Host "  Server Name: $($result.ServerName)" -ForegroundColor White

            # Show SQL Server version (first line only)
            $versionFirstLine = ($result.Version -split "`n")[0]
            Write-Host "  Version: $versionFirstLine" -ForegroundColor Gray

            if ($ExpectedServerName) {
                if ($result.ServerName -eq $ExpectedServerName) {
                    Write-Host "  [OK] Connected to expected server" -ForegroundColor Green
                    return $true
                } else {
                    Write-Host "  [WARNING] Expected server: $ExpectedServerName" -ForegroundColor Yellow
                    Write-Host "  [WARNING] Actually connected to: $($result.ServerName)" -ForegroundColor Yellow
                    return $false
                }
            }
            return $true
        } else {
            # Fallback to sqlcmd.exe
            Write-Host "  [INFO] Using sqlcmd.exe (SqlServer module not available)" -ForegroundColor Gray

            # Note: -C flag trusts server certificate (required for self-signed certs in LAB)
            $query = "SELECT @@SERVERNAME AS ServerName"
            $output = & sqlcmd -S "$ServerName.$DOMAIN" -Q $query -W -h-1 -b -C 2>&1

            if ($LASTEXITCODE -eq 0) {
                # Parse output (remove whitespace)
                $serverNameResult = ($output | Where-Object { $_ -match '\S' } | Select-Object -First 1).Trim()

                Write-Host "  [OK] Connection successful!" -ForegroundColor Green
                Write-Host "  Server Name: $serverNameResult" -ForegroundColor White

                if ($ExpectedServerName) {
                    if ($serverNameResult -eq $ExpectedServerName) {
                        Write-Host "  [OK] Connected to expected server" -ForegroundColor Green
                        return $true
                    } else {
                        Write-Host "  [WARNING] Expected server: $ExpectedServerName" -ForegroundColor Yellow
                        Write-Host "  [WARNING] Actually connected to: $serverNameResult" -ForegroundColor Yellow
                        return $false
                    }
                }
                return $true
            } else {
                Write-Host "  [ERROR] sqlcmd failed with exit code: $LASTEXITCODE" -ForegroundColor Red
                Write-Host "  Output: $output" -ForegroundColor Gray
                return $false
            }
        }
    } catch {
        Write-Host "  [ERROR] SQL connection failed: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Invoke-DNSSwitch {
    param([string]$DNSName, [string]$NewIP, [string]$Description)

    Write-Header "DNS SWITCH: $Description"

    Write-Host "[ACTION] Switching DNS record..." -ForegroundColor Yellow
    Write-Host "  DNS Name: $DNSName.$DOMAIN" -ForegroundColor White
    Write-Host "  New IP:   $NewIP" -ForegroundColor White
    Write-Host ""

    $confirm = Read-Host "Type 'YES' to proceed"
    if ($confirm -ne 'YES') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        return $false
    }

    try {
        # Check if running on DC
        $computerName = $env:COMPUTERNAME
        if ($computerName -eq $DC_NAME) {
            Write-Host "[INFO] Running on DC, using local DNS cmdlets..." -ForegroundColor Cyan

            Import-Module DnsServer -ErrorAction Stop

            $oldRecord = Get-DnsServerResourceRecord -ZoneName $DOMAIN -Name $DNSName -RRType A -ErrorAction Stop
            $newRecord = $oldRecord.Clone()
            $newRecord.RecordData.IPv4Address = [System.Net.IPAddress]::Parse($NewIP)
            Set-DnsServerResourceRecord -ZoneName $DOMAIN -OldInputObject $oldRecord -NewInputObject $newRecord -ErrorAction Stop

        } else {
            Write-Host "[INFO] Not on DC, running command remotely on $DC_NAME..." -ForegroundColor Cyan

            Invoke-Command -ComputerName $DC_NAME -ScriptBlock {
                param($DnsName, $NewIpAddress, $DomainZone)

                Import-Module DnsServer
                $old = Get-DnsServerResourceRecord -ZoneName $DomainZone -Name $DnsName -RRType A
                $new = $old.Clone()
                $new.RecordData.IPv4Address = [System.Net.IPAddress]::Parse($NewIpAddress)
                Set-DnsServerResourceRecord -ZoneName $DomainZone -OldInputObject $old -NewInputObject $new
            } -ArgumentList $DNSName, $NewIP, $DOMAIN -ErrorAction Stop
        }

        Write-Host "[OK] DNS record updated successfully!" -ForegroundColor Green
        Write-Host ""

        # Flush local DNS cache
        Write-Host "[INFO] Flushing local DNS cache..." -ForegroundColor Cyan
        ipconfig /flushdns | Out-Null
        Write-Host "[OK] DNS cache flushed" -ForegroundColor Green

        # Wait for propagation
        Write-Host "[INFO] Waiting 5 seconds for DNS propagation..." -ForegroundColor Cyan
        Start-Sleep -Seconds 5

        return $true

    } catch {
        Write-Host "[ERROR] DNS switch failed: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

# ============================================================================
# MAIN LOGIC
# ============================================================================

Write-Header "DNS Cutover Test - Real Server Names (LAB)"

Write-Host "[CONFIGURATION]:" -ForegroundColor Cyan
Write-Host "  OLD SQL:  $OLD_SQL_NAME ($OLD_SQL_IP)" -ForegroundColor White
Write-Host "  NEW FCI:  $NEW_FCI_NAME ($NEW_FCI_IP)" -ForegroundColor White
Write-Host "  Domain:   $DOMAIN" -ForegroundColor White
Write-Host "  DC:       $DC_NAME ($DC_IP)" -ForegroundColor White
Write-Host ""

# ============================================================================
# MODE: PRECHECK
# ============================================================================
if ($Mode -eq 'PreCheck') {
    Write-Header "MODE: Pre-Check (Safe - No Changes)"

    Write-Host "[PHASE 1] Testing OLD SQL Server" -ForegroundColor Yellow
    Write-Host ""
    $dns1 = Test-DNSResolution -Name $OLD_SQL_NAME -ExpectedIP $OLD_SQL_IP
    Write-Host ""
    $sql1 = Test-SQLConnection -ServerName $OLD_SQL_NAME -ExpectedServerName $OLD_SQL_NAME
    Write-Host ""

    Write-Host "[PHASE 2] Testing NEW FCI" -ForegroundColor Yellow
    Write-Host ""
    $dns2 = Test-DNSResolution -Name $NEW_FCI_NAME -ExpectedIP $NEW_FCI_IP
    Write-Host ""
    $sql2 = Test-SQLConnection -ServerName $NEW_FCI_NAME -ExpectedServerName $NEW_FCI_NAME
    Write-Host ""

    Write-Header "Pre-Check Summary"
    if ($dns1 -and $sql1) {
        Write-Host "[OK] OLD SQL ($OLD_SQL_NAME) is accessible" -ForegroundColor Green
    } else {
        Write-Host "[ERROR] OLD SQL ($OLD_SQL_NAME) has issues!" -ForegroundColor Red
    }

    if ($dns2 -and $sql2) {
        Write-Host "[OK] NEW FCI ($NEW_FCI_NAME) is accessible" -ForegroundColor Green
    } else {
        Write-Host "[ERROR] NEW FCI ($NEW_FCI_NAME) has issues!" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
    Write-Host "  If both servers are accessible, you can proceed with:" -ForegroundColor White
    Write-Host "  .\Test-DNSCutover-RealNames.ps1 -Mode FullTest" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# MODE: FULLTEST
# ============================================================================
elseif ($Mode -eq 'FullTest') {
    Write-Header "MODE: Full Cutover Test (WILL SWITCH DNS!)"

    Write-Host "[WARNING] This will switch the DNS record for $OLD_SQL_NAME!" -ForegroundColor Red
    Write-Host "[WARNING] All connections to $OLD_SQL_NAME will be redirected to $NEW_FCI_NAME!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[INFO] This is a LAB test, but uses REAL server names" -ForegroundColor Yellow
    Write-Host ""

    # Pre-cutover validation
    Write-Header "PHASE 1: Pre-Cutover Validation"
    Write-Host "[STEP 1] Verify OLD SQL is accessible" -ForegroundColor Cyan
    $preCheckOld = Test-DNSResolution -Name $OLD_SQL_NAME -ExpectedIP $OLD_SQL_IP
    Write-Host ""
    Test-SQLConnection -ServerName $OLD_SQL_NAME -ExpectedServerName $OLD_SQL_NAME
    Write-Host ""

    Write-Host "[STEP 2] Verify NEW FCI is accessible" -ForegroundColor Cyan
    $preCheckNew = Test-DNSResolution -Name $NEW_FCI_NAME -ExpectedIP $NEW_FCI_IP
    Write-Host ""
    Test-SQLConnection -ServerName $NEW_FCI_NAME -ExpectedServerName $NEW_FCI_NAME
    Write-Host ""

    if (-not ($preCheckOld -and $preCheckNew)) {
        Write-Host "[ERROR] Pre-check failed! Cannot proceed with cutover." -ForegroundColor Red
        exit 1
    }

    # DNS Cutover
    Write-Host ""
    $cutoverSuccess = Invoke-DNSSwitch -DNSName $OLD_SQL_NAME -NewIP $NEW_FCI_IP -Description "Cutover to NEW FCI"

    if (-not $cutoverSuccess) {
        Write-Host "[ERROR] DNS switch failed!" -ForegroundColor Red
        exit 1
    }

    # SPN Cleanup (remove from OLD SQL computer account)
    Write-Host ""
    Write-Host "[STEP 3] SPN Cleanup (Remove from OLD SQL)" -ForegroundColor Cyan
    Write-Host ""

    $OLD_SQL_COMPUTER = "vinco\$OLD_SQL_NAME$"
    $spnsToRemove = @(
        "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN`:1433",
        "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN",
        "MSSQLSvc/$OLD_SQL_NAME`:1433",
        "MSSQLSvc/$OLD_SQL_NAME"
    )

    Write-Host "  [INFO] Removing SPNs from OLD SQL computer account ($OLD_SQL_COMPUTER)..." -ForegroundColor Cyan

    $removedCount = 0
    foreach ($spn in $spnsToRemove) {
        try {
            # Check if SPN exists first
            $checkOutput = & setspn -F -Q $spn 2>&1
            if ($checkOutput -match "Existing SPN found" -and $checkOutput -match $OLD_SQL_NAME) {
                # Remove SPN
                $output = & setspn -D $spn $OLD_SQL_COMPUTER 2>&1
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "    [OK] Removed: $spn" -ForegroundColor Green
                    $removedCount++
                } else {
                    Write-Host "    [INFO] Not found: $spn" -ForegroundColor Gray
                }
            } else {
                Write-Host "    [SKIP] Not registered: $spn" -ForegroundColor Gray
            }
        } catch {
            Write-Host "    [WARNING] Error removing $spn : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if ($removedCount -gt 0) {
        Write-Host ""
        Write-Host "  [OK] Removed $removedCount SPN(s) from OLD SQL" -ForegroundColor Green
        Write-Host "  [INFO] Clearing Kerberos ticket cache..." -ForegroundColor Cyan
        try {
            klist purge | Out-Null
            Write-Host "  [OK] Kerberos tickets cleared" -ForegroundColor Green
        } catch {
            Write-Host "  [WARNING] Could not clear Kerberos cache" -ForegroundColor Yellow
        }
    } else {
        Write-Host ""
        Write-Host "  [INFO] No SPNs found on OLD SQL (already clean)" -ForegroundColor Gray
    }

    Write-Host ""
    Write-Host "  [INFO] Checking for duplicate SPNs..." -ForegroundColor Cyan
    $duplicateCheck = & setspn -X 2>&1
    if ($duplicateCheck -match "found 0") {
        Write-Host "  [OK] No duplicate SPNs" -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] Duplicate SPNs may exist!" -ForegroundColor Yellow
        Write-Host "  Run: setspn -X" -ForegroundColor Gray
    }

    Write-Host ""

    # SPN Registration for DNS Cutover
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host "  CRITICAL: Register SPNs for $OLD_SQL_NAME on NEW FCI" -ForegroundColor Red
    Write-Host "============================================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "  DNS is now switched, but Kerberos authentication will FAIL" -ForegroundColor Yellow
    Write-Host "  unless you register MSSQLSvc/$OLD_SQL_NAME SPNs on the" -ForegroundColor Yellow
    Write-Host "  NEW FCI service account." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  [RUN NOW]:" -ForegroundColor Green
    Write-Host "    .\Fix-SPNForDNSCutover.ps1 -Mode Fix" -ForegroundColor White
    Write-Host ""
    Write-Host "  This will register:" -ForegroundColor Cyan
    Write-Host "    MSSQLSvc/$OLD_SQL_NAME.$DOMAIN`:1433" -ForegroundColor Gray
    Write-Host "    MSSQLSvc/$OLD_SQL_NAME`:1433" -ForegroundColor Gray
    Write-Host "    MSSQLSvc/$OLD_SQL_NAME.$DOMAIN" -ForegroundColor Gray
    Write-Host "    MSSQLSvc/$OLD_SQL_NAME" -ForegroundColor Gray
    Write-Host ""

    $spnConfirm = Read-Host "Type 'DONE' after running Fix-SPNForDNSCutover.ps1 (or 'SKIP' to continue without)"
    if ($spnConfirm -eq 'SKIP') {
        Write-Host "[WARNING] SPN not registered - Kerberos auth may fail! NTLM fallback will be used." -ForegroundColor Yellow
    } else {
        Write-Host "[OK] Proceeding with post-cutover validation..." -ForegroundColor Green
    }
    Write-Host ""

    # Post-cutover validation
    Write-Header "PHASE 2: Post-Cutover Validation"

    Write-Host "[STEP 1] Verify DNS now points to NEW FCI" -ForegroundColor Cyan
    $postCheckDNS = Test-DNSResolution -Name $OLD_SQL_NAME -ExpectedIP $NEW_FCI_IP
    Write-Host ""

    Write-Host "[STEP 2] Test SQL connection through OLD name" -ForegroundColor Cyan
    Write-Host "[INFO] Connecting to $OLD_SQL_NAME should now reach $NEW_FCI_NAME!" -ForegroundColor Yellow
    Write-Host "[WARNING] PowerShell connection pooling may cache old connections!" -ForegroundColor Yellow
    Write-Host "[INFO] Starting fresh PowerShell job for clean test..." -ForegroundColor Cyan
    Write-Host ""

    # Use a fresh PowerShell job to avoid connection pooling cache
    $testScriptBlock = {
        param($ServerName, $DomainName, $ExpectedServer)

        # Wait a moment for DNS propagation
        Start-Sleep -Seconds 2

        Import-Module SqlServer -ErrorAction SilentlyContinue

        try {
            $result = Invoke-Sqlcmd -ServerInstance "$ServerName.$DomainName" `
                                    -Query "SELECT @@SERVERNAME AS ServerName, CONNECTIONPROPERTY('local_net_address') AS ServerIP" `
                                    -ConnectionTimeout 10 `
                                    -TrustServerCertificate `
                                    -ErrorAction Stop

            return @{
                Success = $true
                ServerName = $result.ServerName
                ServerIP = $result.ServerIP
                MatchesExpected = ($result.ServerName -eq $ExpectedServer)
            }
        } catch {
            return @{
                Success = $false
                Error = $_.Exception.Message
            }
        }
    }

    $jobResult = Start-Job -ScriptBlock $testScriptBlock -ArgumentList $OLD_SQL_NAME, $DOMAIN, $NEW_FCI_NAME | Wait-Job -Timeout 30 | Receive-Job

    if ($jobResult.Success) {
        Write-Host "  [OK] Connection successful!" -ForegroundColor Green
        Write-Host "  Server Name: $($jobResult.ServerName)" -ForegroundColor White
        Write-Host "  Server IP:   $($jobResult.ServerIP)" -ForegroundColor White

        if ($jobResult.MatchesExpected) {
            Write-Host "  [OK] Connected to expected server: $NEW_FCI_NAME" -ForegroundColor Green
            $postCheckSQL = $true
        } else {
            Write-Host "  [WARNING] Expected server: $NEW_FCI_NAME" -ForegroundColor Yellow
            Write-Host "  [WARNING] Actually connected to: $($jobResult.ServerName)" -ForegroundColor Yellow
            $postCheckSQL = $false
        }
    } else {
        Write-Host "  [ERROR] SQL connection failed: $($jobResult.Error)" -ForegroundColor Red
        $postCheckSQL = $false
    }

    Write-Host ""

    Write-Header "Cutover Test Complete!"

    if ($postCheckDNS -and $postCheckSQL) {
        Write-Host "[OK] DNS cutover successful!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[SUCCESS] Connection string unchanged:" -ForegroundColor Green
        Write-Host "  Server=$OLD_SQL_NAME;Database=..." -ForegroundColor White
        Write-Host "  Now connects to $NEW_FCI_NAME (FCI)!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[NEXT] Practice rollback:" -ForegroundColor Cyan
        Write-Host "  .\Test-DNSCutover-RealNames.ps1 -Mode Rollback" -ForegroundColor Yellow
    } else {
        Write-Host "[ERROR] Post-cutover validation failed!" -ForegroundColor Red
    }
    Write-Host ""
}

# ============================================================================
# MODE: ROLLBACK
# ============================================================================
elseif ($Mode -eq 'Rollback') {
    Write-Header "MODE: Rollback to OLD SQL"

    Write-Host "[INFO] This will roll back the DNS record AND SPNs to point to OLD SQL" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[ROLLBACK STEPS]:" -ForegroundColor Yellow
    Write-Host "  1. DNS: $OLD_SQL_NAME ? $OLD_SQL_IP (OLD SQL)" -ForegroundColor White
    Write-Host "  2. SPN: Register on OLD SQL computer account" -ForegroundColor White
    Write-Host "  3. SPN: Remove from NEW FCI service account" -ForegroundColor White
    Write-Host ""

    # DNS Rollback
    Write-Host "[STEP 1] DNS Rollback" -ForegroundColor Cyan
    $rollbackSuccess = Invoke-DNSSwitch -DNSName $OLD_SQL_NAME -NewIP $OLD_SQL_IP -Description "Rollback to OLD SQL"

    if (-not $rollbackSuccess) {
        Write-Host "[ERROR] DNS rollback failed!" -ForegroundColor Red
        exit 1
    }

    # SPN Rollback
    Write-Host ""
    Write-Host "[STEP 2] SPN Rollback" -ForegroundColor Cyan
    Write-Host ""

    $OLD_SQL_COMPUTER = "vinco\$OLD_SQL_NAME$"
    $NEW_FCI_SERVICE = "vinco\sqlsvc"

    $spnsToRestore = @(
        "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN`:1433",
        "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN"
    )

    Write-Host "  [INFO] Restoring SPNs to OLD SQL computer account ($OLD_SQL_COMPUTER)..." -ForegroundColor Cyan
    foreach ($spn in $spnsToRestore) {
        try {
            # Check if already registered
            $checkOutput = & setspn -F -Q $spn 2>&1
            if ($checkOutput -match "Existing SPN found" -and $checkOutput -match $OLD_SQL_NAME) {
                Write-Host "    [SKIP] $spn already registered on OLD SQL" -ForegroundColor Gray
            } else {
                # Register SPN
                $output = & setspn -A $spn $OLD_SQL_COMPUTER 2>&1
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "    [OK] Registered: $spn" -ForegroundColor Green
                } else {
                    Write-Host "    [WARNING] Failed to register: $spn" -ForegroundColor Yellow
                }
            }
        } catch {
            Write-Host "    [WARNING] Error registering $spn : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    Write-Host ""
    Write-Host "  [INFO] Removing SPNs from NEW FCI service account ($NEW_FCI_SERVICE)..." -ForegroundColor Cyan
    foreach ($spn in $spnsToRestore) {
        try {
            $output = & setspn -D $spn $NEW_FCI_SERVICE 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "    [OK] Removed: $spn" -ForegroundColor Green
            } else {
                Write-Host "    [INFO] Not found or already removed: $spn" -ForegroundColor Gray
            }
        } catch {
            Write-Host "    [INFO] Error removing $spn : $($_.Exception.Message)" -ForegroundColor Gray
        }
    }

    Write-Host ""
    Write-Host "  [INFO] Checking for duplicate SPNs..." -ForegroundColor Cyan
    $duplicateCheck = & setspn -X 2>&1
    if ($duplicateCheck -match "found 0") {
        Write-Host "    [OK] No duplicate SPNs" -ForegroundColor Green
    } else {
        Write-Host "    [WARNING] Duplicate SPNs may exist, check manually: setspn -X" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "  [INFO] Clearing Kerberos ticket cache..." -ForegroundColor Cyan
    try {
        klist purge | Out-Null
        Write-Host "    [OK] Kerberos tickets cleared" -ForegroundColor Green
    } catch {
        Write-Host "    [WARNING] Could not clear Kerberos cache" -ForegroundColor Yellow
    }

    # Post-rollback validation
    Write-Host ""
    Write-Header "Post-Rollback Validation"

    Write-Host "[STEP 1] Verify DNS now points back to OLD SQL" -ForegroundColor Cyan
    $rollbackCheckDNS = Test-DNSResolution -Name $OLD_SQL_NAME -ExpectedIP $OLD_SQL_IP
    Write-Host ""

    Write-Host "[STEP 2] Test SQL connection" -ForegroundColor Cyan
    $rollbackCheckSQL = Test-SQLConnection -ServerName $OLD_SQL_NAME -ExpectedServerName $OLD_SQL_NAME
    Write-Host ""

    Write-Header "Rollback Complete!"

    if ($rollbackCheckDNS -and $rollbackCheckSQL) {
        Write-Host "[OK] Rollback successful!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[SUMMARY]:" -ForegroundColor Cyan
        Write-Host "  DNS: $OLD_SQL_NAME ? $OLD_SQL_IP (OLD SQL)" -ForegroundColor White
        Write-Host "  SPNs: Restored to OLD SQL computer account" -ForegroundColor White
        Write-Host "  Connection: $OLD_SQL_NAME connects to $OLD_SQL_NAME" -ForegroundColor White
        Write-Host ""
        Write-Host "[ENVIRONMENT STATE]:" -ForegroundColor Green
        Write-Host "  PRE-CUTOVER state restored!" -ForegroundColor Green
        Write-Host "  You can now run FullTest again to practice cutover" -ForegroundColor Green
        Write-Host ""
        Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
        Write-Host "  1. Open NEW PowerShell session (fresh connection pool)" -ForegroundColor White
        Write-Host "  2. Run: .\Test-DNSCutover-RealNames.ps1 -Mode PreCheck" -ForegroundColor White
        Write-Host "  3. Run: .\Test-DNSCutover-RealNames.ps1 -Mode FullTest" -ForegroundColor White
        Write-Host ""
    } else {
        Write-Host "[ERROR] Rollback validation failed!" -ForegroundColor Red
        Write-Host ""
        Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
        Write-Host "  1. Check DNS manually: nslookup $OLD_SQL_NAME.$DOMAIN" -ForegroundColor White
        Write-Host "  2. Check SPNs manually: setspn -L vinco\$OLD_SQL_NAME$" -ForegroundColor White
        Write-Host "  3. Clear cache: ipconfig /flushdns && klist purge" -ForegroundColor White
        Write-Host ""
    }
    Write-Host ""
}

Write-Host "Test complete!" -ForegroundColor Cyan
Write-Host ""
