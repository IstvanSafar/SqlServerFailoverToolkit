# Remove NIC Teaming - SQLNODE2
# Convert TeamProduction to 2 standalone NICs

$ErrorActionPreference = "Stop"

Write-Host "=== SQLNODE2 - Remove NIC Teaming ===" -ForegroundColor Cyan
Write-Host ""

# Configuration
$node2IP = "192.168.48.12"
$node2NIC2IP = "192.168.48.22"
$gateway = "192.168.48.2"
$dns = "192.168.48.10"

# === STEP 1: Current status ===
Write-Host "Current NIC Team:" -ForegroundColor Yellow
Get-NetLbfoTeam -ErrorAction SilentlyContinue

Write-Host "`nPress Enter to remove NIC Teaming..." -ForegroundColor Yellow
Read-Host

# === STEP 2: Remove NIC Team ===
Write-Host "`nRemoving TeamProduction..." -ForegroundColor Cyan
Remove-NetLbfoTeam -Name "TeamProduction" -Confirm:$false -ErrorAction SilentlyContinue

Write-Host "Waiting 10 seconds..." -ForegroundColor Gray
Start-Sleep -Seconds 10

# === STEP 3: Configure Ethernet (NIC1) ===
Write-Host "`nConfiguring NIC1 (Ethernet)..." -ForegroundColor Cyan

Remove-NetIPAddress -InterfaceAlias "Ethernet" -Confirm:$false -ErrorAction SilentlyContinue
Remove-NetRoute -InterfaceAlias "Ethernet" -Confirm:$false -ErrorAction SilentlyContinue

New-NetIPAddress -InterfaceAlias "Ethernet" `
  -IPAddress $node2IP `
  -PrefixLength 24 `
  -DefaultGateway $gateway

Set-DnsClientServerAddress -InterfaceAlias "Ethernet" `
  -ServerAddresses $dns

Set-DnsClient -InterfaceAlias "Ethernet" -RegisterThisConnectionsAddress $true

Write-Host "NIC1: $node2IP (GW: $gateway, DNS: $dns)" -ForegroundColor Green

# === STEP 4: Configure Ethernet 2 (NIC2) ===
Write-Host "`nConfiguring NIC2 (Ethernet 2)..." -ForegroundColor Cyan

Remove-NetIPAddress -InterfaceAlias "Ethernet 2" -Confirm:$false -ErrorAction SilentlyContinue

New-NetIPAddress -InterfaceAlias "Ethernet 2" `
  -IPAddress $node2NIC2IP `
  -PrefixLength 24
  # NO DefaultGateway!

Set-DnsClient -InterfaceAlias "Ethernet 2" -RegisterThisConnectionsAddress $false

Write-Host "NIC2: $node2NIC2IP (NO GW, NO DNS)" -ForegroundColor Green

# === STEP 5: DNS Flush ===
Write-Host "`nFlushing DNS..." -ForegroundColor Cyan
ipconfig /flushdns
ipconfig /registerdns
Start-Sleep -Seconds 10

# === STEP 6: Verification ===
Write-Host "`n=== VERIFICATION ===" -ForegroundColor Cyan

Write-Host "`n1. NIC Teaming (should be empty):" -ForegroundColor Yellow
Get-NetLbfoTeam

Write-Host "`n2. Network Adapters:" -ForegroundColor Yellow
Get-NetAdapter | Where-Object {$_.Status -eq "Up"} | Select-Object Name, Status, LinkSpeed

Write-Host "`n3. IP Configuration:" -ForegroundColor Yellow
Get-NetIPConfiguration -InterfaceAlias "Ethernet"
Get-NetIPConfiguration -InterfaceAlias "Ethernet 2"

Write-Host "`n4. DNS Test:" -ForegroundColor Yellow
nslookup corp.local

Write-Host "`n5. Domain Trust:" -ForegroundColor Yellow
Test-ComputerSecureChannel

Write-Host "`n6. Internet Test:" -ForegroundColor Yellow
ping 8.8.8.8 -n 2

Write-Host "`n7. Cluster Status (if exists):" -ForegroundColor Yellow
try {
    Get-ClusterNode | Select-Object Name, State
    Get-ClusterNetwork | Select-Object Name, State, Role
} catch {
    Write-Host "Cluster not created yet" -ForegroundColor Gray
}

Write-Host "`n=== SQLNODE2 Configuration Complete ===" -ForegroundColor Green
Write-Host "Verify all checks above are OK!" -ForegroundColor Yellow
Write-Host ""
