# ============================================================================
# Cluster Validation Report Diagnostic
# ============================================================================
# Checks if cluster validation report exists and is detectable by 07-InstallFCI.ps1
# ============================================================================

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Cluster Validation Report Diagnostic" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CHECK 1: Default Report Location
# ============================================================================
Write-Host "[CHECK 1] Default Report Location" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$defaultReportPath = "C:\Windows\Cluster\Reports"

if (Test-Path $defaultReportPath) {
    Write-Host "[OK] Report directory exists: $defaultReportPath" -ForegroundColor Green
} else {
    Write-Host "[ERROR] Report directory NOT found: $defaultReportPath" -ForegroundColor Red
    Write-Host "[INFO] This directory is created by Windows Failover Clustering" -ForegroundColor Yellow
    Write-Host "[ACTION] Ensure Failover Clustering feature is installed" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# CHECK 2: Find ALL Validation Reports (any age)
# ============================================================================
Write-Host "[CHECK 2] All Validation Reports (any age)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (Test-Path $defaultReportPath) {
    # Note: Windows creates .htm files (not .html)
    $allReports = Get-ChildItem "$defaultReportPath\Validation*.htm*" -ErrorAction SilentlyContinue |
                  Sort-Object LastWriteTime -Descending

    if ($allReports) {
        Write-Host "[INFO] Found $($allReports.Count) validation report(s):" -ForegroundColor Cyan
        Write-Host ""

        foreach ($report in $allReports) {
            $ageInDays = [math]::Round(((Get-Date) - $report.LastWriteTime).TotalDays, 1)
            $ageColor = if ($ageInDays -le 7) { "Green" } else { "Yellow" }

            Write-Host "  File: $($report.Name)" -ForegroundColor White
            Write-Host "  Path: $($report.FullName)" -ForegroundColor Gray
            Write-Host "  Date: $($report.LastWriteTime) ($ageInDays days ago)" -ForegroundColor $ageColor
            Write-Host "  Size: $([math]::Round($report.Length / 1KB, 2)) KB" -ForegroundColor Gray
            Write-Host ""
        }
    } else {
        Write-Host "[WARNING] No validation reports found in: $defaultReportPath" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[SKIPPED] Cannot check (directory doesn't exist)" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# CHECK 3: Reports Detected by 07-InstallFCI.ps1 (Last 7 Days)
# ============================================================================
Write-Host "[CHECK 3] Reports Visible to 07-InstallFCI.ps1 (Last 7 Days)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# This is EXACTLY how 07-InstallFCI.ps1 checks for reports (lines 167-169)
# Note: Windows creates .htm files (not .html)
$recentReports = Get-ChildItem "$defaultReportPath\Validation*.htm*" -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-7) } |
    Sort-Object LastWriteTime -Descending

if ($recentReports) {
    Write-Host "[OK] 07-InstallFCI.ps1 WILL DETECT these reports:" -ForegroundColor Green
    Write-Host ""

    foreach ($report in $recentReports) {
        $ageInHours = [math]::Round(((Get-Date) - $report.LastWriteTime).TotalHours, 1)

        Write-Host "  File: $($report.Name)" -ForegroundColor Green
        Write-Host "  Path: $($report.FullName)" -ForegroundColor Gray
        Write-Host "  Date: $($report.LastWriteTime) ($ageInHours hours ago)" -ForegroundColor Green
        Write-Host ""
    }

    Write-Host "[RESULT] When you run 07-InstallFCI.ps1, it will ask:" -ForegroundColor Cyan
    Write-Host "  'Run validation test again? [y/N]'" -ForegroundColor White
    Write-Host "  (You can press N to skip)" -ForegroundColor White
    Write-Host ""

} else {
    Write-Host "[WARNING] 07-InstallFCI.ps1 will NOT detect any reports!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[REASON] No reports found that match ALL criteria:" -ForegroundColor Yellow
    Write-Host "  1. Located in: $defaultReportPath" -ForegroundColor White
    Write-Host "  2. File name matches: Validation*.htm* (.htm or .html)" -ForegroundColor White
    Write-Host "  3. Modified within: Last 7 days" -ForegroundColor White
    Write-Host ""

    if ($allReports) {
        $oldestRecent = $allReports | Select-Object -First 1
        $ageInDays = [math]::Round(((Get-Date) - $oldestRecent.LastWriteTime).TotalDays, 1)

        Write-Host "[INFO] Your most recent report is $ageInDays days old" -ForegroundColor Cyan
        Write-Host "  File: $($oldestRecent.Name)" -ForegroundColor White
        Write-Host "  Date: $($oldestRecent.LastWriteTime)" -ForegroundColor White
        Write-Host ""

        if ($ageInDays -gt 7) {
            Write-Host "[SOLUTION] Re-run cluster validation test:" -ForegroundColor Cyan
            Write-Host "  Test-Cluster -Verbose" -ForegroundColor White
            Write-Host ""
        }
    } else {
        Write-Host "[SOLUTION] Run cluster validation test for the first time:" -ForegroundColor Cyan
        Write-Host "  Test-Cluster -Verbose" -ForegroundColor White
        Write-Host ""
    }
}

# ============================================================================
# CHECK 4: Cluster Service Status
# ============================================================================
Write-Host "[CHECK 4] Cluster Service Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterService = Get-Service -Name ClusSvc -ErrorAction SilentlyContinue

if ($clusterService) {
    Write-Host "[INFO] Cluster Service (ClusSvc):" -ForegroundColor Cyan
    Write-Host "  Status:       $($clusterService.Status)" -ForegroundColor $(if($clusterService.Status -eq "Running"){"Green"}else{"Yellow"})
    Write-Host "  Startup Type: $($clusterService.StartType)" -ForegroundColor White
    Write-Host ""

    if ($clusterService.Status -ne "Running") {
        Write-Host "[WARNING] Cluster service is not running!" -ForegroundColor Yellow
        Write-Host "[INFO] Validation reports require an active cluster" -ForegroundColor Yellow
        Write-Host ""
    }
} else {
    Write-Host "[WARNING] Cluster service not found!" -ForegroundColor Yellow
    Write-Host "[INFO] Failover Clustering feature may not be installed" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# CHECK 5: Cluster Configuration
# ============================================================================
Write-Host "[CHECK 5] Cluster Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $cluster = Get-Cluster -ErrorAction Stop
    $clusterNodes = Get-ClusterNode -ErrorAction Stop

    Write-Host "[INFO] Cluster Details:" -ForegroundColor Cyan
    Write-Host "  Cluster Name: $($cluster.Name)" -ForegroundColor White
    Write-Host "  Domain:       $($cluster.Domain)" -ForegroundColor White
    Write-Host "  Nodes:        $($clusterNodes.Count)" -ForegroundColor White
    Write-Host ""

    Write-Host "[INFO] Cluster Nodes:" -ForegroundColor Cyan
    $clusterNodes | Format-Table Name, State, @{Label="ID";Expression={$_.Id}} -AutoSize

    Write-Host ""

} catch {
    Write-Host "[ERROR] Cannot query cluster information!" -ForegroundColor Red
    Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] This is expected if cluster is not yet created" -ForegroundColor Cyan
    Write-Host "[INFO] Run 05-CreateCluster.ps1 first before validation" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# ACTIONS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Actions Available" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($recentReports) {
    Write-Host "[1] Open latest validation report:" -ForegroundColor Yellow
    $response = Read-Host "    Open report now? [y/N]"

    if ($response -eq 'y' -or $response -eq 'Y') {
        Write-Host ""
        Write-Host "[INFO] Opening report: $($recentReports[0].Name)" -ForegroundColor Cyan
        Start-Process $recentReports[0].FullName
        Write-Host "[OK] Report opened in browser" -ForegroundColor Green
        Write-Host ""
    }

    Write-Host "[2] Copy report to current directory:" -ForegroundColor Yellow
    $response = Read-Host "    Copy report? [y/N]"

    if ($response -eq 'y' -or $response -eq 'Y') {
        $destination = ".\ValidationReport_$(Get-Date -Format 'yyyyMMdd_HHmmss').html"
        Copy-Item -Path $recentReports[0].FullName -Destination $destination -Force
        Write-Host ""
        Write-Host "[OK] Report copied to: $destination" -ForegroundColor Green
        Write-Host ""
    }

} elseif ($cluster) {
    Write-Host "[ACTION] Run cluster validation test:" -ForegroundColor Yellow
    Write-Host ""
    $response = Read-Host "    Run Test-Cluster now? [y/N] (takes 10-15 minutes)"

    if ($response -eq 'y' -or $response -eq 'Y') {
        Write-Host ""
        Write-Host "[INFO] Starting cluster validation test..." -ForegroundColor Cyan
        Write-Host "[INFO] This may take 10-15 minutes..." -ForegroundColor Yellow
        Write-Host ""

        try {
            Test-Cluster -Verbose
            Write-Host ""
            Write-Host "[OK] Cluster validation completed!" -ForegroundColor Green
            Write-Host ""

            # Re-check for reports
            # Note: Windows creates .htm files (not .html)
            $newReports = Get-ChildItem "$defaultReportPath\Validation*.htm*" -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-30) } |
                Sort-Object LastWriteTime -Descending

            if ($newReports) {
                Write-Host "[OK] New validation report created:" -ForegroundColor Green
                Write-Host "  File: $($newReports[0].Name)" -ForegroundColor White
                Write-Host "  Path: $($newReports[0].FullName)" -ForegroundColor Gray
                Write-Host ""

                $openReport = Read-Host "Open report now? [y/N]"
                if ($openReport -eq 'y' -or $openReport -eq 'Y') {
                    Start-Process $newReports[0].FullName
                }
            }

        } catch {
            Write-Host ""
            Write-Host "[ERROR] Cluster validation failed!" -ForegroundColor Red
            Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host ""
        }
    }
}

Write-Host ""

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CHECKLIST]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "Report directory exists:" -ForegroundColor White -NoNewline
Write-Host $(if (Test-Path $defaultReportPath) { " YES" } else { " NO" }) -ForegroundColor $(if (Test-Path $defaultReportPath) { "Green" } else { "Red" })

Write-Host "Reports found (any age):" -ForegroundColor White -NoNewline
Write-Host $(if ($allReports) { " $($allReports.Count) report(s)" } else { " NONE" }) -ForegroundColor $(if ($allReports) { "Green" } else { "Yellow" })

Write-Host "Recent reports (last 7 days):" -ForegroundColor White -NoNewline
Write-Host $(if ($recentReports) { " $($recentReports.Count) report(s)" } else { " NONE" }) -ForegroundColor $(if ($recentReports) { "Green" } else { "Yellow" })

Write-Host "07-InstallFCI.ps1 will detect:" -ForegroundColor White -NoNewline
Write-Host $(if ($recentReports) { " YES (will ask to skip)" } else { " NO (will prompt to run)" }) -ForegroundColor $(if ($recentReports) { "Green" } else { "Yellow" })

Write-Host ""

if ($recentReports) {
    Write-Host "[RESULT] You're ready to run 07-InstallFCI.ps1!" -ForegroundColor Green
    Write-Host "  The script will detect your validation report and ask if you want to skip re-running." -ForegroundColor White
} else {
    Write-Host "[RESULT] 07-InstallFCI.ps1 will prompt you to run validation." -ForegroundColor Yellow
    Write-Host "  You can run it now using this diagnostic, or let 07-InstallFCI.ps1 run it." -ForegroundColor White
}

Write-Host ""
Write-Host "Diagnostic complete!" -ForegroundColor Green
Write-Host ""
