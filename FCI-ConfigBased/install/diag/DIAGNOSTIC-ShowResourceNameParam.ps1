# Check the actual "Name" parameter of SQL Network Name resource
$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Network Name Resource - Name Parameter Check" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Get the SQL Network Name resource
$sqlNetworkName = Get-ClusterResource | Where-Object { $_.Name -like '*SQL Network Name*SQLFCI01*' }

if (-not $sqlNetworkName) {
    Write-Host "[ERROR] Cannot find SQL Network Name resource!" -ForegroundColor Red
    exit 1
}

Write-Host "[OK] Found resource:" -ForegroundColor Green
Write-Host "  Display Name: '$($sqlNetworkName.Name)'" -ForegroundColor White
Write-Host "  Resource Type: $($sqlNetworkName.ResourceType)" -ForegroundColor White
Write-Host "  State: $($sqlNetworkName.State)" -ForegroundColor White
Write-Host ""

# Get the Name parameter
Write-Host "Checking internal 'Name' parameter (DNS name):" -ForegroundColor Yellow
Write-Host ""

$nameParam = Get-ClusterParameter -InputObject $sqlNetworkName -Name "Name"

Write-Host "  Parameter Name: $($nameParam.Name)" -ForegroundColor Cyan
Write-Host "  Parameter Value: '$($nameParam.Value)'" -ForegroundColor Cyan
Write-Host ""

if ($nameParam.Value -eq "SQLFCI01") {
    Write-Host "[OK] Name parameter is CORRECT! Value = 'SQLFCI01'" -ForegroundColor Green
    Write-Host ""
    Write-Host "This means the resource configuration is CORRECT." -ForegroundColor Green
    Write-Host "The AddNode failure is likely a different issue (Node2 access?)." -ForegroundColor Yellow
} else {
    Write-Host "[ERROR] Name parameter is WRONG!" -ForegroundColor Red
    Write-Host "  Expected: 'SQLFCI01'" -ForegroundColor White
    Write-Host "  Actual: '$($nameParam.Value)'" -ForegroundColor White
    Write-Host ""
    Write-Host "This might be the cause of the AddNode failure!" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "All parameters of this resource:" -ForegroundColor Cyan
Write-Host "=================================" -ForegroundColor Cyan
Write-Host ""

Get-ClusterParameter -InputObject $sqlNetworkName | Format-Table Name, Value -AutoSize

Write-Host ""
