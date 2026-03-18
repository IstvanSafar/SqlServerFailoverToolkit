$ErrorActionPreference = "Continue"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-ConfigFromIni -ConfigPath "$RootDir\config.ini"

$Gateway = $config.Network.Gateway
$DNS = $config.Network.DNSServer
$DomainName = $config.Domain.DomainName

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Network Diagnostics" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Expected Configuration:" -ForegroundColor Yellow
Write-Host "  Gateway: $Gateway" -ForegroundColor Gray
Write-Host "  DNS Server: $DNS" -ForegroundColor Gray
Write-Host "  Domain: $DomainName" -ForegroundColor Gray
Write-Host ""

Write-Host "1. Network Adapters:" -ForegroundColor Yellow
Get-NetAdapter | Select-Object Name, Status, LinkSpeed, MacAddress | Format-Table -AutoSize

Write-Host ""
Write-Host "2. IP Configuration:" -ForegroundColor Yellow
Get-NetIPAddress -AddressFamily IPv4 | 
    Where-Object { $_.InterfaceAlias -notlike "*Loopback*" } |
    Select-Object InterfaceAlias, IPAddress, PrefixLength | Format-Table -AutoSize

Write-Host ""
Write-Host "3. Default Gateway:" -ForegroundColor Yellow
$routes = Get-NetRoute -DestinationPrefix "0.0.0.0/0" | 
    Select-Object InterfaceAlias, NextHop, RouteMetric
$routes | Format-Table -AutoSize

if ($routes.NextHop -contains $Gateway) {
    Write-Host "  [OK] Gateway $Gateway is configured" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] Expected gateway $Gateway not found" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "4. DNS Servers:" -ForegroundColor Yellow
$dnsConfig = Get-DnsClientServerAddress -AddressFamily IPv4 | 
    Where-Object { $_.ServerAddresses.Count -gt 0 }
$dnsConfig | Select-Object InterfaceAlias, ServerAddresses | Format-Table -AutoSize

$dnsFound = $false
foreach ($adapter in $dnsConfig) {
    if ($adapter.ServerAddresses -contains $DNS) {
        $dnsFound = $true
        break
    }
}

if ($dnsFound) {
    Write-Host "  [OK] DNS server $DNS is configured" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] Expected DNS $DNS not found" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "5. Connectivity Tests:" -ForegroundColor Yellow

$targets = @{
    "Gateway ($Gateway)" = $Gateway
    "DNS Server ($DNS)" = $DNS
    "Cloudflare DNS" = "1.1.1.1"
    "Google DNS" = "8.8.8.8"
    "Internet (google.com)" = "google.com"
}

foreach ($target in $targets.GetEnumerator()) {
    $result = Test-Connection -ComputerName $target.Value -Count 2 -Quiet
    $status = if ($result) { "✓ OK" } else { "✗ FAILED" }
    $color = if ($result) { "Green" } else { "Red" }
    Write-Host "  $($target.Key): " -NoNewline
    Write-Host $status -ForegroundColor $color
}

Write-Host ""
Write-Host "6. DNS Resolution Test:" -ForegroundColor Yellow
try {
    $dnsTest = Resolve-DnsName $DomainName -ErrorAction Stop
    Write-Host "  Domain Resolution ($DomainName): " -NoNewline
    Write-Host "✓ OK" -ForegroundColor Green
    Write-Host "    Resolved to: $($dnsTest[0].IPAddress)" -ForegroundColor Gray
}
catch {
    Write-Host "  Domain Resolution ($DomainName): " -NoNewline
    Write-Host "✗ FAILED" -ForegroundColor Red
}

try {
    $internetTest = Resolve-DnsName google.com -ErrorAction Stop
    Write-Host "  Internet Resolution (google.com): " -NoNewline
    Write-Host "✓ OK" -ForegroundColor Green
}
catch {
    Write-Host "  Internet Resolution (google.com): " -NoNewline
    Write-Host "✗ FAILED" -ForegroundColor Red
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Diagnostics Complete" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
