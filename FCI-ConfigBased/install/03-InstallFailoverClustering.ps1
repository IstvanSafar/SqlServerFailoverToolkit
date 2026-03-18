$ErrorActionPreference = "Stop"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Failover Clustering Feature Installation" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Step 1: Checking current installation..." -ForegroundColor Yellow

$feature = Get-WindowsFeature -Name Failover-Clustering

if ($feature.Installed) {
    Write-Host "  [INFO] Failover Clustering is already installed" -ForegroundColor Yellow
    Write-Host "  Install State: $($feature.InstallState)" -ForegroundColor Gray
    Write-Host ""
    
    $response = Read-Host "Do you want to reinstall/repair? (Y/N)"
    if ($response -ne "Y" -and $response -ne "y") {
        Write-Host "Installation skipped." -ForegroundColor Yellow
        Write-Host ""
        Write-Host "To verify installation, run:" -ForegroundColor Cyan
        Write-Host "  .\utils\Check-ClusteringFeature.ps1" -ForegroundColor White
        exit 0
    }
}

Write-Host ""
Write-Host "Step 2: Installing Failover Clustering..." -ForegroundColor Yellow
Write-Host "  This may take several minutes..." -ForegroundColor Gray
Write-Host ""

$result = Install-WindowsFeature -Name Failover-Clustering -IncludeManagementTools

Write-Host ""
if ($result.Success) {
    Write-Host "  [OK] Installation completed successfully" -ForegroundColor Green
    
    if ($result.RestartNeeded -eq "Yes") {
        Write-Host ""
        Write-Host "========================================" -ForegroundColor Yellow
        Write-Host "  REBOOT REQUIRED!" -ForegroundColor Yellow
        Write-Host "========================================" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "Installation complete, but a reboot is required." -ForegroundColor Yellow
        Write-Host ""
    } else {
        Write-Host ""
        Write-Host "========================================" -ForegroundColor Green
        Write-Host "  Installation Complete!" -ForegroundColor Green
        Write-Host "========================================" -ForegroundColor Green
        Write-Host ""
    }
} else {
    Write-Host "  [ERROR] Installation failed!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Exit Code: $($result.ExitCode)" -ForegroundColor Red
    exit 1
}

Write-Host "Step 3: Verifying PowerShell module..." -ForegroundColor Yellow

try {
    Import-Module FailoverClusters -ErrorAction Stop
    $cmdCount = (Get-Command -Module FailoverClusters).Count
    Write-Host "  [OK] FailoverClusters module loaded" -ForegroundColor Green
    Write-Host "  Available commands: $cmdCount" -ForegroundColor Gray
} catch {
    Write-Host "  [WARNING] Module not available yet (reboot may be needed)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Next Steps" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "1. Run this script on BOTH SQL nodes (SQLNODE1 and SQLNODE2)" -ForegroundColor White
Write-Host ""
Write-Host "2. Reboot both nodes after installation:" -ForegroundColor White
Write-Host "   Restart-Computer -Force" -ForegroundColor Gray
Write-Host ""
Write-Host "3. Initialize shared storage (if not done yet):" -ForegroundColor White
Write-Host "   .\install\04-InitializeSharedStorage.ps1 (on SQLNODE1)" -ForegroundColor Gray
Write-Host ""
Write-Host "4. On LAB-DC, create cluster AD accounts (CNO + VCO):" -ForegroundColor White
Write-Host "   .\dc\01-CreateADAccounts.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "5. On SQLNODE1, create the Windows cluster:" -ForegroundColor White
Write-Host "   .\install\05-CreateCluster.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "6. Configure quorum:" -ForegroundColor White
Write-Host "   .\install\06-ConfigureQuorum.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "7. Install SQL Server FCI:" -ForegroundColor White
Write-Host "   .\install\07-InstallFCI.ps1 -Phase CreateFCI (SQLNODE1)" -ForegroundColor Gray
Write-Host "   .\install\07-InstallFCI.ps1 -Phase AddNode (SQLNODE2)" -ForegroundColor Gray
Write-Host ""

if ($result.RestartNeeded -eq "Yes") {
    Write-Host "[WARNING] REMEMBER TO REBOOT BEFORE CONTINUING!" -ForegroundColor Yellow
    Write-Host ""
    
    $reboot = Read-Host "Reboot now? (Y/N)"
    if ($reboot -eq "Y" -or $reboot -eq "y") {
        Write-Host "Rebooting in 10 seconds..." -ForegroundColor Yellow
        Start-Sleep -Seconds 10
        Restart-Computer -Force
    }
}
