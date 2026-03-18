$ErrorActionPreference = "Continue"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-ConfigFromIni -ConfigPath "$RootDir\config.ini"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Cluster & AG Virtual IP Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$ClusterName = $config.Cluster.ClusterName
$ClusterIP = $config.Cluster.ClusterIP
$ListenerName = $config.AvailabilityGroup.ListenerName
$ListenerIP = $config.AvailabilityGroup.ListenerIP

Write-Host "Expected Configuration:" -ForegroundColor Yellow
Write-Host "  Cluster Name: $ClusterName" -ForegroundColor White
Write-Host "  Cluster IP: $ClusterIP" -ForegroundColor White
Write-Host "  AG Listener: $ListenerName" -ForegroundColor White
Write-Host "  Listener IP: $ListenerIP" -ForegroundColor White
Write-Host ""

Write-Host "1. Checking if this is a cluster node..." -ForegroundColor Yellow
try {
    $cluster = Get-Cluster -ErrorAction Stop
    Write-Host "  [OK] This is a cluster node" -ForegroundColor Green
    Write-Host "    Cluster Name: $($cluster.Name)" -ForegroundColor Gray
    Write-Host ""
    
    Write-Host "2. Checking Cluster IP Resources..." -ForegroundColor Yellow
    $clusterIPs = Get-ClusterResource | Where-Object ResourceType -eq "IP Address"
    
    if ($clusterIPs) {
        foreach ($ip in $clusterIPs) {
            $address = ($ip | Get-ClusterParameter -Name Address).Value
            $owner = $ip.OwnerNode.Name
            $state = $ip.State
            
            Write-Host "    Resource: $($ip.Name)" -ForegroundColor White
            Write-Host "      Address: $address" -ForegroundColor Gray
            Write-Host "      Owner Node: $owner" -ForegroundColor Gray
            Write-Host "      State: $state" -ForegroundColor $(if($state -eq "Online"){"Green"}else{"Yellow"})
            
            if ($address -eq $ClusterIP) {
                Write-Host "      [MATCH] This is the expected Cluster IP!" -ForegroundColor Green
            }
            if ($address -eq $ListenerIP) {
                Write-Host "      [MATCH] This is the expected AG Listener IP!" -ForegroundColor Green
            }
            Write-Host ""
        }
    } else {
        Write-Host "    [INFO] No IP resources found yet" -ForegroundColor Gray
    }
    
    Write-Host "3. Checking DNS Registration..." -ForegroundColor Yellow
    
    try {
        $clusterDNS = Resolve-DnsName $ClusterName -ErrorAction Stop
        Write-Host "    $ClusterName resolves to: $($clusterDNS[0].IPAddress)" -ForegroundColor White
        if ($clusterDNS[0].IPAddress -eq $ClusterIP) {
            Write-Host "      [OK] Cluster IP matches!" -ForegroundColor Green
        } else {
            Write-Host "      [WARNING] IP mismatch! Expected: $ClusterIP" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "    [INFO] $ClusterName not in DNS yet" -ForegroundColor Gray
    }
    
    try {
        $listenerDNS = Resolve-DnsName $ListenerName -ErrorAction Stop
        Write-Host "    $ListenerName resolves to: $($listenerDNS[0].IPAddress)" -ForegroundColor White
        if ($listenerDNS[0].IPAddress -eq $ListenerIP) {
            Write-Host "      [OK] Listener IP matches!" -ForegroundColor Green
        } else {
            Write-Host "      [WARNING] IP mismatch! Expected: $ListenerIP" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "    [INFO] $ListenerName not in DNS yet (AG not created)" -ForegroundColor Gray
    }
    
    Write-Host ""
    Write-Host "4. Checking Availability Groups..." -ForegroundColor Yellow
    
    try {
        Import-Module SqlServer -ErrorAction Stop
        $server = New-Object Microsoft.SqlServer.Management.Smo.Server "localhost"
        
        if ($server.AvailabilityGroups.Count -gt 0) {
            foreach ($ag in $server.AvailabilityGroups) {
                Write-Host "    AG Name: $($ag.Name)" -ForegroundColor White
                foreach ($listener in $ag.AvailabilityGroupListeners) {
                    Write-Host "      Listener: $($listener.Name)" -ForegroundColor Gray
                    foreach ($ip in $listener.AvailabilityGroupListenerIPAddresses) {
                        Write-Host "        IP: $($ip.IPAddress)" -ForegroundColor Gray
                        Write-Host "        Port: $($ip.Port)" -ForegroundColor Gray
                    }
                }
            }
        } else {
            Write-Host "    [INFO] No Availability Groups found yet" -ForegroundColor Gray
        }
    } catch {
        Write-Host "    [INFO] Cannot check AG (SQL Server not installed or not accessible)" -ForegroundColor Gray
    }
    
} catch {
    Write-Host "  [INFO] This machine is not part of a cluster yet" -ForegroundColor Gray
    Write-Host "  Run 06-CreateCluster.ps1 to create the cluster" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  IP Allocation Summary" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Physical IPs (Manually Assigned):" -ForegroundColor Yellow
Write-Host "  LAB-DC:   172.18.171.53 (iSCSI Target)" -ForegroundColor Gray
Write-Host "  SQLNODE1: 172.18.171.54" -ForegroundColor Gray
Write-Host "  SQLNODE2: 172.18.171.55" -ForegroundColor Gray
Write-Host ""
Write-Host "Virtual IPs (Auto-Assigned by Windows/SQL):" -ForegroundColor Yellow
Write-Host "  Cluster:    $ClusterIP (Created by: 06-CreateCluster.ps1)" -ForegroundColor Gray
Write-Host "  AG Listener: $ListenerIP (Created by: 09-CreateAvailabilityGroup.sql)" -ForegroundColor Gray
Write-Host ""
Write-Host "Note: Virtual IPs float between nodes during failover" -ForegroundColor Cyan
