<#
.SYNOPSIS
    Opens firewall ports for SQL Server FCI (SIMPLIFIED VERSION).

.DESCRIPTION
    Creates minimal firewall rules for SQL Server FCI:
    - SQL Server Engine port (1433 TCP - default)
    - SQL Browser Service (1434 UDP)
    - Dedicated Admin Connection (1434 TCP)

    NOTES:
    - Only creates rules if they don't already exist
    - Uses Domain profile only (not Any/Public)
    - Does NOT touch cluster rules (Failover Clusters, File Sharing)
      Those are automatically enabled by Windows when you install the
      Failover Clustering feature.

.NOTES
    Author: István Sáfár
    Date: 2026-01-03
    Version: 2.0 (Simplified)

    Prerequisites:
    - Run as Administrator
    - Run on BOTH nodes (Node1 and Node2)
    - Windows Firewall enabled

.EXAMPLE
    .\08-OpenFirewall.ps1
    Creates SQL Server firewall rules if they don't exist
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI - Firewall Configuration (Simplified)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config
$Config = Get-Config
$sqlPort = Get-ConfigValue -Config $Config -Section "FCI" -Key "Port" -Default "1433"
$fciName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"

Write-Host "[CONFIG] Configuration:" -ForegroundColor Cyan
Write-Host "  SQL Port: $sqlPort" -ForegroundColor White
Write-Host "  FCI Name: $fciName" -ForegroundColor White
Write-Host ""

# ============================================================================
# Define firewall rules to create
# ============================================================================
$firewallRules = @(
    @{
        DisplayName = "SQL Server - Engine Port $sqlPort"
        Protocol    = "TCP"
        LocalPort   = $sqlPort
        Description = "SQL Server FCI Engine"
    },
    @{
        DisplayName = "SQL Server - Browser Service (UDP)"
        Protocol    = "UDP"
        LocalPort   = 1434
        Description = "SQL Browser service for instance discovery"
    },
    @{
        DisplayName = "SQL Server - DAC (TCP)"
        Protocol    = "TCP"
        LocalPort   = 1434
        Description = "Dedicated Admin Connection (DAC)"
    }
)

# ============================================================================
# Create firewall rules
# ============================================================================
Write-Host "[INFO] Creating SQL Server firewall rules..." -ForegroundColor Cyan
Write-Host ""

$created = 0
$skipped = 0

foreach ($rule in $firewallRules) {
    $existingRule = Get-NetFirewallRule -DisplayName $rule.DisplayName -ErrorAction SilentlyContinue

    if ($existingRule) {
        Write-Host "[SKIP] $($rule.DisplayName)" -ForegroundColor Yellow
        Write-Host "       Rule already exists (enabled: $($existingRule.Enabled))" -ForegroundColor Gray
        $skipped++
    } else {
        Write-Host "[CREATE] $($rule.DisplayName)" -ForegroundColor Green
        Write-Host "         Protocol: $($rule.Protocol), Port: $($rule.LocalPort)" -ForegroundColor Gray

        New-NetFirewallRule `
            -DisplayName $rule.DisplayName `
            -Direction Inbound `
            -Protocol $rule.Protocol `
            -LocalPort $rule.LocalPort `
            -Action Allow `
            -Enabled True `
            -Profile Domain `
            -Description $rule.Description | Out-Null

        Write-Host "         [OK] Created successfully" -ForegroundColor Green
        $created++
    }

    Write-Host ""
}

# ============================================================================
# Verify cluster rules (informational only - do NOT modify)
# ============================================================================
Write-Host "[INFO] Checking cluster firewall rules (informational)..." -ForegroundColor Cyan
Write-Host ""

$fcRules = Get-NetFirewallRule -DisplayGroup "Failover Clusters" -ErrorAction SilentlyContinue
$smbRules = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -ErrorAction SilentlyContinue

if ($fcRules) {
    $fcEnabled = ($fcRules | Where-Object {$_.Enabled -eq $true}).Count
    Write-Host "  Failover Clusters:       $fcEnabled rules enabled" -ForegroundColor $(if($fcEnabled -gt 0){"Green"}else{"Yellow"})
} else {
    Write-Host "  Failover Clusters:       NOT FOUND (install Failover Clustering feature)" -ForegroundColor Yellow
}

if ($smbRules) {
    $smbEnabled = ($smbRules | Where-Object {$_.Enabled -eq $true}).Count
    Write-Host "  File and Printer Sharing: $smbEnabled rules enabled" -ForegroundColor $(if($smbEnabled -gt 0){"Green"}else{"Yellow"})
} else {
    Write-Host "  File and Printer Sharing: NOT FOUND" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# Summary
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Firewall Configuration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[SUMMARY]:" -ForegroundColor Cyan
Write-Host "  Created: $created rules" -ForegroundColor $(if($created -gt 0){"Green"}else{"White"})
Write-Host "  Skipped: $skipped rules (already exist)" -ForegroundColor $(if($skipped -gt 0){"Yellow"}else{"White"})
Write-Host ""

Write-Host "[SQL SERVER PORTS]:" -ForegroundColor Cyan
Write-Host "  $sqlPort (TCP)    - SQL Server Engine" -ForegroundColor White
Write-Host "  1434 (UDP)        - SQL Browser Service" -ForegroundColor White
Write-Host "  1434 (TCP)        - Dedicated Admin Connection (DAC)" -ForegroundColor White
Write-Host ""

Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
Write-Host "  - Run this script on BOTH nodes (Node1 and Node2)" -ForegroundColor White
Write-Host "  - Cluster rules are managed automatically by Windows" -ForegroundColor White
Write-Host "  - All rules use Domain profile only (secure)" -ForegroundColor White
Write-Host ""

Write-Host "[VERIFICATION]:" -ForegroundColor Cyan
Write-Host "  Check rules: Get-NetFirewallRule -DisplayName 'SQL Server*'" -ForegroundColor Gray
Write-Host "  Test connection: sqlcmd -S $fciName -Q 'SELECT @@SERVERNAME'" -ForegroundColor Gray
Write-Host ""
