$ErrorActionPreference = "Continue"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-ConfigFromIni -ConfigPath "$RootDir\config.ini"

$DomainName = $config.Domain.DomainName
$DomainNetBIOS = $config.Domain.NetBIOSName

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Domain Membership Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$computerSystem = Get-WmiObject -Class Win32_ComputerSystem

Write-Host "Computer Information:" -ForegroundColor Yellow
Write-Host "  Computer Name: $($computerSystem.Name)" -ForegroundColor White
Write-Host "  Domain: $($computerSystem.Domain)" -ForegroundColor White
Write-Host "  Part of Domain: $($computerSystem.PartOfDomain)" -ForegroundColor White
Write-Host "  Workgroup: $($computerSystem.Workgroup)" -ForegroundColor White
Write-Host ""

if ($computerSystem.PartOfDomain) {
    Write-Host "STATUS: Computer IS joined to domain" -ForegroundColor Green
    Write-Host "  Domain: $($computerSystem.Domain)" -ForegroundColor Green
    Write-Host "  FQDN: $($computerSystem.Name).$($computerSystem.Domain)" -ForegroundColor Green
    
    if ($computerSystem.Domain -eq $DomainName) {
        Write-Host "  [OK] Joined to correct domain ($DomainName)" -ForegroundColor Green
    } else {
        Write-Host "  [WARNING] Expected domain: $DomainName" -ForegroundColor Yellow
        Write-Host "            Current domain: $($computerSystem.Domain)" -ForegroundColor Yellow
    }
    
    Write-Host ""
    Write-Host "Current User Information:" -ForegroundColor Yellow
    Write-Host "  Username: $env:USERNAME" -ForegroundColor White
    Write-Host "  User Domain: $env:USERDOMAIN" -ForegroundColor White
    Write-Host ""
    
    if ($env:USERDOMAIN -eq $env:COMPUTERNAME) {
        Write-Host "  [NOTE] Logged in with LOCAL account" -ForegroundColor Yellow
        Write-Host "         For domain operations, log in as: $DomainNetBIOS\Administrator" -ForegroundColor Yellow
    }
    else {
        Write-Host "  [OK] Logged in with DOMAIN account" -ForegroundColor Green
    }
    
    Write-Host ""
    Write-Host "Testing Domain Controller connectivity..." -ForegroundColor Yellow
    
    try {
        $dcTest = Test-ComputerSecureChannel -Verbose
        if ($dcTest) {
            Write-Host "  [OK] Secure channel to DC is healthy" -ForegroundColor Green
        }
        else {
            Write-Host "  [ERROR] Secure channel to DC failed" -ForegroundColor Red
        }
    } catch {
        Write-Host "  [WARNING] Could not test secure channel: $_" -ForegroundColor Yellow
    }
    
    Write-Host ""
    Write-Host "Domain Controllers:" -ForegroundColor Yellow
    try {
        $dcs = [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain().DomainControllers
        foreach ($dc in $dcs) {
            Write-Host "  - $($dc.Name) ($($dc.IPAddress))" -ForegroundColor White
        }
    }
    catch {
        Write-Host "  [INFO] Could not enumerate DCs (requires domain account)" -ForegroundColor Gray
    }
}
else {
    Write-Host "STATUS: Computer is NOT in domain" -ForegroundColor Red
    Write-Host "  Workgroup: $($computerSystem.Workgroup)" -ForegroundColor Red
    Write-Host "  Expected domain: $DomainName" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "DNS Configuration:" -ForegroundColor Yellow
$dnsServers = Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses.Count -gt 0 }
foreach ($adapter in $dnsServers) {
    Write-Host "  $($adapter.InterfaceAlias): $($adapter.ServerAddresses -join ', ')" -ForegroundColor White
}

Write-Host ""
Write-Host "Can resolve domain?" -ForegroundColor Yellow
try {
    $domainResolve = Resolve-DnsName $DomainName -ErrorAction Stop
    Write-Host "  $DomainName resolves to: $($domainResolve[0].IPAddress)" -ForegroundColor Green
}
catch {
    Write-Host "  [ERROR] Cannot resolve $DomainName" -ForegroundColor Red
    Write-Host "         Check DNS configuration" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Check Complete" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
