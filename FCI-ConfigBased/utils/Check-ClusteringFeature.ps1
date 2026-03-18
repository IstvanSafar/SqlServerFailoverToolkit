$ErrorActionPreference = "Stop"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Failover Clustering Status Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Checking Failover Clustering feature..." -ForegroundColor Yellow

$feature = Get-WindowsFeature -Name Failover-Clustering

Write-Host "  Feature Name: $($feature.DisplayName)" -ForegroundColor White
Write-Host "  Install State: $($feature.InstallState)" -ForegroundColor $(if($feature.Installed){"Green"}else{"Red"})
Write-Host "  Installed: $($feature.Installed)" -ForegroundColor $(if($feature.Installed){"Green"}else{"Red"})

if (-not $feature.Installed) {
    Write-Host ""
    Write-Host "ERROR: Failover Clustering is NOT installed!" -ForegroundColor Red
    Write-Host ""
    Write-Host "To fix, run:" -ForegroundColor Yellow
    Write-Host "  .\install\05-InstallFailoverClustering.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "Or manually install:" -ForegroundColor Yellow
    Write-Host "  Install-WindowsFeature -Name Failover-Clustering -IncludeManagementTools" -ForegroundColor White
    exit 1
}

Write-Host ""
Write-Host "Checking PowerShell module..." -ForegroundColor Yellow

try {
    Import-Module FailoverClusters -ErrorAction Stop
    Write-Host "  [OK] FailoverClusters module loaded successfully" -ForegroundColor Green
    
    $commands = Get-Command -Module FailoverClusters | Select-Object -First 5
    Write-Host "  Available commands (sample):" -ForegroundColor Gray
    foreach ($cmd in $commands) {
        Write-Host "    - $($cmd.Name)" -ForegroundColor Gray
    }
} catch {
    Write-Host "  [ERROR] Cannot load FailoverClusters module!" -ForegroundColor Red
    Write-Host "  Error: $_" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Checking RSAT-Clustering-PowerShell..." -ForegroundColor Yellow

$rsat = Get-WindowsFeature -Name RSAT-Clustering-PowerShell

Write-Host "  Install State: $($rsat.InstallState)" -ForegroundColor $(if($rsat.Installed){"Green"}else{"Yellow"})

if (-not $rsat.Installed) {
    Write-Host "  [WARNING] PowerShell tools not installed" -ForegroundColor Yellow
    Write-Host "  Installing now..." -ForegroundColor Yellow
    Install-WindowsFeature -Name RSAT-Clustering-PowerShell
    Write-Host "  [OK] Installed" -ForegroundColor Green
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Failover Clustering Ready!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "You can now run:" -ForegroundColor Cyan
Write-Host "  .\install\06-CreateCluster.ps1" -ForegroundColor White
