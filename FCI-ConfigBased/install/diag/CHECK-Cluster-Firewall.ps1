# ============================================================================
# Quick Check: Cluster Firewall Rules
# ============================================================================
# Verifies that Windows Failover Cluster firewall rules are enabled
# ============================================================================

Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  Cluster Firewall Rules Check" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# 1. Failover Clusters Display Group
# ============================================================================
Write-Host "[CHECK 1] Failover Clusters Rules" -ForegroundColor Yellow
Write-Host ""

$fcRules = Get-NetFirewallRule -DisplayGroup "Failover Clusters" -ErrorAction SilentlyContinue

if ($fcRules) {
    $enabledCount = ($fcRules | Where-Object {$_.Enabled -eq $true}).Count
    $totalCount = $fcRules.Count

    Write-Host "  Total rules:   $totalCount" -ForegroundColor White
    Write-Host "  Enabled rules: $enabledCount" -ForegroundColor $(if($enabledCount -gt 0){"Green"}else{"Red"})
    Write-Host ""

    if ($enabledCount -eq 0) {
        Write-Host "  [WARNING] No Failover Cluster rules enabled!" -ForegroundColor Red
        Write-Host "  [ACTION] Enable with: Set-NetFirewallRule -DisplayGroup 'Failover Clusters' -Enabled True -Profile Domain" -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] Failover Cluster rules are enabled" -ForegroundColor Green

        # Show first 5 rules
        Write-Host ""
        Write-Host "  Sample rules:" -ForegroundColor Cyan
        $fcRules | Where-Object {$_.Enabled -eq $true} | Select-Object -First 5 | Format-Table DisplayName, Direction, Profile -AutoSize
    }
} else {
    Write-Host "  [ERROR] Failover Clusters rule group NOT FOUND!" -ForegroundColor Red
    Write-Host "  [CAUSE] Failover Clustering feature may not be installed" -ForegroundColor Yellow
    Write-Host "  [ACTION] Install: Install-WindowsFeature Failover-Clustering -IncludeManagementTools" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# 2. File and Printer Sharing (SMB for cluster disks)
# ============================================================================
Write-Host "[CHECK 2] File and Printer Sharing (SMB)" -ForegroundColor Yellow
Write-Host ""

$smbRules = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -ErrorAction SilentlyContinue

if ($smbRules) {
    $enabledCount = ($smbRules | Where-Object {$_.Enabled -eq $true}).Count
    $totalCount = $smbRules.Count

    Write-Host "  Total rules:   $totalCount" -ForegroundColor White
    Write-Host "  Enabled rules: $enabledCount" -ForegroundColor $(if($enabledCount -gt 0){"Green"}else{"Red"})
    Write-Host ""

    if ($enabledCount -eq 0) {
        Write-Host "  [WARNING] No File Sharing rules enabled!" -ForegroundColor Red
        Write-Host "  [ACTION] Enable with: Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled True -Profile Domain" -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] File and Printer Sharing enabled" -ForegroundColor Green
    }
} else {
    Write-Host "  [ERROR] File and Printer Sharing rule group NOT FOUND!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# 3. Specific Cluster Ports
# ============================================================================
Write-Host "[CHECK 3] Cluster-Critical Ports" -ForegroundColor Yellow
Write-Host ""

$portCheck = @(
    @{Port=3343; Protocol="UDP"; Description="Cluster Network Driver"},
    @{Port=135;  Protocol="TCP"; Description="RPC Endpoint Mapper"},
    @{Port=445;  Protocol="TCP"; Description="SMB (Shared Disk)"},
    @{Port=137;  Protocol="UDP"; Description="NetBIOS Name Service"},
    @{Port=139;  Protocol="TCP"; Description="NetBIOS Session"}
)

foreach ($item in $portCheck) {
    $rules = Get-NetFirewallRule | Where-Object {
        $_.Enabled -eq $true -and $_.Direction -eq 'Inbound'
    } | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue | Where-Object {
        $_.LocalPort -eq $item.Port -and $_.Protocol -eq $item.Protocol
    }

    if ($rules) {
        Write-Host "  [OK] $($item.Port)/$($item.Protocol) : OPEN ($($item.Description))" -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] $($item.Port)/$($item.Protocol) : NO RULE ($($item.Description))" -ForegroundColor Yellow
    }
}

Write-Host ""

# ============================================================================
# 4. Summary
# ============================================================================
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  Summary" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""

$issues = @()

if (-not $fcRules -or ($fcRules | Where-Object {$_.Enabled -eq $true}).Count -eq 0) {
    $issues += "Failover Cluster rules not enabled"
}

if (-not $smbRules -or ($smbRules | Where-Object {$_.Enabled -eq $true}).Count -eq 0) {
    $issues += "File and Printer Sharing not enabled"
}

if ($issues.Count -eq 0) {
    Write-Host "[OK] Cluster firewall configuration looks good!" -ForegroundColor Green
    Write-Host ""
    Write-Host "[INFO] Cluster communication should work properly" -ForegroundColor Cyan
} else {
    Write-Host "[ISSUES FOUND]:" -ForegroundColor Red
    Write-Host ""
    foreach ($issue in $issues) {
        Write-Host "  - $issue" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "[RECOMMENDED ACTION]:" -ForegroundColor Yellow
    Write-Host "  Enable cluster firewall rules:" -ForegroundColor White
    Write-Host "    Set-NetFirewallRule -DisplayGroup 'Failover Clusters' -Enabled True -Profile Domain" -ForegroundColor Gray
    Write-Host "    Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled True -Profile Domain" -ForegroundColor Gray
}

Write-Host ""
