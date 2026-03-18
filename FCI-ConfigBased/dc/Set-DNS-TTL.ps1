<#
.SYNOPSIS
    DNS TTL configuration before/after VNet IP change.

.DESCRIPTION
    Before a VNet IP change, reduce the TTL (to 60 sec) so that clients
    refresh quickly after the IP switch. After the IP change, restore
    it to the normal value (3600 sec).

    Managed DNS records (Production):
      - SQLFCI01     (Cluster VIP:  192.168.1.13)
      - SQLCLUSTER01  (FCI VIP:      192.168.1.14)
      - SQLNODE01    (Node1:        192.168.1.11)
      - SQLNODE02    (Node2:        192.168.1.12)

    Execution location: DC (FCIDC01) - with DNS Server role.

.PARAMETER Mode
    Status   - Display current TTL values (no changes)
    Reduce   - Reduce TTL to 60 seconds (1-2 days BEFORE VNet change)
    Restore  - Restore TTL to 3600 seconds (1-2 days AFTER VNet change)

.PARAMETER TTLSeconds
    Custom TTL value in seconds (optional, overrides Mode default)

.PARAMETER Zone
    DNS zone name. Default: corp.local

.PARAMETER DC
    DNS server name. Default: FCIDC01

.EXAMPLE
    # Check current TTL
    .\Set-DNS-TTL.ps1 -Mode Status

.EXAMPLE
    # Reduce TTL 1-2 days before IP change
    .\Set-DNS-TTL.ps1 -Mode Reduce

.EXAMPLE
    # Restore TTL 1-2 days after IP change
    .\Set-DNS-TTL.ps1 -Mode Restore

.EXAMPLE
    # Set a custom TTL value
    .\Set-DNS-TTL.ps1 -Mode Reduce -TTLSeconds 120

.NOTES
    Author: István Sáfár
    Date: 2026-02-17
    Execution: On DC (FCIDC01), with Domain Admin privileges
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet("Status","Reduce","Restore")]
    [string]$Mode,

    [int]$TTLSeconds = 0,

    [string]$Zone = "corp.local",

    [string]$DC = "FCIDC01"
)

$ErrorActionPreference = "Stop"

# DNS records to which this applies
$records = @(
    "SQLFCI01",    # Cluster VIP (CNO)
    "SQLCLUSTER01", # FCI VIP (VCO)
    "SQLNODE01",   # Node1
    "SQLNODE02"    # Node2
)

# TTL defaults
$reducedTTL = if ($TTLSeconds -gt 0) { $TTLSeconds } else { 60 }
$normalTTL  = if ($TTLSeconds -gt 0 -and $Mode -eq "Restore") { $TTLSeconds } else { 3600 }

# ============================================================================
# Header
# ============================================================================

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  DNS TTL Manager - VNet IP Change" -ForegroundColor Cyan
Write-Host "  Mode: $Mode" -ForegroundColor Cyan
Write-Host "  Zone: $Zone  |  DC: $DC" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Module and privilege check
# ============================================================================

try {
    Import-Module DnsServer -ErrorAction Stop
} catch {
    Write-Host "[ERROR] DnsServer module not available!" -ForegroundColor Red
    Write-Host "[INFO]  Run on DC (FCIDC01) where the DNS role is installed." -ForegroundColor Yellow
    exit 1
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[ERROR] Administrator privileges required!" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STATUS mode
# ============================================================================

if ($Mode -eq "Status") {
    Write-Host "Current TTL values ($Zone):" -ForegroundColor Yellow
    Write-Host ""

    foreach ($name in $records) {
        try {
            $rec = Get-DnsServerResourceRecord -ZoneName $Zone -Name $name -RRType A -ComputerName $DC -ErrorAction Stop
            $ip  = $rec.RecordData.IPv4Address.ToString()
            $ttl = $rec.TimeToLive.TotalSeconds

            $color = if ($ttl -le 60) { "Green" } elseif ($ttl -le 300) { "Yellow" } else { "White" }
            Write-Host ("  {0,-16} {1,-18} TTL: {2} sec ({3})" -f "$name", "[$ip]", $ttl, (Format-TTL $ttl)) -ForegroundColor $color
        } catch {
            Write-Host "  $name  [NOT FOUND]" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "Recommended schedule:" -ForegroundColor Cyan
    Write-Host "  1-2 days BEFORE IP change:  .\Set-DNS-TTL.ps1 -Mode Reduce   (-> 60 sec)" -ForegroundColor Gray
    Write-Host "  1-2 days AFTER  IP change:  .\Set-DNS-TTL.ps1 -Mode Restore  (-> 3600 sec)" -ForegroundColor Gray
    exit 0
}

# ============================================================================
# Helper: TTL formatting
# ============================================================================

function Format-TTL {
    param([double]$seconds)
    if ($seconds -ge 3600) { return "$([int]($seconds/3600)) hour(s)" }
    if ($seconds -ge 60)   { return "$([int]($seconds/60)) minute(s)" }
    return "$([int]$seconds) second(s)"
}

# ============================================================================
# REDUCE mode
# ============================================================================

if ($Mode -eq "Reduce") {
    Write-Host "Reducing TTL to: $reducedTTL sec ($((Format-TTL $reducedTTL)))" -ForegroundColor Yellow
    Write-Host "Goal: Ensure quick DNS cache refresh after IP change" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[WARNING] Run this 1-2 DAYS BEFORE the IP change!" -ForegroundColor Yellow
    Write-Host "  Reason: Clients cache the old value until the current TTL expires." -ForegroundColor Gray
    Write-Host "  If you set it to 60 sec now, they will refresh within 1 minute after the IP switch." -ForegroundColor Gray
    Write-Host ""

    $confirm = Read-Host "Continue? (yes/no)"
    if ($confirm -notmatch "^(yes|y|igen|i)$") {
        Write-Host "[INFO] Canceled." -ForegroundColor Yellow
        exit 0
    }

    Write-Host ""
    foreach ($name in $records) {
        try {
            $old = Get-DnsServerResourceRecord -ZoneName $Zone -Name $name -RRType A -ComputerName $DC -ErrorAction Stop
            $new = $old.Clone()
            $new.TimeToLive = [TimeSpan]::FromSeconds($reducedTTL)

            Set-DnsServerResourceRecord -ZoneName $Zone -OldInputObject $old -NewInputObject $new -ComputerName $DC
            Write-Host "  [OK] $name  TTL: $($old.TimeToLive.TotalSeconds) sec -> $reducedTTL sec" -ForegroundColor Green
        } catch {
            Write-Host "  [ERROR] $name : $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "[DONE] TTL reduced to $reducedTTL sec." -ForegroundColor Green
    Write-Host ""
    Write-Host "Next step: Perform the IP change in 1-2 days." -ForegroundColor Cyan
    Write-Host "After IP change: .\Set-DNS-TTL.ps1 -Mode Restore" -ForegroundColor Cyan
}

# ============================================================================
# RESTORE mode
# ============================================================================

if ($Mode -eq "Restore") {
    Write-Host "Restoring TTL to: $normalTTL sec ($((Format-TTL $normalTTL)))" -ForegroundColor Yellow
    Write-Host "Goal: Restore normal DNS cache behavior" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[WARNING] Run this 1-2 DAYS AFTER the IP change!" -ForegroundColor Yellow
    Write-Host "  Reason: Low TTL causes unnecessary DNS load in the long term." -ForegroundColor Gray
    Write-Host ""

    $confirm = Read-Host "Continue? (yes/no)"
    if ($confirm -notmatch "^(yes|y|igen|i)$") {
        Write-Host "[INFO] Canceled." -ForegroundColor Yellow
        exit 0
    }

    Write-Host ""
    foreach ($name in $records) {
        try {
            $old = Get-DnsServerResourceRecord -ZoneName $Zone -Name $name -RRType A -ComputerName $DC -ErrorAction Stop
            $new = $old.Clone()
            $new.TimeToLive = [TimeSpan]::FromSeconds($normalTTL)

            Set-DnsServerResourceRecord -ZoneName $Zone -OldInputObject $old -NewInputObject $new -ComputerName $DC
            Write-Host "  [OK] $name  TTL: $($old.TimeToLive.TotalSeconds) sec -> $normalTTL sec" -ForegroundColor Green
        } catch {
            Write-Host "  [ERROR] $name : $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "[DONE] TTL restored to $normalTTL sec." -ForegroundColor Green
}

Write-Host ""
