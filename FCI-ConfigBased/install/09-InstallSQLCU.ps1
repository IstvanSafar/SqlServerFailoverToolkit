$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  SQL Server 2019 Cumulative Update" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$SQLMediaPath = $Config.SQLInstallation.SQLMediaPath
$CUPath = "$SQLMediaPath\CU"

Write-Host "Checking SQL Server version..." -ForegroundColor Yellow

try {
    $instance = $Config.SQLInstallation.InstanceName
    if ($instance -eq "MSSQLSERVER") {
        $serviceName = "MSSQLSERVER"
    } else {
        $serviceName = "MSSQL`$$instance"
    }
    
    $sqlVersion = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.*\MSSQLServer\CurrentVersion" -ErrorAction Stop).CurrentVersion
    Write-Host "  Current Version: $sqlVersion" -ForegroundColor White
    
    $major = [int]($sqlVersion.Split('.')[0])
    $minor = [int]($sqlVersion.Split('.')[1])
    $build = [int]($sqlVersion.Split('.')[2])
    
    Write-Host "  Build Number: 15.$minor.$build" -ForegroundColor Gray
    
    if ($minor -ge 4000) {
        Write-Host "  [INFO] SQL Server appears to be on a recent CU" -ForegroundColor Green
        Write-Host ""
        $continue = Read-Host "Continue with update anyway? (Y/N)"
        if ($continue -ne "Y" -and $continue -ne "y") {
            Write-Host "Update cancelled." -ForegroundColor Yellow
            exit 0
        }
    } else {
        Write-Host "  [WARNING] SQL Server needs updating!" -ForegroundColor Yellow
    }
    
} catch {
    Write-Host "  [WARNING] Cannot detect SQL version" -ForegroundColor Yellow
    Write-Host "  Error: $_" -ForegroundColor Gray
}

Write-Host ""
Write-Host "Looking for CU installer..." -ForegroundColor Yellow

if (-not (Test-Path $CUPath)) {
    Write-Host ""
    Write-Host "ERROR: CU folder not found!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Expected location: $CUPath" -ForegroundColor White
    Write-Host ""
    Write-Host "Please download SQL Server 2019 CU from:" -ForegroundColor Yellow
    Write-Host "  https://learn.microsoft.com/en-us/sql/database-engine/install-windows/latest-updates-for-microsoft-sql-server" -ForegroundColor White
    Write-Host ""
    Write-Host "Recommended: SQL Server 2019 CU28 or latest" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Extract to: $CUPath" -ForegroundColor White
    Write-Host ""
    Write-Host "File should be named something like:" -ForegroundColor Gray
    Write-Host "  SQLServer2019-KB5037331-x64.exe (CU28)" -ForegroundColor Gray
    exit 1
}

$cuFiles = Get-ChildItem -Path $CUPath -Filter "SQLServer2019-KB*.exe" -ErrorAction SilentlyContinue

if ($cuFiles.Count -eq 0) {
    Write-Host ""
    Write-Host "ERROR: No CU installer found in $CUPath" -ForegroundColor Red
    Write-Host ""
    Write-Host "Please download and place the CU .exe file there." -ForegroundColor Yellow
    exit 1
}

if ($cuFiles.Count -gt 1) {
    Write-Host ""
    Write-Host "Multiple CU files found:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $cuFiles.Count; $i++) {
        Write-Host "  [$i] $($cuFiles[$i].Name)" -ForegroundColor White
    }
    Write-Host ""
    $selection = Read-Host "Select which one to install (0-$($cuFiles.Count-1))"
    $cuFile = $cuFiles[$selection]
} else {
    $cuFile = $cuFiles[0]
}

Write-Host "  Found: $($cuFile.Name)" -ForegroundColor Green
Write-Host ""

Write-Host "Installing Cumulative Update..." -ForegroundColor Yellow
Write-Host "  This may take 10-30 minutes..." -ForegroundColor Gray
Write-Host "  SQL Server services will restart automatically" -ForegroundColor Gray
Write-Host ""

$setupArgs = @(
    "/qs"  # Quiet with progress bar (better than /quiet for visibility)
    "/IAcceptSQLServerLicenseTerms"
    "/Action=Patch"
    "/AllInstances"
)

Write-Host "Starting installation..." -ForegroundColor Cyan
Write-Host "[INFO] Progress bar will be shown (/qs mode)" -ForegroundColor Cyan
Write-Host "Command: $($cuFile.FullName) $setupArgs" -ForegroundColor Gray
Write-Host ""

$process = Start-Process -FilePath $cuFile.FullName -ArgumentList $setupArgs -Wait -PassThru

$ExitCode = $process.ExitCode

Write-Host ""
if ($ExitCode -eq 0 -or $ExitCode -eq 3010) {
    Write-Host "========================================" -ForegroundColor Green
    Write-Host "  CU Installation Complete!" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Green
    Write-Host ""
    
    if ($ExitCode -eq 3010) {
        Write-Host "A REBOOT IS REQUIRED!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "Please reboot this server before continuing." -ForegroundColor Yellow
        Write-Host ""
        $reboot = Read-Host "Reboot now? (Y/N)"
        if ($reboot -eq "Y" -or $reboot -eq "y") {
            Write-Host "Rebooting in 10 seconds..." -ForegroundColor Yellow
            Start-Sleep -Seconds 10
            Restart-Computer -Force
        }
    }
    
    Write-Host "Verify new version after services restart:" -ForegroundColor Cyan
    Write-Host "  SELECT @@VERSION" -ForegroundColor Gray
    Write-Host ""
    Write-Host "IMPORTANT: Run this script on BOTH SQL nodes!" -ForegroundColor Yellow
    Write-Host "  SQLNODE1 and SQLNODE2 must have the same CU level" -ForegroundColor Yellow
    
} else {
    Write-Host "========================================" -ForegroundColor Red
    Write-Host "  CU Installation FAILED!" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Red
    Write-Host ""
    Write-Host "Exit Code: $ExitCode" -ForegroundColor Red
    Write-Host ""
    Write-Host "Check logs at:" -ForegroundColor Yellow
    Write-Host "  C:\Program Files\Microsoft SQL Server\150\Setup Bootstrap\Log" -ForegroundColor White
    exit $ExitCode
}
