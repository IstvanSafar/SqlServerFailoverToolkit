# Check SQL Network Name resource parameters
$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Network Name Resource Parameters" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$networkNameResource = Get-ClusterResource "SQL Network Name (SQLFCI01)"

Write-Host "Resource Details:" -ForegroundColor Green
$networkNameResource | Format-List Name, State, OwnerNode, ResourceType, OwnerGroup

Write-Host ""
Write-Host "Resource Parameters:" -ForegroundColor Green
Write-Host "===================" -ForegroundColor Green
Write-Host ""

Get-ClusterParameter -InputObject $networkNameResource | Format-Table Name, Value -AutoSize

Write-Host ""
Write-Host "Checking DNS Name parameter specifically:" -ForegroundColor Yellow
$dnsNameParam = Get-ClusterParameter -InputObject $networkNameResource -Name "Name"
Write-Host "  DNS Name (Name parameter): $($dnsNameParam.Value)" -ForegroundColor White

Write-Host ""
Write-Host "Checking DnsName parameter:" -ForegroundColor Yellow
$dnsParam = Get-ClusterParameter -InputObject $networkNameResource -Name "DnsName" -ErrorAction SilentlyContinue
if ($dnsParam) {
    Write-Host "  DnsName parameter: $($dnsParam.Value)" -ForegroundColor White
} else {
    Write-Host "  DnsName parameter: Not found (this is normal)" -ForegroundColor Gray
}

Write-Host ""
