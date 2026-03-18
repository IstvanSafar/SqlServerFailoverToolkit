$ErrorActionPreference = "Stop"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Quick Cluster Connectivity Fix" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$Node2 = "SQLNODE2"

Write-Host "Step 1: Starting Cluster Service on both nodes..." -ForegroundColor Yellow

try {
    Start-Service ClusSvc -ErrorAction Stop
    Set-Service ClusSvc -StartupType Automatic
    Write-Host "  [OK] SQLNODE1 Cluster Service started" -ForegroundColor Green
} catch {
    Write-Host "  [WARNING] SQLNODE1 Cluster Service: $_" -ForegroundColor Yellow
}

try {
    Invoke-Command -ComputerName $Node2 -ScriptBlock {
        Start-Service ClusSvc
        Set-Service ClusSvc -StartupType Automatic
    } -ErrorAction Stop
    Write-Host "  [OK] SQLNODE2 Cluster Service started" -ForegroundColor Green
} catch {
    Write-Host "  [WARNING] SQLNODE2 Cluster Service: $_" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Step 2: Configuring firewall on SQLNODE1..." -ForegroundColor Yellow

$rules = @(
    "Failover Clusters",
    "File and Printer Sharing",
    "Remote Event Log Management",
    "Windows Management Instrumentation (WMI)"
)

foreach ($rule in $rules) {
    try {
        netsh advfirewall firewall set rule group="$rule" new enable=yes | Out-Null
        Write-Host "  [OK] $rule enabled" -ForegroundColor Green
    } catch {
        Write-Host "  [WARNING] $rule: $_" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "Step 3: Configuring firewall on SQLNODE2..." -ForegroundColor Yellow

try {
    Invoke-Command -ComputerName $Node2 -ScriptBlock {
        $rules = $using:rules
        foreach ($rule in $rules) {
            netsh advfirewall firewall set rule group="$rule" new enable=yes | Out-Null
        }
    } -ErrorAction Stop
    Write-Host "  [OK] All rules enabled on SQLNODE2" -ForegroundColor Green
} catch {
    Write-Host "  [ERROR] Cannot configure SQLNODE2 firewall remotely" -ForegroundColor Red
    Write-Host "  Please run these commands on SQLNODE2 directly:" -ForegroundColor Yellow
    Write-Host ""
    foreach ($rule in $rules) {
        Write-Host "    netsh advfirewall firewall set rule group=`"$rule`" new enable=yes" -ForegroundColor White
    }
}

Write-Host ""
Write-Host "Step 4: Testing connectivity..." -ForegroundColor Yellow

Start-Sleep -Seconds 3

$tests = @{
    "Ping" = { Test-Connection $Node2 -Count 1 -Quiet }
    "SMB (445)" = { (Test-NetConnection $Node2 -Port 445 -WarningAction SilentlyContinue).TcpTestSucceeded }
    "RPC (135)" = { (Test-NetConnection $Node2 -Port 135 -WarningAction SilentlyContinue).TcpTestSucceeded }
    "WinRM (5985)" = { (Test-WSMan $Node2 -ErrorAction SilentlyContinue) -ne $null }
}

foreach ($test in $tests.GetEnumerator()) {
    Write-Host "  $($test.Key): " -NoNewline
    $result = & $test.Value
    if ($result) {
        Write-Host "OK" -ForegroundColor Green
    } else {
        Write-Host "FAILED" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "Step 5: Verifying Cluster Service..." -ForegroundColor Yellow

try {
    $svc1 = Get-Service ClusSvc
    Write-Host "  SQLNODE1: $($svc1.Status)" -ForegroundColor $(if($svc1.Status -eq "Running"){"Green"}else{"Red"})
} catch {
    Write-Host "  SQLNODE1: ERROR" -ForegroundColor Red
}

try {
    $svc2 = Get-Service -ComputerName $Node2 -Name ClusSvc -ErrorAction Stop
    Write-Host "  SQLNODE2: $($svc2.Status)" -ForegroundColor $(if($svc2.Status -eq "Running"){"Green"}else{"Red"})
} catch {
    Write-Host "  SQLNODE2: Cannot query" -ForegroundColor Red
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Fix Applied!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""

$pingTest = Test-Connection $Node2 -Count 2 -Quiet
$smbTest = (Test-NetConnection $Node2 -Port 445 -WarningAction SilentlyContinue).TcpTestSucceeded

if ($pingTest -and $smbTest) {
    Write-Host "SUCCESS: SQLNODE2 is now accessible!" -ForegroundColor Green
    Write-Host ""
    Write-Host "You can now run:" -ForegroundColor Cyan
    Write-Host "  .\install\06-CreateCluster.ps1" -ForegroundColor White
} else {
    Write-Host "WARNING: Some connectivity issues remain" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Next steps:" -ForegroundColor Cyan
    Write-Host "  1. Log into SQLNODE2 directly" -ForegroundColor White
    Write-Host "  2. Run these commands:" -ForegroundColor White
    Write-Host ""
    Write-Host "     Start-Service ClusSvc" -ForegroundColor Gray
    Write-Host "     netsh advfirewall firewall set rule group=`"Failover Clusters`" new enable=yes" -ForegroundColor Gray
    Write-Host "     netsh advfirewall firewall set rule group=`"File and Printer Sharing`" new enable=yes" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  3. Then retry cluster creation from SQLNODE1" -ForegroundColor White
}

Write-Host ""
