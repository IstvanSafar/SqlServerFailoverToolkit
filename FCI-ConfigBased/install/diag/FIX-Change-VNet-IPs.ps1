<#
.SYNOPSIS
    Changes all cluster IP addresses when moving to a new VNet/subnet.

.DESCRIPTION
    Handles full VNet migration for the SQL FCI cluster:
      - Node NIC1 IP change (OS level) - run on EACH node separately
      - Cluster VIP change (Windows Failover Cluster resource)
      - SQL FCI VIP change (SQL Server cluster resource)
      - DNS A-record update (on DC)
      - config.ini update

    RECOMMENDED ORDER:
      1. Run -Mode ChangeThisNodeIP on Node1  (Node1 loses old IP!)
      2. Run -Mode ChangeThisNodeIP on Node2  (Node2 loses old IP!)
      3. Run -Mode ChangeClusterResources      (cluster + FCI VIPs)
      4. Run -Mode UpdateDNS                   (on DC, or manually)
      5. Run -Mode UpdateConfigFile            (config.ini update)

    PREREQUISITES:
      - SQL FCI role must be OFFLINE before changing VIPs (step 3)
      - Both nodes must have the new IPs configured (steps 1-2) before step 3
      - Run each node step LOCALLY on that node (RDP to each node)

.PARAMETER Mode
    Status               - Show current IPs (no changes)
    ChangeThisNodeIP     - Change this node's NIC1 IP (local execution)
    ChangeClusterResources - Change Cluster VIP + FCI VIP
    UpdateDNS            - Update DNS A-records on DC
    UpdateConfigFile     - Update config.ini with new values
    All                  - ChangeThisNodeIP + ChangeClusterResources + UpdateDNS + UpdateConfigFile

.PARAMETER NewNodeIP
    New IP address for THIS node's NIC1 (Management adapter).

.PARAMETER NewGateway
    New default gateway for the new VNet.

.PARAMETER NewPrefixLength
    Subnet prefix length (e.g., 24 for /24, 20 for /20). Default: 20

.PARAMETER NewDNS
    New DNS server IP (comma-separated if multiple, e.g., "10.0.0.1,10.0.0.2")

.PARAMETER NewClusterIP
    New IP for the Windows Failover Cluster VIP (SQLCLUSTER01).

.PARAMETER NewFCIIP
    New IP for the SQL FCI VIP (SQLFCI01).

.PARAMETER DCName
    Domain Controller name (for DNS update). Default: from config.ini

.PARAMETER DNSZone
    DNS zone name (e.g., "corp.local"). Default: from config.ini

.PARAMETER ConfigFile
    Path to config.ini. Auto-detected if not specified.

.PARAMETER WhatIf
    Show what would change without making any changes.

.EXAMPLE
    # 1. Check current state
    .\FIX-Change-VNet-IPs.ps1 -Mode Status

.EXAMPLE
    # 2. Change Node1 IP (run ON Node1 via RDP)
    .\FIX-Change-VNet-IPs.ps1 -Mode ChangeThisNodeIP `
        -NewNodeIP "192.168.1.11" -NewGateway "192.168.1.1" `
        -NewPrefixLength 24 -NewDNS "192.168.1.10"

.EXAMPLE
    # 3. Change Cluster + FCI VIPs (run from either node, after both node IPs changed)
    .\FIX-Change-VNet-IPs.ps1 -Mode ChangeClusterResources `
        -NewClusterIP "192.168.1.13" -NewFCIIP "192.168.1.14" -NewPrefixLength 24

.EXAMPLE
    # 4. Update DNS (run on DC or from a node with RSAT)
    .\FIX-Change-VNet-IPs.ps1 -Mode UpdateDNS `
        -NewClusterIP "192.168.1.13" -NewFCIIP "192.168.1.14" `
        -DCName "FCIDC01" -DNSZone "corp.local"

.EXAMPLE
    # 5. Update config.ini
    .\FIX-Change-VNet-IPs.ps1 -Mode UpdateConfigFile `
        -NewNodeIP "192.168.1.11" -NewGateway "192.168.1.1" `
        -NewPrefixLength 24 -NewDNS "192.168.1.10" `
        -NewClusterIP "192.168.1.13" -NewFCIIP "192.168.1.14"

.EXAMPLE
    # Dry-run (WhatIf) - show changes without applying
    .\FIX-Change-VNet-IPs.ps1 -Mode ChangeClusterResources `
        -NewClusterIP "192.168.1.13" -NewFCIIP "192.168.1.14" -WhatIf

.NOTES
    Author: István Sáfár
    Date: 2026-02-17
    Run location:
      - ChangeThisNodeIP  -> run LOCALLY on each node
      - ChangeClusterResources, UpdateDNS, UpdateConfigFile -> run from either node
    Requires: Administrator, FailoverClusters module, DNS RSAT (for UpdateDNS)
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateSet("Status","ChangeThisNodeIP","ChangeClusterResources","UpdateDNS","UpdateConfigFile","All")]
    [string]$Mode,

    [string]$NewNodeIP,
    [string]$NewGateway,
    [int]$NewPrefixLength = 20,
    [string]$NewDNS,

    [string]$NewClusterIP,
    [string]$NewFCIIP,

    [string]$DCName,
    [string]$DNSZone,

    [string]$ConfigFile,
    [switch]$WhatIf
)

$ErrorActionPreference = "Stop"

# ============================================================================
# Helper functions
# ============================================================================

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "--- $Message ---" -ForegroundColor Yellow
    Write-Host ""
}

function Write-OK   { param([string]$M) Write-Host "[OK]    $M" -ForegroundColor Green }
function Write-Info { param([string]$M) Write-Host "[INFO]  $M" -ForegroundColor Cyan }
function Write-Warn { param([string]$M) Write-Host "[WARN]  $M" -ForegroundColor Yellow }
function Write-Err  { param([string]$M) Write-Host "[ERROR] $M" -ForegroundColor Red }
function Write-What { param([string]$M) Write-Host "[WHAT]  $M" -ForegroundColor Magenta }

function Load-Config {
    $scriptDir = $PSScriptRoot
    $candidates = @(
        $ConfigFile,
        (Join-Path $scriptDir "config.ini"),
        (Join-Path $scriptDir "..\config.ini"),
        (Join-Path $scriptDir "..\..\config.ini")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) {
            Write-Info "Config: $c"
            $cfg = @{}
            Get-Content $c | ForEach-Object {
                if ($_ -match '^\s*([^#;=\s]+)\s*=\s*(.*)') {
                    $cfg[$Matches[1].Trim()] = $Matches[2].Trim()
                }
            }
            return $cfg
        }
    }
    Write-Warn "config.ini not found - some defaults may be missing"
    return @{}
}

function Get-NIC1 {
    # Find NIC with default gateway = management adapter
    $gw = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
          Sort-Object RouteMetric | Select-Object -First 1
    if (-not $gw) { throw "Cannot detect NIC with default gateway!" }
    $adapter = Get-NetAdapter | Where-Object { $_.ifIndex -eq $gw.InterfaceIndex }
    return $adapter
}

function Get-ClusterVIPResource {
    Import-Module FailoverClusters -ErrorAction Stop
    $clusterGroup = Get-ClusterGroup | Where-Object { $_.GroupType -eq "Cluster" -or $_.Name -eq "Cluster Group" }
    if (-not $clusterGroup) { throw "Cluster Group not found!" }
    $ipRes = Get-ClusterResource | Where-Object {
        $_.ResourceType -eq "IP Address" -and $_.OwnerGroup -eq $clusterGroup.Name
    }
    return $ipRes
}

function Get-FCIIPResource {
    Import-Module FailoverClusters -ErrorAction Stop
    $sqlGroup = Get-ClusterGroup | Where-Object { $_.GroupType -eq "SqlServer" -or $_.Name -like "*SQL*" } |
                Select-Object -First 1
    if (-not $sqlGroup) { throw "SQL Server cluster group not found!" }
    $ipRes = Get-ClusterResource | Where-Object {
        $_.ResourceType -eq "IP Address" -and $_.OwnerGroup -eq $sqlGroup.Name
    }
    return $ipRes
}

# ============================================================================
# Banner
# ============================================================================

Write-Host ""
Write-Host "========================================================" -ForegroundColor Cyan
Write-Host "  FIX: Change VNet IPs - SQL FCI Cluster" -ForegroundColor Cyan
Write-Host "  Mode: $Mode" -ForegroundColor Cyan
if ($WhatIf) { Write-Host "  *** WHATIF MODE - no changes will be made ***" -ForegroundColor Magenta }
Write-Host "========================================================" -ForegroundColor Cyan
Write-Host ""

$cfg = Load-Config

# ============================================================================
# MODE: Status
# ============================================================================

if ($Mode -eq "Status") {

    Write-Step "Current Node State"
    Write-Info "Hostname: $($env:COMPUTERNAME)"

    $nic1 = Get-NIC1
    Write-Info "NIC1 (Management): $($nic1.Name) [$($nic1.Status)]"

    $ips = Get-NetIPAddress -InterfaceIndex $nic1.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    foreach ($ip in $ips) {
        Write-Info "  IP: $($ip.IPAddress)/$($ip.PrefixLength)"
    }
    $gw = Get-NetRoute -InterfaceIndex $nic1.ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
          Sort-Object RouteMetric | Select-Object -First 1
    Write-Info "  Gateway: $($gw.NextHop)"
    $dns = Get-DnsClientServerAddress -InterfaceIndex $nic1.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    Write-Info "  DNS: $($dns.ServerAddresses -join ', ')"

    Write-Step "Current Cluster Resources"
    try {
        Import-Module FailoverClusters -ErrorAction Stop
        $clusterVIP = Get-ClusterVIPResource
        foreach ($r in $clusterVIP) {
            $addr = (Get-ClusterParameter -InputObject $r -Name Address -ErrorAction SilentlyContinue).Value
            Write-Info "Cluster VIP [$($r.Name)]: $addr"
        }
        $fciVIP = Get-FCIIPResource
        foreach ($r in $fciVIP) {
            $addr = (Get-ClusterParameter -InputObject $r -Name Address -ErrorAction SilentlyContinue).Value
            Write-Info "FCI VIP     [$($r.Name)]: $addr"
        }
    } catch {
        Write-Warn "Cluster module error: $_"
    }

    Write-Step "config.ini Values"
    foreach ($key in @("Node1IP","Node2IP","ClusterIP","FCIIP","Gateway","SubnetMask","DNS")) {
        if ($cfg.ContainsKey($key)) { Write-Info "${key}: $($cfg[$key])" }
    }

    Write-Host ""
    Write-OK "Status check complete."
    exit 0
}

# ============================================================================
# MODE: ChangeThisNodeIP
# ============================================================================

if ($Mode -in @("ChangeThisNodeIP","All")) {

    if (-not $NewNodeIP)  { throw "-NewNodeIP is required for ChangeThisNodeIP" }
    if (-not $NewGateway) { throw "-NewGateway is required for ChangeThisNodeIP" }
    if (-not $NewDNS)     { throw "-NewDNS is required for ChangeThisNodeIP" }

    Write-Step "Change This Node's NIC1 IP"
    Write-Warn "This node: $($env:COMPUTERNAME)"
    Write-Info "Action: change NIC1 (management adapter) IP"

    $nic1 = Get-NIC1
    $oldIPs = Get-NetIPAddress -InterfaceIndex $nic1.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $oldGW  = (Get-NetRoute -InterfaceIndex $nic1.ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
               Sort-Object RouteMetric | Select-Object -First 1).NextHop

    Write-Info "Adapter : $($nic1.Name)"
    Write-Info "Old IP  : $($oldIPs.IPAddress -join ', ')/$($oldIPs.PrefixLength -join '/')"
    Write-Info "Old GW  : $oldGW"
    Write-Info "New IP  : $NewNodeIP/$NewPrefixLength"
    Write-Info "New GW  : $NewGateway"
    Write-Info "New DNS : $NewDNS"

    Write-Warn "After this step, THIS node's IP changes! RDP to the new IP to continue."
    Write-Warn "Run the SAME script on the OTHER node before changing Cluster resources."

    if (-not $WhatIf) {
        if (-not $PSCmdlet.ShouldProcess($nic1.Name, "Change IP from $($oldIPs.IPAddress) to $NewNodeIP")) {
            Write-Warn "Cancelled."
            exit 0
        }

        # Remove old IPs
        foreach ($ip in $oldIPs) {
            Write-Info "Removing old IP: $($ip.IPAddress)"
            Remove-NetIPAddress -InterfaceIndex $nic1.ifIndex -IPAddress $ip.IPAddress -Confirm:$false -ErrorAction SilentlyContinue
        }

        # Remove old gateway
        Get-NetRoute -InterfaceIndex $nic1.ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
            Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

        # Add new IP + gateway
        New-NetIPAddress -InterfaceIndex $nic1.ifIndex `
            -IPAddress $NewNodeIP `
            -PrefixLength $NewPrefixLength `
            -DefaultGateway $NewGateway | Out-Null

        # Set DNS
        $dnsServers = $NewDNS -split '\s*,\s*'
        Set-DnsClientServerAddress -InterfaceIndex $nic1.ifIndex -ServerAddresses $dnsServers

        Write-OK "Node IP changed to $NewNodeIP"
        Write-Warn "RDP session may have dropped. Reconnect to: $NewNodeIP"
        Write-Warn "Then proceed with -Mode ChangeClusterResources from either node."
    } else {
        Write-What "Would remove IPs: $($oldIPs.IPAddress -join ', ')"
        Write-What "Would set IP: $NewNodeIP/$NewPrefixLength, GW: $NewGateway, DNS: $NewDNS"
    }
}

# ============================================================================
# MODE: ChangeClusterResources
# ============================================================================

if ($Mode -in @("ChangeClusterResources","All")) {

    if (-not $NewClusterIP) { throw "-NewClusterIP is required for ChangeClusterResources" }
    if (-not $NewFCIIP)     { throw "-NewFCIIP is required for ChangeClusterResources" }

    Write-Step "Change Cluster VIP and FCI VIP"

    Import-Module FailoverClusters -ErrorAction Stop

    # --- Cluster VIP ---
    Write-Info "Looking for Cluster VIP resource..."
    $clusterVIPs = Get-ClusterVIPResource
    if (-not $clusterVIPs) { throw "No Cluster IP resource found!" }

    foreach ($r in $clusterVIPs) {
        $oldAddr = (Get-ClusterParameter -InputObject $r -Name Address -ErrorAction SilentlyContinue).Value
        $subnetMask = "255.255.255.0"
        if ($NewPrefixLength -eq 20) { $subnetMask = "255.255.240.0" }
        elseif ($NewPrefixLength -eq 24) { $subnetMask = "255.255.255.0" }
        elseif ($NewPrefixLength -eq 16) { $subnetMask = "255.255.0.0" }

        Write-Info "Cluster VIP [$($r.Name)]: $oldAddr -> $NewClusterIP (mask: $subnetMask)"

        if (-not $WhatIf) {
            # Cluster Group must be offline to change IP
            $cg = Get-ClusterGroup -Name $r.OwnerGroup
            $wasOnline = ($cg.State -eq "Online")

            if ($wasOnline) {
                Write-Warn "Taking Cluster Group offline to change IP..."
                Stop-ClusterGroup -Name $r.OwnerGroup -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 3
            }

            Set-ClusterParameter -InputObject $r -Name "Address"    -Value $NewClusterIP
            Set-ClusterParameter -InputObject $r -Name "SubnetMask" -Value $subnetMask
            Write-OK "Cluster VIP set to $NewClusterIP"

            if ($wasOnline) {
                Write-Info "Bringing Cluster Group back online..."
                Start-ClusterGroup -Name $r.OwnerGroup -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 5
                $state = (Get-ClusterGroup -Name $r.OwnerGroup).State
                Write-Info "Cluster Group state: $state"
            }
        } else {
            Write-What "Would set Cluster VIP: $oldAddr -> $NewClusterIP (mask: $subnetMask)"
        }
    }

    # --- FCI VIP ---
    Write-Info "Looking for SQL FCI VIP resource..."
    $fciVIPs = Get-FCIIPResource
    if (-not $fciVIPs) { throw "No SQL FCI IP resource found!" }

    foreach ($r in $fciVIPs) {
        $oldAddr = (Get-ClusterParameter -InputObject $r -Name Address -ErrorAction SilentlyContinue).Value
        $subnetMask = "255.255.255.0"
        if ($NewPrefixLength -eq 20) { $subnetMask = "255.255.240.0" }
        elseif ($NewPrefixLength -eq 24) { $subnetMask = "255.255.255.0" }
        elseif ($NewPrefixLength -eq 16) { $subnetMask = "255.255.0.0" }

        Write-Info "FCI VIP [$($r.Name)]: $oldAddr -> $NewFCIIP (mask: $subnetMask)"

        if (-not $WhatIf) {
            $sqlGroup = $r.OwnerGroup
            $wasOnline = ((Get-ClusterGroup -Name $sqlGroup).State -eq "Online")

            if ($wasOnline) {
                Write-Warn "Taking SQL cluster group OFFLINE to change FCI IP..."
                Write-Warn "SQL Server will be UNAVAILABLE during this step!"
                Stop-ClusterGroup -Name $sqlGroup -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 5
            }

            Set-ClusterParameter -InputObject $r -Name "Address"    -Value $NewFCIIP
            Set-ClusterParameter -InputObject $r -Name "SubnetMask" -Value $subnetMask
            Write-OK "FCI VIP set to $NewFCIIP"

            if ($wasOnline) {
                Write-Info "Bringing SQL cluster group back ONLINE..."
                Start-ClusterGroup -Name $sqlGroup -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 10
                $state = (Get-ClusterGroup -Name $sqlGroup).State
                Write-Info "SQL cluster group state: $state"
                if ($state -ne "Online") {
                    Write-Warn "SQL group not Online yet - check Failover Cluster Manager!"
                    Write-Warn "The new IP subnet must be reachable from both nodes."
                } else {
                    Write-OK "SQL cluster group is Online!"
                }
            }
        } else {
            Write-What "Would set FCI VIP: $oldAddr -> $NewFCIIP (mask: $subnetMask)"
        }
    }
}

# ============================================================================
# MODE: UpdateDNS
# ============================================================================

if ($Mode -in @("UpdateDNS","All")) {

    if (-not $NewClusterIP) { throw "-NewClusterIP is required for UpdateDNS" }
    if (-not $NewFCIIP)     { throw "-NewFCIIP is required for UpdateDNS" }

    # Resolve DC and zone from config if not specified
    if (-not $DCName)  { $DCName  = $cfg["DCName"] }
    if (-not $DNSZone) { $DNSZone = "." + $cfg["DomainName"] -replace "^\.", "" }
    if (-not $DCName)  { throw "-DCName is required (or set DCName in config.ini)" }
    if (-not $DNSZone) { throw "-DNSZone is required (or set DomainName in config.ini)" }

    $clusterName = $cfg["ClusterName"]
    $fciName     = $cfg["FCIName"]

    Write-Step "Update DNS A-Records"
    Write-Info "DC    : $DCName"
    Write-Info "Zone  : $DNSZone"
    Write-Info "Cluster record : $clusterName -> $NewClusterIP"
    Write-Info "FCI record     : $fciName -> $NewFCIIP"

    if (-not $WhatIf) {
        try {
            Import-Module DnsServer -ErrorAction Stop
        } catch {
            Write-Warn "DnsServer module not available. Run on DC or install RSAT."
            Write-Warn "Manual DNS commands:"
            Write-Warn "  On $DCName (DNS server):"
            Write-Warn "  Remove-DnsServerResourceRecord -ZoneName '$DNSZone' -Name '$clusterName' -RRType A -Force"
            Write-Warn "  Add-DnsServerResourceRecordA   -ZoneName '$DNSZone' -Name '$clusterName' -IPv4Address '$NewClusterIP'"
            Write-Warn "  Remove-DnsServerResourceRecord -ZoneName '$DNSZone' -Name '$fciName' -RRType A -Force"
            Write-Warn "  Add-DnsServerResourceRecordA   -ZoneName '$DNSZone' -Name '$fciName' -IPv4Address '$NewFCIIP'"
            exit 0
        }

        if ($clusterName) {
            $existing = Get-DnsServerResourceRecord -ZoneName $DNSZone -Name $clusterName -RRType A -ComputerName $DCName -ErrorAction SilentlyContinue
            if ($existing) {
                Remove-DnsServerResourceRecord -ZoneName $DNSZone -Name $clusterName -RRType A -ComputerName $DCName -Force
            }
            Add-DnsServerResourceRecordA -ZoneName $DNSZone -Name $clusterName -IPv4Address $NewClusterIP -ComputerName $DCName
            Write-OK "DNS: $clusterName.$DNSZone -> $NewClusterIP"
        }

        if ($fciName) {
            $existing = Get-DnsServerResourceRecord -ZoneName $DNSZone -Name $fciName -RRType A -ComputerName $DCName -ErrorAction SilentlyContinue
            if ($existing) {
                Remove-DnsServerResourceRecord -ZoneName $DNSZone -Name $fciName -RRType A -ComputerName $DCName -Force
            }
            Add-DnsServerResourceRecordA -ZoneName $DNSZone -Name $fciName -IPv4Address $NewFCIIP -ComputerName $DCName
            Write-OK "DNS: $fciName.$DNSZone -> $NewFCIIP"
        }

        Write-Info "Flush DNS cache on both nodes:"
        Write-Info "  ipconfig /flushdns"
    } else {
        Write-What "Would update DNS on $DCName zone $DNSZone"
        Write-What "  $clusterName -> $NewClusterIP"
        Write-What "  $fciName     -> $NewFCIIP"
    }
}

# ============================================================================
# MODE: UpdateConfigFile
# ============================================================================

if ($Mode -in @("UpdateConfigFile","All")) {

    Write-Step "Update config.ini"

    # Find config path
    $scriptDir = $PSScriptRoot
    $configPath = $null
    foreach ($c in @($ConfigFile, (Join-Path $scriptDir "..\..\config.ini"), (Join-Path $scriptDir "..\config.ini"))) {
        if ($c -and (Test-Path $c)) { $configPath = $c; break }
    }
    if (-not $configPath) { throw "config.ini not found - specify -ConfigFile" }

    Write-Info "Config file: $configPath"

    $updates = @{}
    if ($NewGateway)    { $updates["Gateway"] = $NewGateway }
    if ($NewDNS)        { $updates["DNS"] = ($NewDNS -split ',')[0].Trim() }
    if ($NewClusterIP)  { $updates["ClusterIP"] = $NewClusterIP }
    if ($NewFCIIP)      { $updates["FCIIP"] = $NewFCIIP }

    # Node-specific: detect which node we are
    $thisNode = $env:COMPUTERNAME
    $node1 = $cfg["Node1"]
    $node2 = $cfg["Node2"]
    if ($NewNodeIP) {
        if ($thisNode -like "*$node1*" -or $node1 -like "*$thisNode*") {
            $updates["Node1IP"] = $NewNodeIP
        } elseif ($thisNode -like "*$node2*" -or $node2 -like "*$thisNode*") {
            $updates["Node2IP"] = $NewNodeIP
        } else {
            Write-Warn "Cannot auto-detect node for NodeIP update. Update Node1IP/Node2IP manually."
        }
    }

    if ($updates.Count -eq 0) {
        Write-Warn "No new IP values specified - nothing to update in config.ini"
    } else {
        $content = Get-Content $configPath
        $newContent = $content | ForEach-Object {
            $line = $_
            foreach ($key in $updates.Keys) {
                if ($line -match "^\s*$key\s*=") {
                    $oldVal = $line
                    $line = "$key=$($updates[$key])"
                    Write-Info "  $oldVal  -->  $line"
                }
            }
            $line
        }

        if (-not $WhatIf) {
            $newContent | Set-Content $configPath -Encoding UTF8
            Write-OK "config.ini updated."
        } else {
            Write-What "Would update config.ini at $configPath"
            foreach ($k in $updates.Keys) { Write-What "  $k = $($updates[$k])" }
        }
    }
}

# ============================================================================
# Final summary
# ============================================================================

Write-Host ""
Write-Host "========================================================" -ForegroundColor Green
Write-Host "  Done: $Mode" -ForegroundColor Green
if ($WhatIf) { Write-Host "  (WhatIf mode - no changes made)" -ForegroundColor Magenta }
Write-Host "========================================================" -ForegroundColor Green
Write-Host ""

if ($Mode -eq "ChangeThisNodeIP" -and -not $WhatIf) {
    Write-Host "NEXT STEPS:" -ForegroundColor Yellow
    Write-Host "  1. Reconnect RDP to the new IP: $NewNodeIP" -ForegroundColor Cyan
    Write-Host "  2. Run same script on the OTHER node (-Mode ChangeThisNodeIP)" -ForegroundColor Cyan
    Write-Host "  3. Then: -Mode ChangeClusterResources -NewClusterIP <ip> -NewFCIIP <ip>" -ForegroundColor Cyan
}

if ($Mode -eq "ChangeClusterResources" -and -not $WhatIf) {
    Write-Host "NEXT STEPS:" -ForegroundColor Yellow
    Write-Host "  1. -Mode UpdateDNS" -ForegroundColor Cyan
    Write-Host "  2. -Mode UpdateConfigFile" -ForegroundColor Cyan
    Write-Host "  3. ipconfig /flushdns on all nodes and clients" -ForegroundColor Cyan
    Write-Host "  4. Test: sqlcmd -S $($cfg['FCIName']) -E -Q 'SELECT @@SERVERNAME'" -ForegroundColor Cyan
}
