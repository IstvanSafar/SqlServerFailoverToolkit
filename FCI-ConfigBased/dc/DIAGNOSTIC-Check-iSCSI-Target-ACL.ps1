# ============================================================================
# LAB-DC: iSCSI Target ACL Diagnostic
# ============================================================================
# Shows current iSCSI target configuration and initiator ACL
# Run this on LAB-DC to diagnose why Node2 cannot discover targets
# ============================================================================

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  LAB-DC: iSCSI Target ACL Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CHECK 1: iSCSI Target Server Service
# ============================================================================
Write-Host "[CHECK 1] iSCSI Target Server Service" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$services = Get-Service -Name MSiSCSI, WinTarget -ErrorAction SilentlyContinue

if ($services) {
    $services | Format-Table Name, DisplayName, Status, StartType -AutoSize
    Write-Host ""

    $allRunning = ($services | Where-Object { $_.Status -ne "Running" }).Count -eq 0

    if ($allRunning) {
        Write-Host "[OK] All iSCSI services are running" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Some iSCSI services are not running!" -ForegroundColor Yellow
        Write-Host "[ACTION] Start services:" -ForegroundColor Cyan
        Write-Host "  Start-Service MSiSCSI, WinTarget" -ForegroundColor White
    }
} else {
    Write-Host "[ERROR] iSCSI Target Server not installed!" -ForegroundColor Red
    Write-Host "[ACTION] Install via Server Manager -> File and Storage Services" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# CHECK 2: List All iSCSI Targets
# ============================================================================
Write-Host "[CHECK 2] Configured iSCSI Targets" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$targets = Get-IscsiServerTarget -ErrorAction SilentlyContinue

if ($targets) {
    Write-Host "[INFO] Found $($targets.Count) iSCSI target(s):" -ForegroundColor Cyan
    Write-Host ""

    foreach ($target in $targets) {
        Write-Host "TARGET: $($target.TargetName)" -ForegroundColor Yellow
        Write-Host "  Status:       $($target.Status)" -ForegroundColor White
        Write-Host "  IQN:          $($target.TargetIqn)" -ForegroundColor White
        Write-Host "  LUN Count:    $($target.LunMappings.Count)" -ForegroundColor White
        Write-Host ""
        Write-Host "  INITIATOR IDs (ACL - who can connect):" -ForegroundColor Cyan

        if ($target.InitiatorIds.Count -gt 0) {
            foreach ($initiator in $target.InitiatorIds) {
                Write-Host "    - $initiator" -ForegroundColor White
            }
        } else {
            Write-Host "    - (NONE - target is OPEN to all initiators)" -ForegroundColor Yellow
        }

        Write-Host ""
        Write-Host "  LUN MAPPINGS:" -ForegroundColor Cyan

        if ($target.LunMappings.Count -gt 0) {
            $target.LunMappings | Format-Table @{Label="LUN";Expression={$_.Lun}}, Path, @{Label="Size(GB)";Expression={[math]::Round($_.Size/1GB,2)}} -AutoSize
        } else {
            Write-Host "    (No LUNs mapped)" -ForegroundColor Yellow
        }

        Write-Host ""
    }

} else {
    Write-Host "[ERROR] No iSCSI targets found!" -ForegroundColor Red
    Write-Host "[ACTION] Create target via Server Manager or PowerShell" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# CHECK 3: Expected Node IQNs
# ============================================================================
Write-Host "[CHECK 3] Expected Cluster Node IQNs" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Expected IQN format for cluster nodes:" -ForegroundColor Cyan
Write-Host "  Node1: iqn.1991-05.com.microsoft:sqlnode1.corp.local" -ForegroundColor Gray
Write-Host "  Node2: iqn.1991-05.com.microsoft:sqlnode2.corp.local" -ForegroundColor Gray
Write-Host "  (or similar, depending on hostname)" -ForegroundColor Gray
Write-Host ""

Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
Write-Host "  The InitiatorIds should contain the ACTUAL IQNs from SQLNODE1 and SQLNODE2," -ForegroundColor White
Write-Host "  NOT the target name or DC hostname!" -ForegroundColor White
Write-Host ""

# ============================================================================
# CHECK 4: Active iSCSI Sessions
# ============================================================================
Write-Host "[CHECK 4] Active iSCSI Connections" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sessions = Get-IscsiConnection -ErrorAction SilentlyContinue

if ($sessions) {
    Write-Host "[INFO] Active iSCSI connections: $($sessions.Count)" -ForegroundColor Cyan
    Write-Host ""

    $sessions | Format-Table InitiatorAddress, InitiatorPortNumber, TargetAddress, TargetPortNumber, ConnectionIdentifier -AutoSize

    Write-Host ""
    Write-Host "[INFO] Connected initiator addresses:" -ForegroundColor Cyan
    $uniqueIPs = $sessions | Select-Object -ExpandProperty InitiatorAddress -Unique
    foreach ($ip in $uniqueIPs) {
        Write-Host "  - $ip" -ForegroundColor White
    }

} else {
    Write-Host "[WARNING] No active iSCSI connections" -ForegroundColor Yellow
    Write-Host "[INFO] This is expected if cluster nodes haven't connected yet" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# CHECK 5: Virtual Disks (VHDs for iSCSI)
# ============================================================================
Write-Host "[CHECK 5] iSCSI Virtual Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$vdisks = Get-IscsiVirtualDisk -ErrorAction SilentlyContinue

if ($vdisks) {
    Write-Host "[INFO] Found $($vdisks.Count) virtual disk(s):" -ForegroundColor Cyan
    Write-Host ""

    $vdisks | Format-Table Path, @{Label="Size(GB)";Expression={[math]::Round($_.Size/1GB,2)}}, Status -AutoSize

} else {
    Write-Host "[WARNING] No virtual disks found" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# RECOMMENDATIONS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Recommendations" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$sqlTarget = $targets | Where-Object { $_.TargetName -like "*SQL*" -or $_.TargetName -like "*Cluster*" } | Select-Object -First 1

if ($sqlTarget) {
    Write-Host "[ANALYSIS] SQL Cluster Target: $($sqlTarget.TargetName)" -ForegroundColor Yellow
    Write-Host ""

    $initiatorIds = $sqlTarget.InitiatorIds

    # Check if initiator IDs look correct
    $hasWrongIQN = $false

    foreach ($id in $initiatorIds) {
        if ($id -like "*lab-dc*" -or $id -like "*target*") {
            Write-Host "[ERROR] Incorrect IQN in ACL: $id" -ForegroundColor Red
            Write-Host "  This looks like the target name or DC name, NOT a cluster node IQN!" -ForegroundColor Red
            $hasWrongIQN = $true
        } elseif ($id -notlike "*sqlnode*") {
            Write-Host "[WARNING] Unexpected IQN format: $id" -ForegroundColor Yellow
        }
    }

    Write-Host ""

    if ($hasWrongIQN -or $initiatorIds.Count -lt 2) {
        Write-Host "[ACTION REQUIRED] Fix the Initiator IDs ACL:" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "1. GET NODE IQNs:" -ForegroundColor Yellow
        Write-Host "   - On SQLNODE1, run:" -ForegroundColor White
        Write-Host "     (Get-InitiatorPort).NodeAddress | Select-Object -First 1" -ForegroundColor Gray
        Write-Host ""
        Write-Host "   - On SQLNODE2, run:" -ForegroundColor White
        Write-Host "     (Get-InitiatorPort).NodeAddress | Select-Object -First 1" -ForegroundColor Gray
        Write-Host ""
        Write-Host "2. UPDATE TARGET ACL (on LAB-DC):" -ForegroundColor Yellow
        Write-Host "   Set-IscsiServerTarget -TargetName '$($sqlTarget.TargetName)' ``" -ForegroundColor Cyan
        Write-Host "       -InitiatorIds @(" -ForegroundColor Cyan
        Write-Host "           'IQN:<sqlnode1-iqn-from-step-1>'," -ForegroundColor Cyan
        Write-Host "           'IQN:<sqlnode2-iqn-from-step-2>'" -ForegroundColor Cyan
        Write-Host "       )" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "3. VERIFY on cluster nodes:" -ForegroundColor Yellow
        Write-Host "   Get-IscsiTarget" -ForegroundColor Gray
        Write-Host "   (Should now show the SQL target)" -ForegroundColor Gray
        Write-Host ""
    } else {
        Write-Host "[OK] Initiator IDs look reasonable" -ForegroundColor Green
        Write-Host ""
        Write-Host "[INFO] Current ACL allows these initiators:" -ForegroundColor Cyan
        foreach ($id in $initiatorIds) {
            Write-Host "  - $id" -ForegroundColor White
        }
        Write-Host ""
    }

} else {
    Write-Host "[WARNING] No SQL/Cluster target found" -ForegroundColor Yellow
    Write-Host "[ACTION] Create iSCSI target for SQL cluster" -ForegroundColor Cyan
}

Write-Host ""
Write-Host "Diagnostic complete!" -ForegroundColor Green
Write-Host ""
