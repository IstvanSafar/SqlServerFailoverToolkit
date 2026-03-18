<#
.SYNOPSIS
    Installs SQL Server PowerShell module (SqlServer)

.DESCRIPTION
    Installs the SqlServer PowerShell module which provides Invoke-Sqlcmd
    and other SQL Server management cmdlets.

.NOTES
    Requires Administrator rights and internet connection
#>

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server PowerShell Module Installation" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Check if already installed
$module = Get-Module -ListAvailable -Name SqlServer

if ($module) {
    Write-Host "[INFO] SqlServer module is already installed" -ForegroundColor Green
    Write-Host "  Version: $($module.Version)" -ForegroundColor White
    Write-Host "  Path: $($module.ModuleBase)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[INFO] Testing Invoke-Sqlcmd..." -ForegroundColor Cyan
    Import-Module SqlServer -ErrorAction SilentlyContinue
    if (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue) {
        Write-Host "[OK] Invoke-Sqlcmd is available!" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Module installed but Invoke-Sqlcmd not available" -ForegroundColor Yellow
        Write-Host "[INFO] Try importing manually: Import-Module SqlServer" -ForegroundColor Cyan
    }
    exit 0
}

Write-Host "[INFO] SqlServer module not found, installing..." -ForegroundColor Yellow
Write-Host ""

# Check admin rights
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "[ERROR] Administrator rights required!" -ForegroundColor Red
    Write-Host "[INFO] Right-click PowerShell and 'Run as Administrator'" -ForegroundColor Yellow
    exit 1
}

# Install module
try {
    Write-Host "[INFO] Installing SqlServer module from PowerShell Gallery..." -ForegroundColor Cyan
    Write-Host "[INFO] This may take 1-2 minutes..." -ForegroundColor Gray
    Write-Host ""

    Install-Module -Name SqlServer -Scope AllUsers -Force -AllowClobber -ErrorAction Stop

    Write-Host ""
    Write-Host "[OK] SqlServer module installed successfully!" -ForegroundColor Green
    Write-Host ""

    # Import and test
    Write-Host "[INFO] Testing module..." -ForegroundColor Cyan
    Import-Module SqlServer -ErrorAction Stop

    if (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue) {
        Write-Host "[OK] Invoke-Sqlcmd is now available!" -ForegroundColor Green
        Write-Host ""
        Write-Host "[SUCCESS] Installation complete!" -ForegroundColor Green
        Write-Host "[INFO] You can now run the DNS cutover test scripts" -ForegroundColor Cyan
    } else {
        Write-Host "[WARNING] Module installed but Invoke-Sqlcmd not found" -ForegroundColor Yellow
    }

} catch {
    Write-Host "[ERROR] Installation failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Check internet connection" -ForegroundColor White
    Write-Host "  2. Try manually:" -ForegroundColor White
    Write-Host "     Install-Module -Name SqlServer -Scope CurrentUser" -ForegroundColor Gray
    Write-Host "  3. Or install SQL Server Management Studio (includes module)" -ForegroundColor White
    exit 1
}

Write-Host ""
