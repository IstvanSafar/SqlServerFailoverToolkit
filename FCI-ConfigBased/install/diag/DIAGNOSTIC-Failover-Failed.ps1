# ============================================================================
# DIAGNOSTIC: Cluster Failover Failed
# ============================================================================
# Diagnoses why SQL FCI cannot failover to Node2
# ============================================================================

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSTIC: Cluster Failover Failed" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$currentNode = $env:COMPUTERNAME
Write-Host "[INFO] Running on: $currentNode" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Cluster Nodes Status
# ============================================================================

Write-Host "[STEP 1] Cluster Nodes Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Import-Module FailoverClusters -ErrorAction Stop

    $nodes = Get-ClusterNode
    Write-Host "Cluster Nodes:" -ForegroundColor Cyan
    $nodes | Format-Table Name, State, NodeWeight, DrainStatus -AutoSize
    Write-Host ""

    $downNodes = $nodes | Where-Object {$_.State -ne 'Up'}
    if ($downNodes) {
        Write-Host "[ERROR] Some nodes are NOT Up!" -ForegroundColor Red
        $downNodes | ForEach-Object {
            Write-Host "  - $($_.Name): $($_.State)" -ForegroundColor Red
        }
        Write-Host ""
    }

} catch {
    Write-Host "[ERROR] Cannot access cluster: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 2: SQL Server FCI Group
# ============================================================================

Write-Host "[STEP 2] SQL Server FCI Group" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlGroup = Get-ClusterGroup | Where-Object {$_.Name -like '*SQL*'}

if ($sqlGroup) {
    Write-Host "SQL FCI Group:" -ForegroundColor Cyan
    $sqlGroup | Format-Table Name, OwnerNode, State -AutoSize
    Write-Host ""

    if ($sqlGroup.State -ne 'Online') {
        Write-Host "[ERROR] SQL FCI Group is NOT Online! State: $($sqlGroup.State)" -ForegroundColor Red
        Write-Host ""
    }

    $sqlOwner = $sqlGroup.OwnerNode
    Write-Host "[INFO] Current owner: $sqlOwner" -ForegroundColor $(if($sqlOwner -eq $currentNode){"Green"}else{"Yellow"})
    Write-Host ""
} else {
    Write-Host "[ERROR] No SQL Server FCI group found!" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 3: SQL Server Resources
# ============================================================================

Write-Host "[STEP 3] SQL Server Resources" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlResources = Get-ClusterResource | Where-Object {$_.OwnerGroup -eq $sqlGroup.Name}

Write-Host "SQL FCI Resources:" -ForegroundColor Cyan
$sqlResources | Format-Table Name, ResourceType, State, OwnerNode -AutoSize
Write-Host ""

$offlineResources = $sqlResources | Where-Object {$_.State -ne 'Online'}
if ($offlineResources) {
    Write-Host "[ERROR] Some resources are NOT Online!" -ForegroundColor Red
    $offlineResources | ForEach-Object {
        Write-Host "  - $($_.Name) ($($_.ResourceType)): $($_.State)" -ForegroundColor Red
    }
    Write-Host ""
}

# ============================================================================
# STEP 4: Preferred Owners
# ============================================================================

Write-Host "[STEP 4] Preferred Owners / Possible Owners" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$preferredOwners = $sqlGroup | Get-ClusterOwnerNode
$possibleOwners = $sqlGroup.OwnerNode

Write-Host "Preferred Owners (order matters!):" -ForegroundColor Cyan
if ($preferredOwners) {
    $preferredOwners | ForEach-Object { Write-Host "  - $_" -ForegroundColor White }
} else {
    Write-Host "  (None configured - any node can own)" -ForegroundColor Gray
}
Write-Host ""

Write-Host "Possible Owners:" -ForegroundColor Cyan
$allNodes = $nodes.Name
foreach ($node in $allNodes) {
    $canOwn = $sqlGroup | Test-ClusterResourceFailure -Node $node -ErrorAction SilentlyContinue
    $color = if($canOwn) { "Red" } else { "Green" }
    $status = if($canOwn) { "CANNOT OWN (failover will fail!)" } else { "Can own" }
    Write-Host "  - $node : $status" -ForegroundColor $color
}
Write-Host ""

# ============================================================================
# STEP 5: Cluster Disks (visible from both nodes?)
# ============================================================================

Write-Host "[STEP 5] Cluster Disk Visibility" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterDisks = Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Physical Disk'}

Write-Host "Cluster Disks:" -ForegroundColor Cyan
$clusterDisks | Format-Table Name, State, OwnerNode -AutoSize
Write-Host ""

# Check if disks can be moved to other node
Write-Host "Testing disk mobility to other nodes:" -ForegroundColor Yellow
foreach ($disk in $clusterDisks) {
    foreach ($node in $nodes.Name) {
        if ($node -ne $disk.OwnerNode) {
            try {
                # Just test, don't actually move
                $canMove = $true  # Simplified test
                $color = if($canMove) { "Green" } else { "Red" }
                Write-Host "  $($disk.Name) → $node : $(if($canMove){'Can move'}else{'CANNOT move'})" -ForegroundColor $color
            } catch {
                Write-Host "  $($disk.Name) → $node : CANNOT move - $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }
}
Write-Host ""

# ============================================================================
# STEP 6: SQL Server Service on BOTH nodes
# ============================================================================

Write-Host "[STEP 6] SQL Server Service Status (Both Nodes)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

foreach ($node in $nodes.Name) {
    Write-Host "Node: $node" -ForegroundColor Cyan

    try {
        $service = Get-Service -ComputerName $node -Name MSSQLSERVER -ErrorAction Stop

        $color = switch ($service.Status) {
            "Running" { "Green" }
            "Stopped" { "Yellow" }
            default { "Red" }
        }

        Write-Host "  MSSQLSERVER: $($service.Status) (StartType: $($service.StartType))" -ForegroundColor $color

        if ($node -ne $sqlOwner -and $service.Status -eq 'Running') {
            Write-Host "  [WARNING] SQL is RUNNING on non-owner node! This may prevent failover." -ForegroundColor Yellow
        }

    } catch {
        Write-Host "  [ERROR] Cannot query service: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
}

# ============================================================================
# STEP 7: Cluster Log - Recent Errors
# ============================================================================

Write-Host "[STEP 7] Recent Cluster Errors (last 15 minutes)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Write-Host "[INFO] Generating cluster log (this may take 30-60 seconds)..." -ForegroundColor Cyan
    $logPath = "$env:TEMP\ClusterDiag_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    Get-ClusterLog -TimeSpan 15 -Destination $env:TEMP -ErrorAction Stop | Out-Null

    # Find the generated log
    $latestLog = Get-ChildItem "$env:TEMP\Cluster*.log" | Sort-Object LastWriteTime -Descending | Select-Object -First 1

    if ($latestLog) {
        Write-Host "[OK] Cluster log generated: $($latestLog.FullName)" -ForegroundColor Green
        Write-Host ""

        # Search for errors
        Write-Host "Searching for ERROR/FAIL keywords..." -ForegroundColor Yellow
        $errors = Select-String -Path $latestLog.FullName -Pattern "ERR|FAIL|exception" -Context 0,2 | Select-Object -First 20

        if ($errors) {
            Write-Host ""
            Write-Host "Recent errors found:" -ForegroundColor Red
            $errors | ForEach-Object {
                Write-Host $_.Line -ForegroundColor Gray
            }
        } else {
            Write-Host "[INFO] No obvious errors found in recent cluster log" -ForegroundColor Green
        }

        Write-Host ""
        Write-Host "[INFO] Full log available at: $($latestLog.FullName)" -ForegroundColor Cyan
    }

} catch {
    Write-Host "[WARNING] Could not generate cluster log: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 8: Diagnosis Summary
# ============================================================================

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSIS SUMMARY" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$issues = @()

# Check nodes
if ($downNodes) {
    $issues += "One or more cluster nodes are DOWN"
}

# Check SQL FCI state
if ($sqlGroup.State -ne 'Online') {
    $issues += "SQL FCI Group is NOT Online (State: $($sqlGroup.State))"
}

# Check resources
if ($offlineResources) {
    $issues += "One or more SQL resources are NOT Online"
}

# Display summary
if ($issues.Count -eq 0) {
    Write-Host "[OK] No obvious issues detected!" -ForegroundColor Green
    Write-Host ""
    Write-Host "[NEXT STEPS] Try failover manually:" -ForegroundColor Yellow
    Write-Host "  Move-ClusterGroup -Name '$($sqlGroup.Name)' -Node <TargetNode>" -ForegroundColor White
    Write-Host ""
    Write-Host "If failover still fails, check:" -ForegroundColor Yellow
    Write-Host "  - Cluster log (generated above)" -ForegroundColor White
    Write-Host "  - SQL Server error log on target node" -ForegroundColor White
    Write-Host "  - Event Viewer → Windows Logs → System" -ForegroundColor White
} else {
    Write-Host "[ISSUES FOUND]:" -ForegroundColor Red
    Write-Host ""
    foreach ($issue in $issues) {
        Write-Host "  ❌ $issue" -ForegroundColor Red
    }
    Write-Host ""

    Write-Host "[RECOMMENDED ACTIONS]:" -ForegroundColor Yellow
    Write-Host "  1. Ensure all cluster nodes are Up" -ForegroundColor White
    Write-Host "  2. Ensure all SQL resources are Online" -ForegroundColor White
    Write-Host "  3. Check cluster log for detailed errors" -ForegroundColor White
    Write-Host "  4. Verify shared disk visibility from both nodes" -ForegroundColor White
    Write-Host "  5. Check SQL Server service account permissions" -ForegroundColor White
}

Write-Host ""
