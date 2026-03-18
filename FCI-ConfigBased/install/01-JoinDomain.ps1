$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

$DomainName = $Config.General.DomainName

Write-Host "Adding computer to domain: $DomainName" -ForegroundColor Yellow

Add-Computer -DomainName $DomainName

Write-Host ""
Write-Host "Firewall Configuration:" -ForegroundColor Yellow

if ($Config.Security.DisableFirewall) {
    Write-Host "Disabling Windows Firewall (as per config)..."
    Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False
}
else {
    Write-Host "Firewall remains enabled. Run Optional-ConfigureFirewall.ps1 after reboot" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Setting Time Zone to Central Europe"
Set-TimeZone -Id "Central Europe Standard Time"

Write-Host ""
Write-Host "Enabling Remote Desktop"
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name "fDenyTSConnections" -Value 0

Write-Host ""
Write-Host "Domain join complete. Reboot required." -ForegroundColor Green
Write-Host "After reboot, log in with domain account: $($Config.ServiceAccounts.SQLAdminGroup)"
Write-Host "Then run: 03-InitializeDisks.ps1"

Restart-Computer -Force
