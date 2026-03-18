$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-ConfigFromIni -ConfigPath "$RootDir\config.ini"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Network Configuration Fix Utility" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$NodeName = $env:COMPUTERNAME
$Gateway = $config.Network.Gateway
$DNS = $config.Network.DNSServer

$Node1Name = $config.SQL.Node1Name
$Node2Name = $config.SQL.Node2Name
$Node1IP = $config.SQL.Node1IP
$Node2IP = $config.SQL.Node2IP
$DCIP = $config.Network.DNSServer

$NodeIPs = @{
    $Node1Name = $Node1IP
    $Node2Name = $Node2IP
    "LAB-DC" = $DCIP
}

$IPAddress = $NodeIPs[$NodeName]

if (-not $IPAddress) {
    Write-Host "ERROR: Unknown node name: $NodeName" -ForegroundColor Red
    Write-Host "Expected nodes: $Node1Name, $Node2Name, or LAB-DC" -ForegroundColor Yellow
    $IPAddress = Read-Host "Enter IP address manually"
}

Write-Host "Current Node: $NodeName" -ForegroundColor Cyan
Write-Host "Target IP: $IPAddress" -ForegroundColor Cyan
Write-Host "Target Gateway: $Gateway" -ForegroundColor Cyan
Write-Host "Target DNS: $DNS" -ForegroundColor Cyan
Write-Host ""

$adapter = Get-NetAdapter | Where-Object Status -eq "Up" | Select-Object -First 1

if (-not $adapter) {
    Write-Host "ERROR: No active network adapter found!" -ForegroundColor Red
    exit 1
}

Write-Host "Active adapter: $($adapter.Name)" -ForegroundColor Green
Write-Host ""

Write-Host "Step 1: Removing old IP configuration..." -ForegroundColor Yellow
Remove-NetIPAddress -InterfaceAlias $adapter.Name -Confirm:$false -ErrorAction SilentlyContinue
Remove-NetRoute -InterfaceAlias $adapter.Name -Confirm:$false -ErrorAction SilentlyContinue
Write-Host "  Old configuration removed" -ForegroundColor Green

Write-Host ""
Write-Host "Step 2: Applying new configuration..." -ForegroundColor Yellow
Write-Host "  IP Address: $IPAddress/24" -ForegroundColor White
Write-Host "  Gateway: $Gateway" -ForegroundColor White
Write-Host "  DNS: $DNS" -ForegroundColor White

New-NetIPAddress -InterfaceAlias $adapter.Name -IPAddress $IPAddress -PrefixLength 24 -DefaultGateway $Gateway
Set-DnsClientServerAddress -InterfaceAlias $adapter.Name -ServerAddresses $DNS

Write-Host "  Configuration applied!" -ForegroundColor Green

Write-Host ""
Write-Host "Step 3: Testing connectivity..." -ForegroundColor Yellow
Start-Sleep -Seconds 2

$pingGateway = Test-Connection -ComputerName $Gateway -Count 2 -Quiet
$pingDNS = Test-Connection -ComputerName $DNS -Count 2 -Quiet
$pingInternet = Test-Connection -ComputerName "8.8.8.8" -Count 2 -Quiet

Write-Host "  Gateway ($Gateway): " -NoNewline
Write-Host $(if ($pingGateway) { "✓ OK" } else { "✗ FAIL" }) -ForegroundColor $(if ($pingGateway) { "Green" } else { "Red" })

Write-Host "  DNS ($DNS): " -NoNewline
Write-Host $(if ($pingDNS) { "✓ OK" } else { "✗ FAIL" }) -ForegroundColor $(if ($pingDNS) { "Green" } else { "Red" })

Write-Host "  Internet (8.8.8.8): " -NoNewline
Write-Host $(if ($pingInternet) { "✓ OK" } else { "✗ FAIL" }) -ForegroundColor $(if ($pingInternet) { "Green" } else { "Red" })

Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Network Fix Complete!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
