# ============================================================================
# Cluster Reports Backup Script
# ============================================================================
# Backs up ALL cluster diagnostic reports from C:\Windows\Cluster\Reports
# Use this to preserve cluster health baselines, validation reports, etc.
# ============================================================================
# Can be run anytime after cluster creation
# Useful before major changes or for Microsoft Support cases
# ============================================================================

param(
    [Parameter(Mandatory=$false)]
    [string]$DestinationPath = ""
)

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Cluster Reports Backup Utility" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# CHECK 1: Source Directory
# ============================================================================
$clusterReportsPath = "C:\Windows\Cluster\Reports"

if (-not (Test-Path $clusterReportsPath)) {
    Write-Host "[ERROR] Cluster reports directory not found: $clusterReportsPath" -ForegroundColor Red
    Write-Host "[INFO] This directory is created by Windows Failover Clustering" -ForegroundColor Yellow
    Write-Host "[ACTION] Ensure Failover Clustering feature is installed and cluster is created" -ForegroundColor Cyan
    exit 1
}

Write-Host "[OK] Cluster reports directory found" -ForegroundColor Green
Write-Host "  Path: $clusterReportsPath" -ForegroundColor White
Write-Host ""

# ============================================================================
# CHECK 2: Count Files
# ============================================================================
$reportFiles = Get-ChildItem -Path $clusterReportsPath -File -ErrorAction SilentlyContinue

if (-not $reportFiles -or $reportFiles.Count -eq 0) {
    Write-Host "[WARNING] No report files found in cluster reports directory!" -ForegroundColor Yellow
    Write-Host "[INFO] This may indicate cluster validation has not been run yet" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[ACTION] Run cluster validation to generate reports:" -ForegroundColor Yellow
    Write-Host "  Test-Cluster -Verbose" -ForegroundColor White
    Write-Host ""
    exit 1
}

Write-Host "[INFO] Found $($reportFiles.Count) cluster report file(s)" -ForegroundColor Cyan
Write-Host ""

# Show file details
Write-Host "[FILES TO BACKUP]:" -ForegroundColor Yellow
$reportFiles | Format-Table Name, @{Label="Size(KB)";Expression={[math]::Round($_.Length/1KB,2)}}, LastWriteTime -AutoSize
Write-Host ""

$totalSizeMB = [math]::Round(($reportFiles | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
Write-Host "[INFO] Total size: $totalSizeMB MB" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# DETERMINE DESTINATION
# ============================================================================
if ([string]::IsNullOrEmpty($DestinationPath)) {
    # Default: Create timestamped folder in current script directory
    $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $RootDir = Split-Path -Parent $ScriptDir
    $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $DestinationPath = "$RootDir\ClusterReports_$timestamp"
}

Write-Host "[INFO] Backup destination:" -ForegroundColor Cyan
Write-Host "  Path: $DestinationPath" -ForegroundColor White
Write-Host ""

# ============================================================================
# CONFIRMATION
# ============================================================================
Write-Host "[ACTION] Ready to backup cluster reports" -ForegroundColor Yellow
Write-Host ""
$confirm = Read-Host "Continue with backup? [Y/n]"

if ($confirm -eq 'n' -or $confirm -eq 'N') {
    Write-Host "[CANCELLED] Backup cancelled by user" -ForegroundColor Yellow
    exit 0
}

Write-Host ""

# ============================================================================
# PERFORM BACKUP
# ============================================================================
Write-Host "[RUNNING] Backing up cluster reports..." -ForegroundColor Cyan
Write-Host ""

try {
    # Create destination directory
    if (-not (Test-Path $DestinationPath)) {
        New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
        Write-Host "[OK] Created backup directory" -ForegroundColor Green
    }

    # Copy all files
    $successCount = 0
    $failCount = 0

    foreach ($file in $reportFiles) {
        try {
            Copy-Item -Path $file.FullName -Destination $DestinationPath -Force -ErrorAction Stop
            $successCount++
            Write-Host "  Copied: $($file.Name)" -ForegroundColor Gray
        } catch {
            Write-Host "  [ERROR] Failed to copy: $($file.Name)" -ForegroundColor Red
            Write-Host "          Error: $($_.Exception.Message)" -ForegroundColor Red
            $failCount++
        }
    }

    Write-Host ""

    # ============================================================================
    # CREATE README
    # ============================================================================
    $readmePath = "$DestinationPath\README.txt"
    $readmeContent = @"
Cluster Reports Backup
======================

Backup Date:     $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
Source Path:     $clusterReportsPath
Files Backed Up: $successCount
Failed Files:    $failCount
Total Size:      $totalSizeMB MB

CONTENTS
--------
This directory contains all cluster diagnostic reports from:
  C:\Windows\Cluster\Reports

These reports include:
  - Cluster validation reports (Validation*.htm)
  - Cluster creation logs
  - Configuration change reports
  - Health check reports
  - Diagnostic summaries

USAGE
-----
Validation Reports:
  - Open any Validation*.htm file in a web browser
  - Review warnings and errors
  - Required for Microsoft Support cases

Other Reports:
  - Cluster configuration baselines
  - Troubleshooting reference
  - Change history documentation

MICROSOFT SUPPORT
-----------------
If you need to open a support case with Microsoft regarding this cluster,
include the validation report from this backup.

Most Recent Validation Report:
$((Get-ChildItem "$DestinationPath\Validation*.htm*" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1).Name)

IMPORTANT
---------
Keep this backup for:
  - Production deployment records
  - Disaster recovery documentation
  - Compliance and audit requirements
  - Microsoft Support escalations

Generated by: FCI-ConfigBased\install\BACKUP-ClusterReports.ps1
"@

    Set-Content -Path $readmePath -Value $readmeContent -Encoding UTF8
    Write-Host "[OK] Created README.txt" -ForegroundColor Green
    Write-Host ""

    # ============================================================================
    # SUMMARY
    # ============================================================================
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  Backup Complete!" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[SUMMARY]:" -ForegroundColor Cyan
    Write-Host "  Source:      $clusterReportsPath" -ForegroundColor White
    Write-Host "  Destination: $DestinationPath" -ForegroundColor White
    Write-Host "  Success:     $successCount file(s)" -ForegroundColor Green
    if ($failCount -gt 0) {
        Write-Host "  Failed:      $failCount file(s)" -ForegroundColor Red
    }
    Write-Host "  Total Size:  $totalSizeMB MB" -ForegroundColor White
    Write-Host ""

    Write-Host "[FILES BACKED UP]:" -ForegroundColor Cyan
    Get-ChildItem -Path $DestinationPath -File | Format-Table Name, @{Label="Size(KB)";Expression={[math]::Round($_.Length/1KB,2)}} -AutoSize

    Write-Host ""
    Write-Host "[IMPORTANT] These reports contain:" -ForegroundColor Yellow
    Write-Host "  - Cluster validation results" -ForegroundColor White
    Write-Host "  - Network and storage configuration" -ForegroundColor White
    Write-Host "  - Health check baselines" -ForegroundColor White
    Write-Host "  - Required for Microsoft Support cases" -ForegroundColor White
    Write-Host ""

    # ============================================================================
    # ACTIONS
    # ============================================================================
    Write-Host "[ACTIONS]:" -ForegroundColor Yellow
    Write-Host ""

    $openFolder = Read-Host "Open backup folder now? [y/N]"
    if ($openFolder -eq 'y' -or $openFolder -eq 'Y') {
        Start-Process explorer.exe -ArgumentList $DestinationPath
        Write-Host "[OK] Opened backup folder" -ForegroundColor Green
        Write-Host ""
    }

    # Find and offer to open validation report
    $validationReport = Get-ChildItem "$DestinationPath\Validation*.htm*" -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending |
                        Select-Object -First 1

    if ($validationReport) {
        $openReport = Read-Host "Open validation report now? [y/N]"
        if ($openReport -eq 'y' -or $openReport -eq 'Y') {
            Start-Process $validationReport.FullName
            Write-Host "[OK] Opened validation report in browser" -ForegroundColor Green
            Write-Host ""
        }
    }

    Write-Host ""
    Write-Host "[TIP] Keep this backup for documentation and Microsoft Support!" -ForegroundColor Cyan
    Write-Host ""

} catch {
    Write-Host ""
    Write-Host "[ERROR] Backup failed!" -ForegroundColor Red
    Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

Write-Host "Script complete!" -ForegroundColor Green
Write-Host ""
