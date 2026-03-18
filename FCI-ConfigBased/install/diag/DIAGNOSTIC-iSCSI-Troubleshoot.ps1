# ============================================================================
# iSCSI Troubleshooting Diagnostic Script
# ============================================================================
# Diagnoses iSCSI connectivity issues between cluster nodes and LAB-DC
# ============================================================================

param(
    [Parameter(Mandatory=$false)]
    [string]$DCIP = "192.168.48.10",

    [Parameter(Mandatory=$false)]
    [string]$TargetName = "sqlnode"
)

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  iSCSI Connectivity Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CONFIG]:" -ForegroundColor Yellow
Write-Host "  DC IP Address:  $DCIP" -ForegroundColor White
Write-Host "  Target Name:    $TargetName" -ForegroundColor White
Write-Host ""

# ============================================================================
# TEST 1: Network Connectivity
# ============================================================================
Write-Host "[TEST 1] Network Connectivity to LAB-DC" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Testing ping to $DCIP..." -ForegroundColor Cyan
$pingResult = Test-Connection -ComputerName $DCIP -Count 2 -Quiet

if ($pingResult) {
    Write-Host "[OK] LAB-DC is reachable via ping" -ForegroundColor Green
} else {
    Write-Host "[ERROR] LAB-DC is NOT reachable via ping!" -ForegroundColor Red
    Write-Host "[ACTION] Check network configuration and firewall" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# TEST 2: iSCSI Port Connectivity (TCP 3260)
# ============================================================================
Write-Host "[TEST 2] iSCSI Port Connectivity (TCP 3260)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Testing TCP connection to ${DCIP}:3260..." -ForegroundColor Cyan

try {
    $tcpClient = New-Object System.Net.Sockets.TcpClient
    $connect = $tcpClient.BeginConnect($DCIP, 3260, $null, $null)
    $wait = $connect.AsyncWaitHandle.WaitOne(3000, $false)

    if ($wait -and $tcpClient.Connected) {
        Write-Host "[OK] iSCSI port 3260 is OPEN and accepting connections" -ForegroundColor Green
        $tcpClient.Close()
    } else {
        Write-Host "[ERROR] Cannot connect to iSCSI port 3260!" -ForegroundColor Red
        Write-Host "[ACTION] Check LAB-DC firewall rules and iSCSI Target Server service" -ForegroundColor Yellow
        $tcpClient.Close()
    }
} catch {
    Write-Host "[ERROR] TCP connection failed: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 3: iSCSI Initiator Service
# ============================================================================
Write-Host "[TEST 3] Local iSCSI Initiator Service" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$iscsiService = Get-Service -Name MSiSCSI -ErrorAction SilentlyContinue

if ($iscsiService) {
    Write-Host "[INFO] iSCSI Initiator Service Status:" -ForegroundColor Cyan
    Write-Host "  Status:       $($iscsiService.Status)" -ForegroundColor White
    Write-Host "  Startup Type: $($iscsiService.StartType)" -ForegroundColor White

    if ($iscsiService.Status -eq "Running") {
        Write-Host "[OK] iSCSI Initiator is running" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] iSCSI Initiator is NOT running" -ForegroundColor Yellow
        Write-Host "[ACTION] Start service: Start-Service MSiSCSI" -ForegroundColor Yellow
    }
} else {
    Write-Host "[ERROR] iSCSI Initiator service not found!" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 4: Check This Node's IQN
# ============================================================================
Write-Host "[TEST 4] Local iSCSI Initiator IQN" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $initiatorName = (Get-InitiatorPort).NodeAddress | Select-Object -First 1
    Write-Host "[INFO] This node's IQN:" -ForegroundColor Cyan
    Write-Host "  $initiatorName" -ForegroundColor White
    Write-Host ""
    Write-Host "[ACTION] Ensure this IQN is added to LAB-DC iSCSI target ACL:" -ForegroundColor Yellow
    Write-Host "  1. On LAB-DC, open Server Manager -> File and Storage Services -> iSCSI" -ForegroundColor White
    Write-Host "  2. Right-click the SQL target -> Properties -> Initiators" -ForegroundColor White
    Write-Host "  3. Add this IQN: $initiatorName" -ForegroundColor White
} catch {
    Write-Host "[ERROR] Cannot get local IQN: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 5: iSCSI Target Portal
# ============================================================================
Write-Host "[TEST 5] iSCSI Target Portal Registration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$portal = Get-IscsiTargetPortal -TargetPortalAddress $DCIP -ErrorAction SilentlyContinue

if ($portal) {
    Write-Host "[OK] Target Portal is registered:" -ForegroundColor Green
    Write-Host "  Address:     $($portal.TargetPortalAddress)" -ForegroundColor White
    Write-Host "  Port:        $($portal.TargetPortalPortNumber)" -ForegroundColor White
    Write-Host "  Available:   $($portal.IsAvailable)" -ForegroundColor White
} else {
    Write-Host "[WARNING] Target Portal NOT registered" -ForegroundColor Yellow
    Write-Host "[ACTION] Add portal: New-IscsiTargetPortal -TargetPortalAddress $DCIP" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# TEST 6: Discover Available Targets
# ============================================================================
Write-Host "[TEST 6] iSCSI Target Discovery" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Forcing target discovery refresh..." -ForegroundColor Cyan
Update-IscsiTarget -ErrorAction SilentlyContinue | Out-Null
Start-Sleep -Seconds 2

$targets = Get-IscsiTarget -ErrorAction SilentlyContinue

if ($targets) {
    Write-Host "[OK] Discovered $($targets.Count) iSCSI target(s):" -ForegroundColor Green
    Write-Host ""

    foreach ($target in $targets) {
        $statusColor = if ($target.IsConnected) { "Green" } else { "Yellow" }
        Write-Host "TARGET:" -ForegroundColor Cyan
        Write-Host "  NodeAddress:  $($target.NodeAddress)" -ForegroundColor White
        Write-Host "  IsConnected:  $($target.IsConnected)" -ForegroundColor $statusColor
        Write-Host "  IsPersistent: $($target.IsPersistent)" -ForegroundColor White
        Write-Host ""
    }

    # Check for SQL target
    $sqlTarget = $targets | Where-Object { $_.NodeAddress -like "*$TargetName*" }
    if ($sqlTarget) {
        Write-Host "[OK] SQL cluster target FOUND: $($sqlTarget.NodeAddress)" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] SQL cluster target '$TargetName' NOT found in discovered targets" -ForegroundColor Yellow
    }

} else {
    Write-Host "[ERROR] NO iSCSI targets discovered!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "1. VERIFY LAB-DC iSCSI TARGET SERVER IS RUNNING:" -ForegroundColor Cyan
    Write-Host "   - On LAB-DC, run:" -ForegroundColor White
    Write-Host "     Get-Service MSiSCSI, WinTarget | Format-Table Name, Status, StartType" -ForegroundColor Gray
    Write-Host ""
    Write-Host "2. VERIFY iSCSI TARGET EXISTS ON LAB-DC:" -ForegroundColor Cyan
    Write-Host "   - On LAB-DC, run:" -ForegroundColor White
    Write-Host "     Get-IscsiServerTarget" -ForegroundColor Gray
    Write-Host ""
    Write-Host "3. VERIFY THIS NODE'S IQN IS IN THE TARGET ACL:" -ForegroundColor Cyan
    Write-Host "   - On LAB-DC, run:" -ForegroundColor White
    Write-Host "     Get-IscsiServerTarget -TargetName 'SQL-Cluster-Target' | Select-Object -ExpandProperty InitiatorIds" -ForegroundColor Gray
    Write-Host "   - Expected: Should include this node's IQN (shown above in TEST 4)" -ForegroundColor White
    Write-Host ""
    Write-Host "4. CHECK LAB-DC FIREWALL:" -ForegroundColor Cyan
    Write-Host "   - On LAB-DC, run:" -ForegroundColor White
    Write-Host "     Get-NetFirewallRule -DisplayName '*iSCSI*' | Format-Table DisplayName, Enabled, Direction" -ForegroundColor Gray
    Write-Host ""
}

Write-Host ""

# ============================================================================
# TEST 7: Active iSCSI Sessions
# ============================================================================
Write-Host "[TEST 7] Active iSCSI Sessions" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sessions = Get-IscsiSession -ErrorAction SilentlyContinue

if ($sessions) {
    Write-Host "[OK] Found $($sessions.Count) active iSCSI session(s):" -ForegroundColor Green
    Write-Host ""

    foreach ($session in $sessions) {
        Write-Host "SESSION:" -ForegroundColor Cyan
        Write-Host "  Target:      $($session.TargetNodeAddress)" -ForegroundColor White
        Write-Host "  Connected:   $($session.IsConnected)" -ForegroundColor White
        Write-Host "  Persistent:  $($session.IsPersistent)" -ForegroundColor White
        Write-Host "  SessionID:   $($session.SessionIdentifier)" -ForegroundColor Gray
        Write-Host ""
    }
} else {
    Write-Host "[WARNING] No active iSCSI sessions" -ForegroundColor Yellow
    Write-Host "[INFO] This is expected if you haven't connected to a target yet" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# TEST 8: Visible Disks
# ============================================================================
Write-Host "[TEST 8] Disk Visibility" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Rescanning storage..." -ForegroundColor Cyan
Update-HostStorageCache | Out-Null
Start-Sleep -Seconds 2

$allDisks = Get-Disk
$rawDisks = $allDisks | Where-Object { $_.PartitionStyle -eq 'RAW' }

Write-Host "[INFO] All visible disks:" -ForegroundColor Cyan
$allDisks | Format-Table Number, FriendlyName, @{Label="Size(GB)";Expression={[math]::Round($_.Size/1GB,2)}}, BusType, PartitionStyle, OperationalStatus -AutoSize

Write-Host ""
Write-Host "[INFO] RAW (uninitialized) disks: $($rawDisks.Count)" -ForegroundColor Cyan

if ($rawDisks.Count -ge 3) {
    Write-Host "[OK] Found 3+ RAW disks (likely shared storage)" -ForegroundColor Green
} else {
    Write-Host "[WARNING] Expected 3 RAW disks for SQL FCI (Data, Log, Backup)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CHECKLIST]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "Network connectivity to LAB-DC:" -ForegroundColor White -NoNewline
Write-Host $(if ($pingResult) { " OK" } else { " FAILED" }) -ForegroundColor $(if ($pingResult) { "Green" } else { "Red" })

Write-Host "iSCSI Initiator service running:" -ForegroundColor White -NoNewline
Write-Host $(if ($iscsiService.Status -eq "Running") { " OK" } else { " FAILED" }) -ForegroundColor $(if ($iscsiService.Status -eq "Running") { "Green" } else { "Red" })

Write-Host "iSCSI Target Portal registered:" -ForegroundColor White -NoNewline
Write-Host $(if ($portal) { " OK" } else { " FAILED" }) -ForegroundColor $(if ($portal) { "Green" } else { "Red" })

Write-Host "iSCSI Targets discovered:" -ForegroundColor White -NoNewline
Write-Host $(if ($targets) { " OK ($($targets.Count) target(s))" } else { " FAILED" }) -ForegroundColor $(if ($targets) { "Green" } else { "Red" })

Write-Host "Active iSCSI sessions:" -ForegroundColor White -NoNewline
Write-Host $(if ($sessions) { " OK ($($sessions.Count) session(s))" } else { " NONE" }) -ForegroundColor $(if ($sessions) { "Green" } else { "Yellow" })

Write-Host "RAW disks visible:" -ForegroundColor White -NoNewline
Write-Host " $($rawDisks.Count) disk(s)" -ForegroundColor $(if ($rawDisks.Count -ge 3) { "Green" } else { "Yellow" })

Write-Host ""

if (-not $targets) {
    Write-Host "[CRITICAL ISSUE]:" -ForegroundColor Red
    Write-Host "  No iSCSI targets discovered from LAB-DC!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[MOST LIKELY CAUSE]:" -ForegroundColor Yellow
    Write-Host "  This node's IQN is NOT added to the iSCSI target ACL on LAB-DC" -ForegroundColor White
    Write-Host ""
    Write-Host "[SOLUTION]:" -ForegroundColor Cyan
    Write-Host "  1. Copy this node's IQN (shown in TEST 4 above)" -ForegroundColor White
    Write-Host "  2. On LAB-DC, run the following PowerShell commands:" -ForegroundColor White
    Write-Host ""
    if ($initiatorName) {
        Write-Host "     # Add this node to the iSCSI target ACL" -ForegroundColor Gray
        Write-Host "     Set-IscsiServerTarget -TargetName 'SQL-Cluster-Target' -InitiatorIds @('IQN:iqn.1991-05.com.microsoft:sqlnode1', 'IQN:$initiatorName')" -ForegroundColor Cyan
    }
    Write-Host ""
    Write-Host "  3. Then re-run this diagnostic script to verify" -ForegroundColor White
    Write-Host ""
}

Write-Host "Diagnostic complete!" -ForegroundColor Green
Write-Host ""
