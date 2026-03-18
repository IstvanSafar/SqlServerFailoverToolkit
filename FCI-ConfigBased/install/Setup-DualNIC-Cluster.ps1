# === Setup-DualNIC-Cluster.ps1 ===
# Dedikált cluster NIC konfiguráció
#
# Használat:
#   .\Setup-DualNIC-Cluster.ps1 -Action Status                    # Állapot
#   .\Setup-DualNIC-Cluster.ps1 -Action Configure -NodeNumber 1   # Node1 konfig
#   .\Setup-DualNIC-Cluster.ps1 -Action Configure -NodeNumber 2   # Node2 konfig
#   .\Setup-DualNIC-Cluster.ps1 -Action ConfigureCluster          # Cluster hálózat beállítás
#   .\Setup-DualNIC-Cluster.ps1 -Action Test                      # Teszt
#   .\Setup-DualNIC-Cluster.ps1 -Action Rollback                  # Visszaállítás

param(
    [ValidateSet("Status", "Configure", "ConfigureCluster", "Test", "Rollback")]
    [string]$Action = "Status",

    [ValidateSet(1, 2)]
    [int]$NodeNumber = 0
)

# === KONFIGURÁCIÓ ===
$Config = @{
    ClusterAdapterName = "Cluster-Heartbeat"
    Node1IP = "10.10.10.1"
    Node2IP = "10.10.10.2"
    PrefixLength = 24
    Subnet = "10.10.10.0/24"
    ClusterPorts = @(3343, 445, 135, 5985, 5986)
    FirewallRulePrefix = "Cluster-Heartbeat"
}

function Show-Status {
    Write-Host "`n=== DUAL NIC STATUS ===" -ForegroundColor Cyan

    Write-Host "`n[Network Adapters]" -ForegroundColor Yellow
    Get-NetAdapter | Format-Table Name, Status, MacAddress, InterfaceDescription

    Write-Host "[IP Addresses]" -ForegroundColor Yellow
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } |
        Format-Table InterfaceAlias, IPAddress, PrefixLength

    Write-Host "[Cluster Networks]" -ForegroundColor Yellow
    Get-ClusterNetwork -ErrorAction SilentlyContinue | Format-Table Name, Role, Address, AddressMask

    Write-Host "[Firewall Rules]" -ForegroundColor Yellow
    $rules = Get-NetFirewallRule -DisplayName "$($Config.FirewallRulePrefix)*" -ErrorAction SilentlyContinue
    if ($rules) {
        $rules | Format-Table DisplayName, Direction, Action, Enabled
    } else {
        Write-Host "  No cluster-heartbeat firewall rules" -ForegroundColor Gray
    }
}

function Configure-NodeNIC {
    param([int]$Number)

    $ip = if ($Number -eq 1) { $Config.Node1IP } else { $Config.Node2IP }

    Write-Host "`n=== CONFIGURING NODE$Number CLUSTER NIC ===" -ForegroundColor Green
    Write-Host "Target IP: $ip" -ForegroundColor Cyan

    # Ellenőrzés - már létezik?
    $existing = Get-NetAdapter -Name $Config.ClusterAdapterName -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "Adapter '$($Config.ClusterAdapterName)' already exists!" -ForegroundColor Yellow
        $existingIP = Get-NetIPAddress -InterfaceAlias $Config.ClusterAdapterName -AddressFamily IPv4 -ErrorAction SilentlyContinue
        if ($existingIP) {
            Write-Host "Current IP: $($existingIP.IPAddress)" -ForegroundColor Yellow
        }
        return
    }

    # Új adapter keresése (nem Ethernet0, nincs IP vagy APIPA)
    Write-Host "`nSearching for new adapter..." -ForegroundColor Yellow
    $allAdapters = Get-NetAdapter | Where-Object { $_.Name -ne "Ethernet0" }

    $NewAdapter = $null
    foreach ($adapter in $allAdapters) {
        $adapterIP = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -notlike "127.*" }
        if (-not $adapterIP) {
            $NewAdapter = $adapter
            break
        }
    }

    if (-not $NewAdapter) {
        Write-Host "ERROR: No unconfigured adapter found!" -ForegroundColor Red
        Write-Host "`nAvailable adapters:" -ForegroundColor Yellow
        Get-NetAdapter | Format-Table Name, Status, InterfaceDescription
        Write-Host "`nHint: Add a new NIC in VMware first!" -ForegroundColor Yellow
        return
    }

    Write-Host "Found adapter: $($NewAdapter.Name) ($($NewAdapter.InterfaceDescription))" -ForegroundColor Green

    # Átnevezés
    Write-Host "Renaming to: $($Config.ClusterAdapterName)" -ForegroundColor Yellow
    Rename-NetAdapter -Name $NewAdapter.Name -NewName $Config.ClusterAdapterName -ErrorAction Stop

    # IP beállítás
    Write-Host "Setting IP: $ip/$($Config.PrefixLength)" -ForegroundColor Yellow
    New-NetIPAddress -InterfaceAlias $Config.ClusterAdapterName -IPAddress $ip -PrefixLength $Config.PrefixLength -ErrorAction Stop

    # Firewall szabályok
    Write-Host "Creating firewall rules..." -ForegroundColor Yellow
    Create-FirewallRules

    Write-Host "`nSUCCESS: Node$Number cluster NIC configured!" -ForegroundColor Green

    # Ellenőrzés
    Get-NetIPAddress -InterfaceAlias $Config.ClusterAdapterName -AddressFamily IPv4 | Format-Table InterfaceAlias, IPAddress, PrefixLength
}

function Configure-ClusterNetwork {
    Write-Host "`n=== CONFIGURING CLUSTER NETWORKS ===" -ForegroundColor Green

    # Várjunk, hogy a cluster felismerje az új hálózatot
    Write-Host "Waiting for cluster to detect new network..." -ForegroundColor Yellow
    Start-Sleep -Seconds 5

    # Hálózatok keresése
    $allNetworks = @(Get-ClusterNetwork -ErrorAction SilentlyContinue)

    Write-Host "`nDetected networks:" -ForegroundColor Cyan
    $allNetworks | Format-Table Name, Role, Address

    $ClientNetwork = $allNetworks | Where-Object { $_.Address -like "192.168.*" }
    $HeartbeatNetwork = $allNetworks | Where-Object { $_.Address -like "10.10.10.*" }

    if (-not $HeartbeatNetwork) {
        Write-Host "ERROR: Heartbeat network (10.10.10.x) not found!" -ForegroundColor Red
        Write-Host "Make sure both nodes have the cluster NIC configured." -ForegroundColor Yellow
        return
    }

    # Szerepek beállítása
    if ($ClientNetwork) {
        Write-Host "Setting '$($ClientNetwork.Name)' to ClusterAndClient..." -ForegroundColor Yellow
        $ClientNetwork.Role = 3  # ClusterAndClient
        $ClientNetwork.Name = "Client-Network"
    }

    Write-Host "Setting '$($HeartbeatNetwork.Name)' to Cluster only..." -ForegroundColor Yellow
    $HeartbeatNetwork.Role = 1  # Cluster only
    $HeartbeatNetwork.Name = "Heartbeat-Network"

    Write-Host "`nSUCCESS: Cluster networks configured!" -ForegroundColor Green
    Get-ClusterNetwork | Format-Table Name, Role, Address
}

function Create-FirewallRules {
    $subnet = $Config.Subnet
    $ports = $Config.ClusterPorts
    $prefix = $Config.FirewallRulePrefix

    # Töröld a régieket
    Get-NetFirewallRule -DisplayName "$prefix*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

    # Inbound TCP
    New-NetFirewallRule -DisplayName "$prefix-IN-TCP" `
        -Direction Inbound -Protocol TCP -LocalPort $ports `
        -RemoteAddress $subnet -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null

    # Inbound UDP
    New-NetFirewallRule -DisplayName "$prefix-IN-UDP" `
        -Direction Inbound -Protocol UDP -LocalPort $ports `
        -RemoteAddress $subnet -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null

    # Outbound TCP
    New-NetFirewallRule -DisplayName "$prefix-OUT-TCP" `
        -Direction Outbound -Protocol TCP -RemotePort $ports `
        -RemoteAddress $subnet -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null

    # Outbound UDP
    New-NetFirewallRule -DisplayName "$prefix-OUT-UDP" `
        -Direction Outbound -Protocol UDP -RemotePort $ports `
        -RemoteAddress $subnet -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null

    Write-Host "  Firewall rules created for $subnet" -ForegroundColor Green
}

function Test-DualNIC {
    Write-Host "`n=== DUAL NIC TESTS ===" -ForegroundColor Cyan

    # Ping tesztek
    Write-Host "`n[Ping Tests]" -ForegroundColor Yellow
    $targets = @(
        @{ Name = "Node1-Heartbeat"; IP = $Config.Node1IP },
        @{ Name = "Node2-Heartbeat"; IP = $Config.Node2IP }
    )

    foreach ($target in $targets) {
        $result = Test-Connection $target.IP -Count 1 -Quiet -ErrorAction SilentlyContinue
        $status = if ($result) { "OK" } else { "FAIL" }
        $color = if ($result) { "Green" } else { "Red" }
        Write-Host "  $($target.Name) ($($target.IP)): $status" -ForegroundColor $color
    }

    # Port tesztek
    Write-Host "`n[Port 3343 Tests]" -ForegroundColor Yellow
    foreach ($target in $targets) {
        $result = Test-NetConnection -ComputerName $target.IP -Port 3343 -WarningAction SilentlyContinue
        $status = if ($result.TcpTestSucceeded) { "OK" } else { "FAIL" }
        $color = if ($result.TcpTestSucceeded) { "Green" } else { "Red" }
        Write-Host "  $($target.Name):3343: $status" -ForegroundColor $color
    }

    # Aktív kapcsolatok
    Write-Host "`n[Active Connections on port 3343]" -ForegroundColor Yellow
    $connections = netstat -an | findstr "3343" | findstr "ESTABLISHED"
    if ($connections) {
        $connections | ForEach-Object { Write-Host "  $_" -ForegroundColor Cyan }
    } else {
        Write-Host "  No established connections" -ForegroundColor Gray
    }

    # Cluster node státusz
    Write-Host "`n[Cluster Nodes]" -ForegroundColor Yellow
    Get-ClusterNode -ErrorAction SilentlyContinue | ForEach-Object {
        $color = if ($_.State -eq "Up") { "Green" } else { "Red" }
        Write-Host "  $($_.Name): $($_.State)" -ForegroundColor $color
    }

    # Cluster hálózat interface-ek
    Write-Host "`n[Cluster Network Interfaces]" -ForegroundColor Yellow
    Get-ClusterNetworkInterface -ErrorAction SilentlyContinue | Format-Table Node, Network, Address
}

function Invoke-Rollback {
    Write-Host "`n=== DUAL NIC ROLLBACK ===" -ForegroundColor Yellow

    # 1. Firewall szabályok törlése
    Write-Host "`n[1. Removing firewall rules]" -ForegroundColor Yellow
    $rules = Get-NetFirewallRule -DisplayName "$($Config.FirewallRulePrefix)*" -ErrorAction SilentlyContinue
    if ($rules) {
        $rules | Remove-NetFirewallRule -ErrorAction SilentlyContinue
        Write-Host "  Firewall rules removed" -ForegroundColor Green
    } else {
        Write-Host "  No rules to remove" -ForegroundColor Gray
    }

    # 2. Cluster hálózat szerepének visszaállítása
    Write-Host "`n[2. Resetting cluster network roles]" -ForegroundColor Yellow
    $HeartbeatNetwork = Get-ClusterNetwork -ErrorAction SilentlyContinue | Where-Object { $_.Address -like "10.10.10.*" }
    if ($HeartbeatNetwork) {
        $HeartbeatNetwork.Role = 0  # None
        Write-Host "  Heartbeat network set to None" -ForegroundColor Green
    }

    # 3. IP cím törlése
    Write-Host "`n[3. Removing IP address]" -ForegroundColor Yellow
    $adapter = Get-NetAdapter -Name $Config.ClusterAdapterName -ErrorAction SilentlyContinue
    if ($adapter) {
        Remove-NetIPAddress -InterfaceAlias $Config.ClusterAdapterName -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "  IP address removed" -ForegroundColor Green

        # 4. Adapter letiltása
        Write-Host "`n[4. Disabling adapter]" -ForegroundColor Yellow
        Disable-NetAdapter -Name $Config.ClusterAdapterName -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "  Adapter disabled" -ForegroundColor Green
    } else {
        Write-Host "  Adapter '$($Config.ClusterAdapterName)' not found" -ForegroundColor Gray
    }

    Write-Host "`n=== ROLLBACK COMPLETE ===" -ForegroundColor Green
    Write-Host "FONTOS: A NIC-et VMware-ben kell torolni!" -ForegroundColor Yellow
}

# === MAIN ===
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  Dual NIC Cluster Setup Script" -ForegroundColor Cyan
Write-Host "  Host: $(hostname)" -ForegroundColor Cyan
Write-Host "  Action: $Action" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan

switch ($Action) {
    "Status" {
        Show-Status
    }
    "Configure" {
        if ($NodeNumber -eq 0) {
            Write-Host "ERROR: Specify -NodeNumber 1 or 2" -ForegroundColor Red
            Write-Host "Example: .\Setup-DualNIC-Cluster.ps1 -Action Configure -NodeNumber 1" -ForegroundColor Yellow
        } else {
            Configure-NodeNIC -Number $NodeNumber
            Show-Status
        }
    }
    "ConfigureCluster" {
        Configure-ClusterNetwork
        Show-Status
    }
    "Test" {
        Test-DualNIC
    }
    "Rollback" {
        Invoke-Rollback
        Show-Status
    }
}
