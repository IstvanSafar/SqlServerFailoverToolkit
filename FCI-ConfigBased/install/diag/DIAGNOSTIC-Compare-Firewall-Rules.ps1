<#
.SYNOPSIS
    Compare firewall rules between Node1 and Node2.

.DESCRIPTION
    This diagnostic script compares SQL Server FCI firewall rules
    between two cluster nodes to identify missing rules.

.NOTES
    Author: István Sáfár
    Date: 2025-11-05
#>

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI Firewall Rules Comparison" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$currentNode = $env:COMPUTERNAME

Write-Host "[INFO] Current node: $currentNode" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# SQL Server FCI Firewall Rules
# ============================================================================
Write-Host "[SQL SERVER FCI RULES]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlFciRules = Get-NetFirewallRule | Where-Object { $_.DisplayName -like "*SQL Server FCI*" }

if ($sqlFciRules) {
    Write-Host "[OK] Found $($sqlFciRules.Count) SQL Server FCI firewall rule(s)" -ForegroundColor Green
    Write-Host ""

    $sqlFciRules | ForEach-Object {
        $rule = $_

        # Get port information
        $portFilter = $rule | Get-NetFirewallPortFilter

        Write-Host "Rule: $($rule.DisplayName)" -ForegroundColor Cyan
        Write-Host "  Enabled: $($rule.Enabled)" -ForegroundColor White
        Write-Host "  Direction: $($rule.Direction)" -ForegroundColor White
        Write-Host "  Action: $($rule.Action)" -ForegroundColor White
        Write-Host "  Profile: $($rule.Profile)" -ForegroundColor White
        Write-Host "  Protocol: $($portFilter.Protocol)" -ForegroundColor White
        Write-Host "  Local Port: $($portFilter.LocalPort)" -ForegroundColor White
        Write-Host ""
    }
} else {
    Write-Host "[ERROR] NO SQL Server FCI firewall rules found!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION] Run this to create missing rules:" -ForegroundColor Yellow
    Write-Host "  cd C:\SQLFCIToolkit\FCI-ConfigBased\install" -ForegroundColor White
    Write-Host "  .\08-OpenFirewall.ps1" -ForegroundColor White
    Write-Host ""
}

# ============================================================================
# Expected Rules
# ============================================================================
Write-Host "[EXPECTED RULES]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$expectedRules = @(
    @{Name="SQL Server FCI - Engine Port 1433 (TCP-In)"; Port="1433"; Protocol="TCP"},
    @{Name="SQL Server FCI - Browser Service (UDP-In)"; Port="1434"; Protocol="UDP"},
    @{Name="SQL Server FCI - DAC (TCP-In)"; Port="1434"; Protocol="TCP"},
    @{Name="SQL Server FCI - RPC Endpoint Mapper (TCP-In)"; Port="135"; Protocol="TCP"}
)

foreach ($expected in $expectedRules) {
    $found = $sqlFciRules | Where-Object { $_.DisplayName -eq $expected.Name }

    if ($found) {
        Write-Host "[OK] $($expected.Name)" -ForegroundColor Green
    } else {
        Write-Host "[MISSING] $($expected.Name) ($($expected.Protocol) $($expected.Port))" -ForegroundColor Red
    }
}

# ============================================================================
# Predefined Rule Groups
# ============================================================================
Write-Host "`n[PREDEFINED RULE GROUPS]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "File and Printer Sharing: " -NoNewline
$fpsEnabled = (Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -Enabled True -ErrorAction SilentlyContinue).Count
if ($fpsEnabled -gt 0) {
    Write-Host "$fpsEnabled rules enabled" -ForegroundColor Green
} else {
    Write-Host "DISABLED" -ForegroundColor Red
}

Write-Host "Failover Clusters: " -NoNewline
$fcEnabled = (Get-NetFirewallRule -DisplayGroup "Failover Clusters" -Enabled True -ErrorAction SilentlyContinue).Count
if ($fcEnabled -gt 0) {
    Write-Host "$fcEnabled rules enabled" -ForegroundColor Green
} else {
    Write-Host "DISABLED" -ForegroundColor Red
}

Write-Host "Windows Remote Management: " -NoNewline
$wrmEnabled = (Get-NetFirewallRule -DisplayGroup "Windows Remote Management" -Enabled True -ErrorAction SilentlyContinue).Count
if ($wrmEnabled -gt 0) {
    Write-Host "$wrmEnabled rules enabled" -ForegroundColor Green
} else {
    Write-Host "DISABLED" -ForegroundColor Red
}

Write-Host "Remote Shutdown: " -NoNewline
$rsEnabled = (Get-NetFirewallRule -DisplayGroup "Remote Shutdown" -Enabled True -ErrorAction SilentlyContinue).Count
if ($rsEnabled -gt 0) {
    Write-Host "$rsEnabled rules enabled" -ForegroundColor Green
} else {
    Write-Host "DISABLED" -ForegroundColor Red
}

# ============================================================================
# Network Profiles
# ============================================================================
Write-Host "`n[NETWORK PROFILES]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$networkProfiles = Get-NetConnectionProfile
$networkProfiles | Format-Table InterfaceAlias, NetworkCategory, IPv4Connectivity -AutoSize

# ============================================================================
# Firewall Profile Status
# ============================================================================
Write-Host "[FIREWALL PROFILE STATUS]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Get-NetFirewallProfile | Format-Table Name, Enabled, DefaultInboundAction, DefaultOutboundAction -AutoSize

# ============================================================================
# Summary
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Complete" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if (-not $sqlFciRules) {
    Write-Host "[ACTION REQUIRED] Run 08-OpenFirewall.ps1 to create missing rules!" -ForegroundColor Red
    Write-Host ""
}
