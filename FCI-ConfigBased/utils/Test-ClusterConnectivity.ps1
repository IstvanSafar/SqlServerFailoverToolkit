$ErrorActionPreference = "Continue"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Cluster Node Connectivity Diagnostics" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$Node1 = "SQLNODE1"
$Node2 = "SQLNODE2"

Write-Host "Testing connectivity to cluster nodes..." -ForegroundColor Yellow
Write-Host ""

Write-Host "1. DNS Resolution Test:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    try {
        $dns = Resolve-DnsName $node -ErrorAction Stop
        Write-Host "  $node : " -NoNewline
        Write-Host "Resolves to $($dns[0].IPAddress)" -ForegroundColor Green
    } catch {
        Write-Host "  $node : " -NoNewline
        Write-Host "DNS resolution failed" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "2. ICMP Ping Test:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    $ping = Test-Connection -ComputerName $node -Count 2 -Quiet
    Write-Host "  $node : " -NoNewline
    if ($ping) {
        Write-Host "Responds to ping" -ForegroundColor Green
    } else {
        Write-Host "No ping response" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "3. WinRM / PowerShell Remoting Test:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    try {
        $test = Test-WSMan -ComputerName $node -ErrorAction Stop
        Write-Host "  $node : " -NoNewline
        Write-Host "WinRM accessible (Port 5985/5986)" -ForegroundColor Green
    } catch {
        Write-Host "  $node : " -NoNewline
        Write-Host "WinRM not accessible" -ForegroundColor Red
        Write-Host "    Error: $($_.Exception.Message)" -ForegroundColor Gray
    }
}

Write-Host ""
Write-Host "4. Cluster Service Status:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    try {
        $service = Get-Service -ComputerName $node -Name ClusSvc -ErrorAction Stop
        Write-Host "  $node : " -NoNewline
        Write-Host "$($service.Status)" -ForegroundColor $(if($service.Status -eq "Running"){"Green"}else{"Yellow"})
    } catch {
        Write-Host "  $node : " -NoNewline
        Write-Host "Cannot query cluster service" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "5. Firewall Status:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    try {
        $fw = Get-Service -ComputerName $node -Name MpsSvc -ErrorAction Stop
        Write-Host "  $node Firewall: " -NoNewline
        Write-Host "$($fw.Status)" -ForegroundColor $(if($fw.Status -eq "Running"){"Yellow"}else{"Green"})
        
        if ($fw.Status -eq "Running") {
            Write-Host "    [INFO] Firewall is running - may need rules for clustering" -ForegroundColor Gray
        }
    } catch {
        Write-Host "  $node : Cannot query firewall" -ForegroundColor Gray
    }
}

Write-Host ""
Write-Host "6. Domain Membership:" -ForegroundColor Yellow
foreach ($node in @($Node1, $Node2)) {
    try {
        $comp = Get-WmiObject -ComputerName $node -Class Win32_ComputerSystem -ErrorAction Stop
        Write-Host "  $node : " -NoNewline
        if ($comp.PartOfDomain) {
            Write-Host "Domain: $($comp.Domain)" -ForegroundColor Green
        } else {
            Write-Host "Not in domain!" -ForegroundColor Red
        }
    } catch {
        Write-Host "  $node : Cannot query (may be connectivity issue)" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "7. Current Node:" -ForegroundColor Yellow
$currentNode = $env:COMPUTERNAME
Write-Host "  You are on: $currentNode" -ForegroundColor White
if ($currentNode -eq $Node1) {
    Write-Host "  [OK] Running from primary node (SQLNODE1)" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] Should run cluster creation from SQLNODE1" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Port Connectivity Tests" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Testing required clustering ports..." -ForegroundColor Yellow

$clusterPorts = @{
    "RPC Endpoint Mapper" = 135
    "NetBIOS" = 139
    "SMB" = 445
    "RPC Dynamic" = 49152
    "WinRM HTTP" = 5985
    "WinRM HTTPS" = 5986
}

foreach ($node in @($Node2)) {  # Test SQLNODE2 from SQLNODE1
    Write-Host ""
    Write-Host "Testing $node from $currentNode :" -ForegroundColor Yellow
    
    foreach ($portInfo in $clusterPorts.GetEnumerator()) {
        $portName = $portInfo.Key
        $port = $portInfo.Value
        
        try {
            $connection = Test-NetConnection -ComputerName $node -Port $port -WarningAction SilentlyContinue -ErrorAction Stop
            Write-Host "  Port $port ($portName): " -NoNewline
            if ($connection.TcpTestSucceeded) {
                Write-Host "Open" -ForegroundColor Green
            } else {
                Write-Host "Closed/Filtered" -ForegroundColor Red
            }
        } catch {
            Write-Host "  Port $port ($portName): " -NoNewline
            Write-Host "Test failed" -ForegroundColor Red
        }
    }
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Recommendations" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Common Fixes:" -ForegroundColor Yellow
Write-Host ""
Write-Host "1. Enable PowerShell Remoting on both nodes:" -ForegroundColor White
Write-Host "   Enable-PSRemoting -Force" -ForegroundColor Gray
Write-Host ""
Write-Host "2. Configure firewall for clustering:" -ForegroundColor White
Write-Host "   netsh advfirewall firewall set rule group=`"Failover Clusters`" new enable=yes" -ForegroundColor Gray
Write-Host "   OR run: .\optional\Optional-ConfigureFirewall.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "3. Ensure both nodes are in same domain:" -ForegroundColor White
Write-Host "   Check with: .\utils\Check-DomainStatus.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "4. Verify network connectivity:" -ForegroundColor White
Write-Host "   .\utils\Quick-NetworkCheck.ps1" -ForegroundColor Gray
Write-Host ""
Write-Host "5. Restart Cluster Service on both nodes:" -ForegroundColor White
Write-Host "   Restart-Service ClusSvc" -ForegroundColor Gray
Write-Host ""
Write-Host "6. Run Cluster Validation Test:" -ForegroundColor White
Write-Host "   Test-Cluster -Node SQLNODE1,SQLNODE2 -Include Network" -ForegroundColor Gray
