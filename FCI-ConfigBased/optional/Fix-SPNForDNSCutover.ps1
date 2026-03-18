<#
.SYNOPSIS
    Fix SPN (Service Principal Name) for DNS cutover scenario

.DESCRIPTION
    When you switch DNS from OLD SQL (OLDSQLFCI) to NEW FCI (SQLFCI01),
    Kerberos authentication fails because SPN is not registered for the OLD name.

    This script:
    1. Checks current SPNs
    2. Registers SPN for OLDSQLFCI on the NEW FCI service account
    3. Validates SPN registration

.PARAMETER Mode
    - Check: Only check current SPNs (safe)
    - Fix: Register missing SPNs
    - Remove: Remove SPNs (for rollback)

.EXAMPLE
    .\Fix-SPNForDNSCutover.ps1 -Mode Check
    # Check current SPN configuration

.EXAMPLE
    .\Fix-SPNForDNSCutover.ps1 -Mode Fix
    # Register SPNs for DNS cutover

.NOTES
    Requires Domain Admin rights
    Run on Domain Controller or with Domain Admin credentials
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('Check', 'Fix', 'Remove')]
    [string]$Mode
)

$ErrorActionPreference = "Stop"

# ============================================================================
# CONFIGURATION
# ============================================================================
$OLD_SQL_NAME = "OLDSQLFCI"       # DNS name after cutover (points to NEW FCI)
$NEW_FCI_NAME = "OLDSQLFCIHU"        # Actual FCI name
$DOMAIN = "corp.local"
$PORT = "1433"

# NEW FCI Service Account (from config.ini)
# TODO: Read from config.ini automatically
$NEW_SERVICE_ACCOUNT = "vinco\svc_sql"  # Change this if different!

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SPN Management for DNS Cutover" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[SCENARIO]:" -ForegroundColor Cyan
Write-Host "  DNS Name: $OLD_SQL_NAME.$DOMAIN (after cutover)" -ForegroundColor White
Write-Host "  Points to: $NEW_FCI_NAME (FCI at 192.168.1.14)" -ForegroundColor White
Write-Host "  Service Account: $NEW_SERVICE_ACCOUNT" -ForegroundColor White
Write-Host ""

# ============================================================================
# Check Admin Rights
# ============================================================================
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "[WARNING] Not running as Administrator!" -ForegroundColor Yellow
    Write-Host "[INFO] SPN operations require Domain Admin rights" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# Define required SPNs
# ============================================================================
$RequiredSPNs = @(
    "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN`:$PORT",
    "MSSQLSvc/$OLD_SQL_NAME`:$PORT",
    "MSSQLSvc/$OLD_SQL_NAME.$DOMAIN",
    "MSSQLSvc/$OLD_SQL_NAME"
)

# ============================================================================
# MODE: CHECK
# ============================================================================
if ($Mode -eq 'Check') {
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  MODE: Check Current SPNs" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""

    Write-Host "[1] SPNs for NEW FCI Service Account ($NEW_SERVICE_ACCOUNT)" -ForegroundColor Cyan
    Write-Host ""
    try {
        $output = & setspn -L $NEW_SERVICE_ACCOUNT 2>&1
        if ($LASTEXITCODE -eq 0) {
            $output | ForEach-Object { Write-Host "  $_" -ForegroundColor White }
        } else {
            Write-Host "  [ERROR] Failed to query SPNs: $output" -ForegroundColor Red
        }
    } catch {
        Write-Host "  [ERROR] $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "[2] Required SPNs for DNS Cutover:" -ForegroundColor Cyan
    Write-Host ""
    foreach ($spn in $RequiredSPNs) {
        Write-Host "  Required: $spn" -ForegroundColor White

        # Check if registered
        $checkOutput = & setspn -F -Q $spn 2>&1
        if ($checkOutput -match "Existing SPN found") {
            Write-Host "    [OK] Already registered" -ForegroundColor Green
        } else {
            Write-Host "    [MISSING] Not registered!" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "[3] Diagnosis:" -ForegroundColor Cyan
    Write-Host ""

    $allRegistered = $true
    foreach ($spn in $RequiredSPNs) {
        $checkOutput = & setspn -F -Q $spn 2>&1
        if ($checkOutput -notmatch "Existing SPN found") {
            $allRegistered = $false
            break
        }
    }

    if ($allRegistered) {
        Write-Host "  [OK] All required SPNs are registered!" -ForegroundColor Green
        Write-Host "  Kerberos authentication should work." -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] Some SPNs are missing!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  This will cause 'Failed to generate SSPI context' error" -ForegroundColor Yellow
        Write-Host "  when clients connect to $OLD_SQL_NAME after DNS cutover." -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [SOLUTION] Run: .\Fix-SPNForDNSCutover.ps1 -Mode Fix" -ForegroundColor Cyan
    }

    Write-Host ""
}

# ============================================================================
# MODE: FIX
# ============================================================================
elseif ($Mode -eq 'Fix') {
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  MODE: Register SPNs for DNS Cutover" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""

    Write-Host "[ACTION] This will register SPNs for:" -ForegroundColor Cyan
    Write-Host "  DNS Name: $OLD_SQL_NAME" -ForegroundColor White
    Write-Host "  Service Account: $NEW_SERVICE_ACCOUNT" -ForegroundColor White
    Write-Host ""

    foreach ($spn in $RequiredSPNs) {
        Write-Host "  $spn" -ForegroundColor Gray
    }

    Write-Host ""
    $confirm = Read-Host "Type 'YES' to proceed"
    if ($confirm -ne 'YES') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        exit 0
    }

    Write-Host ""
    Write-Host "[INFO] Registering SPNs..." -ForegroundColor Cyan
    Write-Host ""

    $successCount = 0
    $failCount = 0

    foreach ($spn in $RequiredSPNs) {
        Write-Host "  Registering: $spn" -ForegroundColor White

        try {
            # Check if already registered to avoid duplicates
            $checkOutput = & setspn -F -Q $spn 2>&1
            if ($checkOutput -match "Existing SPN found") {
                Write-Host "    [SKIP] Already registered" -ForegroundColor Gray
                $successCount++
            } else {
                # Register SPN
                $output = & setspn -A $spn $NEW_SERVICE_ACCOUNT 2>&1
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "    [OK] Registered successfully" -ForegroundColor Green
                    $successCount++
                } else {
                    Write-Host "    [ERROR] Failed: $output" -ForegroundColor Red
                    $failCount++
                }
            }
        } catch {
            Write-Host "    [ERROR] $($_.Exception.Message)" -ForegroundColor Red
            $failCount++
        }
    }

    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  SPN Registration Summary" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Successful: $successCount" -ForegroundColor Green
    Write-Host "  Failed:     $failCount" -ForegroundColor $(if ($failCount -eq 0) { "Green" } else { "Red" })
    Write-Host ""

    if ($failCount -eq 0) {
        Write-Host "[SUCCESS] All SPNs registered!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
        Write-Host "  1. Test Windows Authentication:" -ForegroundColor White
        Write-Host "     sqlcmd -S $OLD_SQL_NAME -E -Q `"SELECT @@SERVERNAME`"" -ForegroundColor Gray
        Write-Host ""
        Write-Host "  2. Test from Azure Data Studio:" -ForegroundColor White
        Write-Host "     Server: $OLD_SQL_NAME" -ForegroundColor Gray
        Write-Host "     Auth: Windows Authentication" -ForegroundColor Gray
        Write-Host ""
        Write-Host "  3. Verify SPN registration:" -ForegroundColor White
        Write-Host "     .\Fix-SPNForDNSCutover.ps1 -Mode Check" -ForegroundColor Gray
        Write-Host ""
    } else {
        Write-Host "[ERROR] Some SPNs failed to register!" -ForegroundColor Red
        Write-Host ""
        Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
        Write-Host "  1. Run PowerShell as Administrator" -ForegroundColor White
        Write-Host "  2. Ensure you have Domain Admin rights" -ForegroundColor White
        Write-Host "  3. Verify service account name is correct: $NEW_SERVICE_ACCOUNT" -ForegroundColor White
        Write-Host "  4. Check for SPN conflicts: setspn -X" -ForegroundColor White
        Write-Host ""
    }
}

# ============================================================================
# MODE: REMOVE
# ============================================================================
elseif ($Mode -eq 'Remove') {
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "  MODE: Remove SPNs (Rollback)" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""

    Write-Host "[WARNING] This will remove SPNs for $OLD_SQL_NAME!" -ForegroundColor Red
    Write-Host "[INFO] Use this for rollback after DNS cutover test" -ForegroundColor Yellow
    Write-Host ""

    $confirm = Read-Host "Type 'YES' to proceed"
    if ($confirm -ne 'YES') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        exit 0
    }

    Write-Host ""
    Write-Host "[INFO] Removing SPNs..." -ForegroundColor Cyan
    Write-Host ""

    foreach ($spn in $RequiredSPNs) {
        Write-Host "  Removing: $spn" -ForegroundColor White

        try {
            $output = & setspn -D $spn $NEW_SERVICE_ACCOUNT 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "    [OK] Removed" -ForegroundColor Green
            } else {
                Write-Host "    [INFO] Not found or already removed" -ForegroundColor Gray
            }
        } catch {
            Write-Host "    [ERROR] $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "[OK] SPNs removed" -ForegroundColor Green
    Write-Host ""
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
