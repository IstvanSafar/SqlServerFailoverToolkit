<#
.SYNOPSIS
    LAB DNS Cutover Practice - Simulate production migration cutover

.DESCRIPTION
    This script provides a safe LAB environment to practice DNS-based
    SQL Server migration cutover procedures without affecting production.

    It simulates a realistic migration scenario:
    - OLD SQL Server: SQLNODE1 (standalone, "old production")
    - NEW SQL Server: SQLFCI01 (clustered FCI, "new production")
    - PROD Alias: DNS name used by applications (connection string)

    Two modes available:
    1. Automated Mode (-AutoTest): Runs full cutover simulation automatically
    2. Interactive Mode (default): Step-by-step guided practice

.PARAMETER AutoTest
    Automated mode - runs full cutover simulation without user interaction
    Useful for quick validation that everything works

.PARAMETER SkipSetup
    Skip setup phase (DNS aliases already created)

.PARAMETER SkipCleanup
    Skip cleanup phase (leave DNS aliases for manual testing)

.EXAMPLE
    .\Practice-DNSCutover.ps1
    Interactive mode - step-by-step guided practice

.EXAMPLE
    .\Practice-DNSCutover.ps1 -AutoTest
    Automated mode - full simulation without interaction

.EXAMPLE
    .\Practice-DNSCutover.ps1 -SkipSetup
    Skip setup (aliases already exist from previous run)

.NOTES
    Author: István Sáfár
    Date: 2025-11-02
    Prerequisites:
    - Run on LAB-DC or cluster node
    - DNS Server accessible
    - SQL Server FCI installed (SQLFCI01)
    - Both cluster nodes online

    See Practice-DNSCutover-README.md for detailed documentation
#>

[CmdletBinding()]
param(
    [switch]$AutoTest,
    [switch]$SkipSetup,
    [switch]$SkipCleanup
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  LAB DNS Cutover Practice" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($AutoTest) {
    Write-Host "[MODE] Automated Test - Full simulation without interaction" -ForegroundColor Yellow
} else {
    Write-Host "[MODE] Interactive Practice - Step-by-step guided learning" -ForegroundColor Green
}
Write-Host ""

# Read configuration
$Config = Get-Config

$DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
$Node1Name = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
$Node1IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1IP"
$Node2Name = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"
$Node2IP = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2IP"
$FCIName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$FCIIP = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIIP"
$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"

Write-Host "[CONFIG] LAB Environment:" -ForegroundColor Cyan
Write-Host "  Node1:   $Node1Name ($Node1IP)" -ForegroundColor White
Write-Host "  Node2:   $Node2Name ($Node2IP)" -ForegroundColor White
Write-Host "  FCI:     $FCIName ($FCIIP)" -ForegroundColor White
Write-Host "  Domain:  $DomainName" -ForegroundColor White
Write-Host ""

# Test DNS aliases
$OLDSQL = "OLDSQL"
$NEWSQL = "NEWSQL"
$PROD = "PROD"
$TestDB = "CutoverPracticeDB"

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

function Invoke-InteractiveStep {
    param(
        [string]$Title,
        [string]$Description,
        [string]$Command,
        [string]$ExpectedOutput,
        [scriptblock]$ValidationScript
    )

    Write-Host ""
    Write-Host "------------------------------------------------------------" -ForegroundColor Yellow
    Write-Host "  $Title" -ForegroundColor Yellow
    Write-Host "------------------------------------------------------------" -ForegroundColor Yellow
    Write-Host ""
    Write-Host $Description -ForegroundColor Cyan
    Write-Host ""

    if ($Command) {
        Write-Host "[COMMAND TO RUN]:" -ForegroundColor Green
        Write-Host "  $Command" -ForegroundColor White
        Write-Host ""
    }

    if ($ExpectedOutput) {
        Write-Host "[EXPECTED OUTPUT]:" -ForegroundColor Green
        Write-Host "  $ExpectedOutput" -ForegroundColor White
        Write-Host ""
    }

    if (-not $AutoTest) {
        $continue = Read-Host "Press ENTER when ready to continue (or 'skip' to skip)"
        if ($continue -eq 'skip') {
            Write-Host "[INFO] Step skipped by user" -ForegroundColor Yellow
            return $false
        }
    }

    # Run validation if provided
    if ($ValidationScript) {
        try {
            $result = & $ValidationScript
            if ($result) {
                Write-Host "[OK] Validation passed" -ForegroundColor Green
                return $true
            } else {
                Write-Host "[WARNING] Validation failed" -ForegroundColor Yellow
                return $false
            }
        } catch {
            Write-Host "[ERROR] Validation error: $($_.Exception.Message)" -ForegroundColor Red
            return $false
        }
    }

    return $true
}

function Test-DNSResolution {
    param([string]$Name, [string]$ExpectedIP)

    try {
        $resolution = Resolve-DnsName -Name "$Name.$DomainName" -Type A -ErrorAction Stop
        $actualIP = $resolution.IPAddress

        if ($actualIP -eq $ExpectedIP) {
            Write-Host "[OK] DNS resolves correctly: $Name → $actualIP" -ForegroundColor Green
            return $true
        } else {
            Write-Host "[WARNING] DNS resolution mismatch!" -ForegroundColor Yellow
            Write-Host "  Expected: $ExpectedIP" -ForegroundColor Yellow
            Write-Host "  Actual:   $actualIP" -ForegroundColor Yellow
            return $false
        }
    } catch {
        Write-Host "[ERROR] DNS resolution failed: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Test-SQLConnection {
    param([string]$ServerName, [string]$ExpectedServerName = $null)

    try {
        $query = "SELECT @@SERVERNAME AS ServerName, GETDATE() AS CurrentTime"
        $result = Invoke-Sqlcmd -ServerInstance "$ServerName.$DomainName" -Query $query -ConnectionTimeout 5 -ErrorAction Stop

        Write-Host "[OK] SQL Connection successful: $ServerName" -ForegroundColor Green
        Write-Host "  Server: $($result.ServerName)" -ForegroundColor Cyan
        Write-Host "  Time:   $($result.CurrentTime)" -ForegroundColor Cyan

        if ($ExpectedServerName) {
            if ($result.ServerName -eq $ExpectedServerName) {
                Write-Host "[OK] Connected to expected server: $ExpectedServerName" -ForegroundColor Green
                return $true
            } else {
                Write-Host "[WARNING] Connected to unexpected server!" -ForegroundColor Yellow
                Write-Host "  Expected: $ExpectedServerName" -ForegroundColor Yellow
                Write-Host "  Actual:   $($result.ServerName)" -ForegroundColor Yellow
                return $false
            }
        }

        return $true
    } catch {
        Write-Host "[ERROR] SQL Connection failed: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Set-DNSAliasRecord {
    param(
        [string]$AliasName,
        [string]$TargetIP,
        [string]$Zone
    )

    try {
        # Check if running on DC
        $isDC = (Get-WmiObject -Class Win32_ComputerSystem).DomainRole -ge 4

        if ($isDC) {
            # Running on DC - use DNS cmdlets directly
            Import-Module DnsServer -ErrorAction Stop

            # Check if record exists
            $existingRecord = Get-DnsServerResourceRecord -ZoneName $Zone -Name $AliasName -RRType A -ErrorAction SilentlyContinue

            if ($existingRecord) {
                # Update existing
                $newRecord = $existingRecord.Clone()
                $newRecord.RecordData.IPv4Address = [System.Net.IPAddress]::Parse($TargetIP)
                Set-DnsServerResourceRecord -ZoneName $Zone -OldInputObject $existingRecord -NewInputObject $newRecord -ErrorAction Stop
            } else {
                # Create new
                Add-DnsServerResourceRecordA -ZoneName $Zone -Name $AliasName -IPv4Address $TargetIP -ErrorAction Stop
            }

            Write-Host "[OK] DNS alias created/updated: $AliasName.$Zone → $TargetIP" -ForegroundColor Green
            return $true
        } else {
            # Not on DC - need to run remotely
            Write-Host "[INFO] Not on DC, attempting remote DNS update..." -ForegroundColor Cyan

            $DCIP = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCIP"
            $DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"

            # Use Invoke-Command to run on DC
            Invoke-Command -ComputerName $DCName -ScriptBlock {
                param($Alias, $IP, $DomainZone)

                Import-Module DnsServer

                $existing = Get-DnsServerResourceRecord -ZoneName $DomainZone -Name $Alias -RRType A -ErrorAction SilentlyContinue

                if ($existing) {
                    $new = $existing.Clone()
                    $new.RecordData.IPv4Address = [System.Net.IPAddress]::Parse($IP)
                    Set-DnsServerResourceRecord -ZoneName $DomainZone -OldInputObject $existing -NewInputObject $new
                } else {
                    Add-DnsServerResourceRecordA -ZoneName $DomainZone -Name $Alias -IPv4Address $IP
                }
            } -ArgumentList $AliasName, $TargetIP, $Zone -ErrorAction Stop

            Write-Host "[OK] DNS alias created/updated: $AliasName.$Zone → $TargetIP" -ForegroundColor Green
            return $true
        }
    } catch {
        Write-Host "[ERROR] Failed to create/update DNS alias: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Remove-DNSAliasRecord {
    param(
        [string]$AliasName,
        [string]$Zone
    )

    try {
        $isDC = (Get-WmiObject -Class Win32_ComputerSystem).DomainRole -ge 4

        if ($isDC) {
            Import-Module DnsServer -ErrorAction Stop
            Remove-DnsServerResourceRecord -ZoneName $Zone -Name $AliasName -RRType A -Force -ErrorAction Stop
            Write-Host "[OK] DNS alias removed: $AliasName.$Zone" -ForegroundColor Green
        } else {
            $DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"

            Invoke-Command -ComputerName $DCName -ScriptBlock {
                param($Alias, $DomainZone)
                Import-Module DnsServer
                Remove-DnsServerResourceRecord -ZoneName $DomainZone -Name $Alias -RRType A -Force
            } -ArgumentList $AliasName, $Zone -ErrorAction Stop

            Write-Host "[OK] DNS alias removed: $AliasName.$Zone" -ForegroundColor Green
        }
        return $true
    } catch {
        Write-Host "[WARNING] Could not remove DNS alias: $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

# ============================================================================
# PHASE 1: SETUP
# ============================================================================
if (-not $SkipSetup) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  PHASE 1: SETUP - Creating Test Environment" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Creating test DNS aliases..." -ForegroundColor Cyan
    Write-Host ""

    # Create OLDSQL alias (points to Node1 - simulates old standalone SQL)
    Write-Host "[SETUP] Creating '$OLDSQL' alias → $Node1IP ($Node1Name - 'old SQL')" -ForegroundColor Cyan
    Set-DNSAliasRecord -AliasName $OLDSQL -TargetIP $Node1IP -Zone $DomainName

    # Create NEWSQL alias (points to FCI - simulates new clustered SQL)
    Write-Host "[SETUP] Creating '$NEWSQL' alias → $FCIIP ($FCIName - 'new FCI')" -ForegroundColor Cyan
    Set-DNSAliasRecord -AliasName $NEWSQL -TargetIP $FCIIP -Zone $DomainName

    # Create PROD alias (initially points to OLDSQL - simulates production)
    Write-Host "[SETUP] Creating '$PROD' alias → $Node1IP (initially points to 'old SQL')" -ForegroundColor Cyan
    Set-DNSAliasRecord -AliasName $PROD -TargetIP $Node1IP -Zone $DomainName

    Write-Host ""
    Write-Host "[OK] Test environment ready!" -ForegroundColor Green
    Write-Host ""

    # Create test database on Node1
    Write-Host "[SETUP] Creating test database on $Node1Name..." -ForegroundColor Cyan
    try {
        $createDBQuery = @"
IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = '$TestDB')
BEGIN
    CREATE DATABASE [$TestDB];
    PRINT 'Database created';
END
ELSE
BEGIN
    PRINT 'Database already exists';
END

USE [$TestDB];

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'TestData')
BEGIN
    CREATE TABLE TestData (
        ID INT IDENTITY(1,1) PRIMARY KEY,
        ServerName NVARCHAR(128),
        CreatedDate DATETIME DEFAULT GETDATE()
    );

    INSERT INTO TestData (ServerName) VALUES (@@SERVERNAME);
    PRINT 'Table created and data inserted';
END
"@
        Invoke-Sqlcmd -ServerInstance $Node1Name -Query $createDBQuery -ErrorAction Stop
        Write-Host "[OK] Test database created: $TestDB" -ForegroundColor Green
    } catch {
        Write-Host "[WARNING] Could not create test database: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] Continuing without test database..." -ForegroundColor Cyan
    }

    Write-Host ""
    Write-Host "[SETUP COMPLETE]" -ForegroundColor Green
    Write-Host ""
    Write-Host "DNS Aliases created:" -ForegroundColor Cyan
    Write-Host "  OLDSQL → $Node1IP ($Node1Name - 'old SQL')" -ForegroundColor White
    Write-Host "  NEWSQL → $FCIIP ($FCIName - 'new FCI')" -ForegroundColor White
    Write-Host "  PROD   → $Node1IP (production alias - currently 'old SQL')" -ForegroundColor White
    Write-Host ""

    if (-not $AutoTest) {
        Read-Host "Press ENTER to continue to practice phase"
    } else {
        Start-Sleep -Seconds 2
    }
}

# ============================================================================
# PHASE 2: PRE-CUTOVER VALIDATION
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  PHASE 2: PRE-CUTOVER VALIDATION" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Invoke-InteractiveStep `
    -Title "Step 1: Verify DNS Resolution" `
    -Description "Check that DNS aliases resolve to correct IP addresses BEFORE cutover" `
    -Command "nslookup PROD.$DomainName" `
    -ExpectedOutput "$Node1IP (should point to OLD SQL)" `
    -ValidationScript {
        $prodOK = Test-DNSResolution -Name $PROD -ExpectedIP $Node1IP
        $oldOK = Test-DNSResolution -Name $OLDSQL -ExpectedIP $Node1IP
        $newOK = Test-DNSResolution -Name $NEWSQL -ExpectedIP $FCIIP
        return ($prodOK -and $oldOK -and $newOK)
    }

Invoke-InteractiveStep `
    -Title "Step 2: Test SQL Connection to OLD SQL" `
    -Description "Verify connection to OLD SQL through PROD alias" `
    -Command "sqlcmd -S PROD.$DomainName -Q `"SELECT @@SERVERNAME`"" `
    -ExpectedOutput "$Node1Name (OLD SQL)" `
    -ValidationScript {
        return (Test-SQLConnection -ServerName $PROD -ExpectedServerName $Node1Name)
    }

Invoke-InteractiveStep `
    -Title "Step 3: Test SQL Connection to NEW FCI" `
    -Description "Verify connection to NEW FCI through NEWSQL alias" `
    -Command "sqlcmd -S NEWSQL.$DomainName -Q `"SELECT @@SERVERNAME`"" `
    -ExpectedOutput "$FCIName (NEW FCI)" `
    -ValidationScript {
        return (Test-SQLConnection -ServerName $NEWSQL -ExpectedServerName $FCIName)
    }

# ============================================================================
# PHASE 3: DNS CUTOVER
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  PHASE 3: DNS CUTOVER (The Critical Moment!)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] In production, this is when you switch traffic to the new FCI" -ForegroundColor Cyan
Write-Host "[INFO] Connection strings remain UNCHANGED (Server=PROD;...)" -ForegroundColor Cyan
Write-Host "[INFO] Only DNS record changes: PROD → NEW FCI IP" -ForegroundColor Cyan
Write-Host ""

if (-not $AutoTest) {
    Write-Host "[TASK] You need to run the DNS switch command manually:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  cd f:\\FCI-ConfigBased\dc" -ForegroundColor White
    Write-Host "  .\04-SwitchDNSRecord.ps1 -DNSName '$PROD' -NewIPAddress '$FCIIP'" -ForegroundColor White
    Write-Host ""
    Write-Host "Or if you're not on DC, run remotely:" -ForegroundColor Yellow
    Write-Host "  Invoke-Command -ComputerName LAB-DC -ScriptBlock {" -ForegroundColor White
    Write-Host "    cd f:\\FCI-ConfigBased\dc" -ForegroundColor White
    Write-Host "    .\04-SwitchDNSRecord.ps1 -DNSName '$PROD' -NewIPAddress '$FCIIP'" -ForegroundColor White
    Write-Host "  }" -ForegroundColor White
    Write-Host ""

    Read-Host "Press ENTER after you have run the DNS switch command"
} else {
    Write-Host "[AUTO] Performing DNS cutover..." -ForegroundColor Cyan
    Set-DNSAliasRecord -AliasName $PROD -TargetIP $FCIIP -Zone $DomainName
    Start-Sleep -Seconds 3
}

# ============================================================================
# PHASE 4: POST-CUTOVER VALIDATION
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  PHASE 4: POST-CUTOVER VALIDATION" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Invoke-InteractiveStep `
    -Title "Step 1: Flush DNS Cache" `
    -Description "Clear local DNS cache to see immediate effect" `
    -Command "ipconfig /flushdns" `
    -ValidationScript {
        try {
            ipconfig /flushdns | Out-Null
            Write-Host "[OK] DNS cache flushed" -ForegroundColor Green
            return $true
        } catch {
            Write-Host "[WARNING] Could not flush DNS cache" -ForegroundColor Yellow
            return $false
        }
    }

Invoke-InteractiveStep `
    -Title "Step 2: Verify DNS Resolution After Cutover" `
    -Description "Check that PROD now resolves to NEW FCI IP" `
    -Command "nslookup PROD.$DomainName" `
    -ExpectedOutput "$FCIIP (should point to NEW FCI)" `
    -ValidationScript {
        Start-Sleep -Seconds 2  # Give DNS time to propagate
        return (Test-DNSResolution -Name $PROD -ExpectedIP $FCIIP)
    }

Invoke-InteractiveStep `
    -Title "Step 3: Test SQL Connection After Cutover" `
    -Description "Verify connection through PROD alias now goes to NEW FCI" `
    -Command "sqlcmd -S PROD.$DomainName -Q `"SELECT @@SERVERNAME`"" `
    -ExpectedOutput "$FCIName (NEW FCI) - CONNECTION STRING UNCHANGED!" `
    -ValidationScript {
        return (Test-SQLConnection -ServerName $PROD -ExpectedServerName $FCIName)
    }

# ============================================================================
# PHASE 5: ROLLBACK PRACTICE
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  PHASE 5: ROLLBACK PRACTICE" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] In production, if issues occur, you can quickly rollback" -ForegroundColor Cyan
Write-Host "[INFO] by switching DNS back to the old IP" -ForegroundColor Cyan
Write-Host ""

if (-not $AutoTest) {
    Write-Host "[TASK] Practice rollback by running:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  .\04-SwitchDNSRecord.ps1 -DNSName '$PROD' -NewIPAddress '$Node1IP'" -ForegroundColor White
    Write-Host ""

    Read-Host "Press ENTER after you have run the rollback command"
} else {
    Write-Host "[AUTO] Performing rollback..." -ForegroundColor Cyan
    Set-DNSAliasRecord -AliasName $PROD -TargetIP $Node1IP -Zone $DomainName
    Start-Sleep -Seconds 3
}

Invoke-InteractiveStep `
    -Title "Step 1: Verify Rollback" `
    -Description "Check that PROD resolves back to OLD SQL" `
    -Command "nslookup PROD.$DomainName" `
    -ExpectedOutput "$Node1IP (rolled back to OLD SQL)" `
    -ValidationScript {
        ipconfig /flushdns | Out-Null
        Start-Sleep -Seconds 2
        return (Test-DNSResolution -Name $PROD -ExpectedIP $Node1IP)
    }

Invoke-InteractiveStep `
    -Title "Step 2: Test SQL Connection After Rollback" `
    -Description "Verify connection through PROD alias is back to OLD SQL" `
    -Command "sqlcmd -S PROD.$DomainName -Q `"SELECT @@SERVERNAME`"" `
    -ExpectedOutput "$Node1Name (OLD SQL - rollback successful!)" `
    -ValidationScript {
        return (Test-SQLConnection -ServerName $PROD -ExpectedServerName $Node1Name)
    }

# ============================================================================
# PHASE 6: CLEANUP
# ============================================================================
if (-not $SkipCleanup) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  PHASE 6: CLEANUP" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Removing test DNS aliases and database..." -ForegroundColor Cyan
    Write-Host ""

    # Remove DNS aliases
    Remove-DNSAliasRecord -AliasName $OLDSQL -Zone $DomainName
    Remove-DNSAliasRecord -AliasName $NEWSQL -Zone $DomainName
    Remove-DNSAliasRecord -AliasName $PROD -Zone $DomainName

    # Remove test database
    try {
        $dropDBQuery = "IF EXISTS (SELECT 1 FROM sys.databases WHERE name = '$TestDB') DROP DATABASE [$TestDB]"
        Invoke-Sqlcmd -ServerInstance $Node1Name -Query $dropDBQuery -ErrorAction Stop
        Write-Host "[OK] Test database removed: $TestDB" -ForegroundColor Green
    } catch {
        Write-Host "[WARNING] Could not remove test database: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "[OK] Cleanup complete!" -ForegroundColor Green
}

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DNS CUTOVER PRACTICE COMPLETE!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[WHAT YOU PRACTICED]:" -ForegroundColor Green
Write-Host "  [X] DNS resolution verification (nslookup)" -ForegroundColor White
Write-Host "  [X] SQL connection testing through aliases" -ForegroundColor White
Write-Host "  [X] DNS record switching (production cutover)" -ForegroundColor White
Write-Host "  [X] Post-cutover validation" -ForegroundColor White
Write-Host "  [X] Rollback procedure" -ForegroundColor White
Write-Host "  [X] DNS cache management (ipconfig /flushdns)" -ForegroundColor White
Write-Host ""

Write-Host "[KEY LEARNINGS]:" -ForegroundColor Cyan
Write-Host "  1. Connection strings DO NOT change" -ForegroundColor White
Write-Host "     Server=PROD;Database=... (same before and after cutover!)" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. DNS switch is instant (< 1 minute)" -ForegroundColor White
Write-Host "     Only one command on Domain Controller" -ForegroundColor Gray
Write-Host ""
Write-Host "  3. No changes needed on 100-200 client machines" -ForegroundColor White
Write-Host "     Central management via DNS" -ForegroundColor Gray
Write-Host ""
Write-Host "  4. Rollback is equally fast" -ForegroundColor White
Write-Host "     Just switch DNS back to old IP" -ForegroundColor Gray
Write-Host ""

Write-Host "[PRODUCTION CHECKLIST]:" -ForegroundColor Yellow
Write-Host "  [ ] Application stopped / maintenance mode" -ForegroundColor White
Write-Host "  [ ] Final backup completed" -ForegroundColor White
Write-Host "  [ ] New FCI tested and validated" -ForegroundColor White
Write-Host "  [ ] Business approval obtained" -ForegroundColor White
Write-Host "  [ ] Rollback plan ready" -ForegroundColor White
Write-Host "  [ ] DBA team on standby" -ForegroundColor White
Write-Host "  [ ] Run: .\04-SwitchDNSRecord.ps1" -ForegroundColor White
Write-Host "  [ ] Validate connections work" -ForegroundColor White
Write-Host "  [ ] Start application" -ForegroundColor White
Write-Host "  [ ] Monitor for 30-60 minutes" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Review: Practice-DNSCutover-README.md" -ForegroundColor White
Write-Host "  2. Practice again: .\Practice-DNSCutover.ps1" -ForegroundColor White
Write-Host "  3. Read production script: dc\04-SwitchDNSRecord.ps1" -ForegroundColor White
Write-Host ""
