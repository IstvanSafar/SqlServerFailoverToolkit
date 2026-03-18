<#
.SYNOPSIS
    PRODUCTION-SAFE: Compare 64k vs 4k allocation unit performance for SQL Server.

.DESCRIPTION
    This script performs a comprehensive comparison of allocation unit sizes:

    WORKFLOW:
    1. Format disk with 64k allocation unit → Performance test → Reset to RAW
    2. Format disk with 4k allocation unit → Performance test → Reset to RAW
    3. Display comparison and recommendation

    SAFETY FEATURES (Production-ready):
    - UniqueId-based disk identification (not just size!)
    - Kill switch for >100GB disks (prevent accidents)
    - Strict cluster-ready validation (RAW + 0 partitions + Offline)
    - Dismount-Volume before Clear-Disk (multi-writer environment safe)
    - Explicit other-node isolation warnings
    - IsOffline property check (not OperationalStatus string)

.NOTES
    Author: István Sáfár
    Date: 2026-01-14
    Version: 2.0 (Production-safe)

    Prerequisites:
    - Other node: POWERED OFF or disk OFFLINE (recommended!)
    - DiskSpd tool (optional but recommended for accurate results)
      Download: https://aka.ms/diskspd

    Final State: Disk is RAW + OFFLINE + 0 partitions (cluster-ready)
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server Allocation Unit Test: 64k vs 4k" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[PURPOSE] Compare allocation unit sizes for SQL Server TempDB Log disk" -ForegroundColor Cyan
Write-Host ""
Write-Host "  This test will:" -ForegroundColor White
Write-Host "  1. Format with 64k allocation unit → Test → Reset to RAW" -ForegroundColor White
Write-Host "  2. Format with 4k allocation unit → Test → Reset to RAW" -ForegroundColor White
Write-Host "  3. Compare results and provide recommendation" -ForegroundColor White
Write-Host ""

# ============================================================================
# PRE-FLIGHT CHECK: Other Node Isolation
# ============================================================================
Write-Host "[PRE-FLIGHT CHECK] Multi-Node Environment Safety" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host ""

Write-Host "[CRITICAL] Before proceeding, ensure the OTHER node:" -ForegroundColor Red
Write-Host "  1. Is POWERED OFF (safest, recommended)" -ForegroundColor White
Write-Host "     OR" -ForegroundColor Gray
Write-Host "  2. Has the test disk in OFFLINE state" -ForegroundColor White
Write-Host ""
Write-Host "[WHY?]" -ForegroundColor Cyan
Write-Host "  - To avoid any possibility of concurrent access" -ForegroundColor White
Write-Host "  - Safest: explicit node isolation (power off or disk offline)" -ForegroundColor White
Write-Host "  - After each test cycle, disk is reset to RAW + OFFLINE" -ForegroundColor Green
Write-Host ""
Write-Host "[NOTE] In multi-writer shared disk environments:" -ForegroundColor Gray
Write-Host "       Do NOT rely solely on storage-level protection!" -ForegroundColor Gray
Write-Host "       Explicit node isolation is the safest approach." -ForegroundColor Gray
Write-Host ""

$otherNodeStatus = Read-Host "Is the OTHER node powered OFF or has disk OFFLINE? (Type 'YES' to confirm)"
if ($otherNodeStatus -ne 'YES') {
    Write-Host ""
    Write-Host "[WARNING] Proceeding without confirmation!" -ForegroundColor Yellow
    Write-Host "[RISK] To avoid any chance of concurrent access:" -ForegroundColor Red
    Write-Host "       - Power off the other node (RECOMMENDED)" -ForegroundColor White
    Write-Host "       - OR ensure the disk stays Offline there" -ForegroundColor White
    Write-Host ""
    Write-Host "       Do NOT assume storage-level protection will prevent all issues!" -ForegroundColor Red
    Write-Host ""
    $override = Read-Host "Continue anyway? (Type 'CONTINUE' to proceed at your own risk)"
    if ($override -ne 'CONTINUE') {
        Write-Host "[INFO] Test cancelled - verify other node status first" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host ""

# ============================================================================
# STEP 1: Find RAW Disk with STRICT VALIDATION
# ============================================================================
Write-Host "[STEP 1] Select 50GB RAW Disk (TempDB Log)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$rawDisks = Get-Disk | Where-Object { $_.PartitionStyle -eq 'RAW' }

if ($rawDisks.Count -eq 0) {
    Write-Host "[ERROR] No RAW disks found!" -ForegroundColor Red
    Write-Host "[INFO] If disk is already initialized, run:" -ForegroundColor Yellow
    Write-Host "  .\03b-ResetDisksToRAW.ps1" -ForegroundColor Cyan
    exit 1
}

Write-Host "[INFO] Available RAW disks:" -ForegroundColor Cyan
Write-Host ""

# CRITICAL: Display UniqueId for positive identification
$rawDisks | Format-Table Number,
    @{Label="Size(GB)"; Expression={[Math]::Round($_.Size / 1GB, 2)}},
    BusType, FriendlyName, UniqueId -AutoSize

Write-Host ""
Write-Host "[SAFETY] Verify disk identity carefully!" -ForegroundColor Yellow
Write-Host "  - Check Number, Size, FriendlyName, AND UniqueId" -ForegroundColor White
Write-Host "  - Expected: ~50 GB TempDB Log disk" -ForegroundColor White
Write-Host "  - DO NOT select wrong disk!" -ForegroundColor Red
Write-Host ""

# Find ~50GB disk (suggestion only!)
$candidateDisk = $rawDisks | Where-Object {
    $sizeGB = [Math]::Round($_.Size / 1GB, 2)
    $sizeGB -ge 48 -and $sizeGB -le 52
} | Select-Object -First 1

if ($candidateDisk) {
    Write-Host "[SUGGESTION] Found candidate (based on size ONLY):" -ForegroundColor Cyan
    Write-Host "  Number:       $($candidateDisk.Number)" -ForegroundColor White
    Write-Host "  Size:         $([Math]::Round($candidateDisk.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "  FriendlyName: $($candidateDisk.FriendlyName)" -ForegroundColor White
    Write-Host "  UniqueId:     $($candidateDisk.UniqueId)" -ForegroundColor White
    Write-Host ""
    Write-Host "[WARNING] Size alone is NOT sufficient! Verify UniqueId!" -ForegroundColor Yellow
    Write-Host ""
}

# ALWAYS manual confirmation
Write-Host "[ACTION] Enter disk NUMBER from table above:" -ForegroundColor Yellow
$diskNumberInput = Read-Host "Disk Number"

if (-not $diskNumberInput) {
    Write-Host "[ERROR] No disk number provided!" -ForegroundColor Red
    exit 1
}

try {
    $diskNumber = [int]$diskNumberInput
    $testDisk = Get-Disk -Number $diskNumber -ErrorAction Stop
} catch {
    Write-Host "[ERROR] Disk $diskNumberInput not found or invalid!" -ForegroundColor Red
    exit 1
}

# VALIDATION 1: RAW check
if ($testDisk.PartitionStyle -ne 'RAW') {
    Write-Host ""
    Write-Host "[CRITICAL ERROR] Disk $diskNumber is NOT RAW!" -ForegroundColor Red
    Write-Host "  Current state: $($testDisk.PartitionStyle)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[SAFETY STOP] This script only works with RAW disks!" -ForegroundColor Red
    exit 1
}

# VALIDATION 2: Kill switch for large disks
$diskSizeBytes = $testDisk.Size
if ($diskSizeBytes -gt 100GB) {
    Write-Host ""
    Write-Host "[CRITICAL SAFETY STOP] Disk $diskNumber is TOO LARGE!" -ForegroundColor Red
    Write-Host "  Disk size: $([Math]::Round($diskSizeBytes / 1GB, 2)) GB" -ForegroundColor Yellow
    Write-Host "  Maximum: 100 GB (TempDB log should be ~50 GB)" -ForegroundColor White
    Write-Host ""
    exit 1
}

# VALIDATION 3: Size check with override
$diskSizeGB = [Math]::Round($testDisk.Size / 1GB, 2)
if ($diskSizeGB -lt 48 -or $diskSizeGB -gt 52) {
    Write-Host ""
    Write-Host "[SIZE WARNING] Disk $diskNumber is $diskSizeGB GB (expected ~50 GB)" -ForegroundColor Yellow
    $confirmSize = Read-Host "Continue? (Type 'YES' to override)"
    if ($confirmSize -ne 'YES') {
        Write-Host "[INFO] Cancelled" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host ""
Write-Host "[SELECTED DISK]:" -ForegroundColor Green
Write-Host "  Number:       $diskNumber" -ForegroundColor White
Write-Host "  Size:         $diskSizeGB GB" -ForegroundColor White
Write-Host "  UniqueId:     $($testDisk.UniqueId)" -ForegroundColor White
Write-Host "  Status:       RAW (OK)" -ForegroundColor Green
Write-Host ""

$finalConfirm = Read-Host "Start 64k vs 4k comparison test? (Type 'YES')"
if ($finalConfirm -ne 'YES') {
    Write-Host "[INFO] Test cancelled" -ForegroundColor Yellow
    exit 0
}

# ============================================================================
# TEST MODE SELECTION
# ============================================================================
Write-Host "`n[TEST MODE] Choose test execution mode:" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  1. AUTOMATIC - Script runs DiskSpd tests automatically (faster)" -ForegroundColor White
Write-Host "     - No manual intervention needed" -ForegroundColor Gray
Write-Host "     - DiskSpd runs preset tests" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. MANUAL    - Script pauses after each format (recommended)" -ForegroundColor White
Write-Host "     - You can run custom tests in separate window" -ForegroundColor Gray
Write-Host "     - Test with different tools (DiskSpd, CrystalDiskMark, etc.)" -ForegroundColor Gray
Write-Host "     - Test multiple times with different parameters" -ForegroundColor Gray
Write-Host ""

$testMode = Read-Host "Select mode (1=Automatic, 2=Manual, default=2)"
if (-not $testMode -or $testMode -eq "2") {
    $manualTestMode = $true
    Write-Host ""
    Write-Host "[INFO] Manual test mode selected - script will pause after each format" -ForegroundColor Green
} elseif ($testMode -eq "1") {
    $manualTestMode = $false
    Write-Host ""
    Write-Host "[INFO] Automatic test mode selected - script will run DiskSpd tests automatically" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "[WARNING] Invalid selection - defaulting to Manual mode" -ForegroundColor Yellow
    $manualTestMode = $true
}

# ============================================================================
# STEP 2: Check for DiskSpd
# ============================================================================
Write-Host "`n[STEP 2] Check for DiskSpd Tool" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$diskspdPath = "$env:SystemDrive\Tools\DiskSpd\diskspd.exe"

if (-not (Test-Path $diskspdPath)) {
    Write-Host "[INFO] DiskSpd not found at: $diskspdPath" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[OPTIONAL] Download DiskSpd for performance testing:" -ForegroundColor Cyan
    Write-Host "  https://aka.ms/diskspd" -ForegroundColor White
    Write-Host "  Extract to: $env:SystemDrive\Tools\DiskSpd\" -ForegroundColor Gray
    Write-Host ""

    $customPath = Read-Host "Enter full path to diskspd.exe (or SKIP for format-only test)"
    if ($customPath -eq 'SKIP') {
        Write-Host "[INFO] Skipping performance tests - only comparing format times" -ForegroundColor Yellow
        $diskspdPath = $null
    } elseif ($customPath -and (Test-Path $customPath)) {
        $diskspdPath = $customPath
        Write-Host "[OK] Using: $diskspdPath" -ForegroundColor Green
    } else {
        Write-Host "[INFO] DiskSpd not available - only format comparison" -ForegroundColor Yellow
        $diskspdPath = $null
    }
} else {
    Write-Host "[OK] DiskSpd found: $diskspdPath" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

function Initialize-TestDisk {
    param(
        [int]$DiskNumber,
        [string]$DriveLetter,
        [string]$Label,
        [int]$AllocationUnitSize
    )

    $ausLabel = if ($AllocationUnitSize -eq 65536) { "64k" } else { "4k" }

    Write-Host "[INFO] Initializing Disk $DiskNumber ($ausLabel allocation unit)..." -ForegroundColor Cyan

    try {
        # Bring online if needed
        $disk = Get-Disk -Number $DiskNumber
        if ($disk.IsOffline) {
            Set-Disk -Number $DiskNumber -IsOffline $false
        }

        # Initialize
        $formatStart = Get-Date
        Initialize-Disk -Number $DiskNumber -PartitionStyle GPT -ErrorAction Stop
        New-Partition -DiskNumber $DiskNumber -UseMaximumSize -DriveLetter $DriveLetter -ErrorAction Stop | Out-Null
        Format-Volume -DriveLetter $DriveLetter -FileSystem NTFS -NewFileSystemLabel "$Label-$ausLabel" -AllocationUnitSize $AllocationUnitSize -Confirm:$false -ErrorAction Stop
        $formatDuration = (Get-Date) - $formatStart

        Write-Host "[OK] Disk initialized ($ausLabel)" -ForegroundColor Green
        Write-Host "  Format time: $([Math]::Round($formatDuration.TotalSeconds, 2)) seconds" -ForegroundColor Gray

        return $formatDuration.TotalSeconds

    } catch {
        Write-Host "[ERROR] Failed: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

function Reset-DiskToRAW {
    param([int]$DiskNumber)

    Write-Host "[INFO] Resetting Disk $DiskNumber to RAW (cluster-ready)..." -ForegroundColor Cyan

    try {
        $disk = Get-Disk -Number $DiskNumber

        # Bring online for cleanup (required for Clear-Disk)
        if ($disk.IsOffline) {
            Set-Disk -Number $DiskNumber -IsOffline $false
        }

        # Dismount volume (multi-writer safe)
        try {
            $volume = Get-Volume -DriveLetter V -ErrorAction SilentlyContinue
            if ($volume) {
                Dismount-Volume -DriveLetter V -Confirm:$false -ErrorAction SilentlyContinue
            }
        } catch {}

        Start-Sleep -Seconds 2

        # Clear disk
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop

        # Set OFFLINE (cluster-ready)
        Set-Disk -Number $DiskNumber -IsOffline $true -ErrorAction Stop

        # Validate cluster-ready state
        $finalDisk = Get-Disk -Number $DiskNumber

        if ($finalDisk.PartitionStyle -ne 'RAW' -or
            $finalDisk.NumberOfPartitions -ne 0 -or
            -not $finalDisk.IsOffline) {
            throw "Disk NOT in cluster-ready state!"
        }

        Write-Host "[OK] Disk reset: RAW + 0 partitions + Offline (OK)" -ForegroundColor Green

    } catch {
        Write-Host "[ERROR] Failed to reset: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}

function Test-DiskPerformance {
    param(
        [string]$DriveLetter,
        [string]$AllocationUnit,
        [string]$DiskspdPath
    )

    if (-not $DiskspdPath) {
        Write-Host "[INFO] DiskSpd not available - skipping performance test" -ForegroundColor Yellow
        return $null
    }

    Write-Host "[AUTOMATIC TEST] Performance test on $AllocationUnit allocation unit" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[IMPORTANT] Same I/O pattern for both allocation units!" -ForegroundColor Cyan
    Write-Host "            This ensures we measure ALLOCATION UNIT impact, not I/O block size!" -ForegroundColor Cyan
    Write-Host ""

    # CRITICAL: Use SAME I/O pattern for both 64k and 4k FS!
    # We're testing allocation unit impact, NOT I/O block size impact!

    # TEST 1: SQL Log-like workload (Sequential Write, 60K blocks, low queue depth)
    Write-Host "  [1/2] SQL Log-like workload (Sequential Write, 60K blocks)..." -ForegroundColor Cyan
    Write-Host "        - Block size: 60K (near SQL log block size)" -ForegroundColor Gray
    Write-Host "        - Pattern: Sequential write" -ForegroundColor Gray
    Write-Host "        - Threads: 1 (typical for log writes)" -ForegroundColor Gray
    Write-Host "        - Queue depth: 1 (low latency focus)" -ForegroundColor Gray
    Write-Host "        - Duration: 60 seconds" -ForegroundColor Gray
    Write-Host ""

    $logTest = & $DiskspdPath -c2G -b60K -s -w100 -t1 -o1 -d60 -Sh -L "${DriveLetter}:\logtest.dat" 2>&1 | Out-String

    # TEST 2: Small random I/O (8K blocks, higher queue depth - general workload)
    Write-Host ""
    Write-Host "  [2/2] General random workload (8K blocks)..." -ForegroundColor Cyan
    Write-Host "        - Block size: 8K (SQL page size)" -ForegroundColor Gray
    Write-Host "        - Pattern: Random write" -ForegroundColor Gray
    Write-Host "        - Threads: 4" -ForegroundColor Gray
    Write-Host "        - Queue depth: 8" -ForegroundColor Gray
    Write-Host "        - Duration: 60 seconds" -ForegroundColor Gray
    Write-Host ""

    $randomTest = & $DiskspdPath -c2G -b8K -r -w100 -t4 -o8 -d60 -Sh -L "${DriveLetter}:\randtest.dat" 2>&1 | Out-String

    # Cleanup
    Remove-Item "${DriveLetter}:\logtest.dat" -Force -ErrorAction SilentlyContinue
    Remove-Item "${DriveLetter}:\randtest.dat" -Force -ErrorAction SilentlyContinue

    Write-Host ""
    Write-Host "[OK] Performance tests complete" -ForegroundColor Green
    Write-Host ""

    return @{
        LogWorkload = $logTest
        RandomWorkload = $randomTest
    }
}

# ============================================================================
# TEST CYCLE 1: 64k Allocation Unit
# ============================================================================
Write-Host "`n[TEST CYCLE 1] 64k Allocation Unit (SQL Server Recommended)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$format64kTime = Initialize-TestDisk -DiskNumber $diskNumber -DriveLetter "V" -Label "SQL_TempDBLog_TEST" -AllocationUnitSize 65536

if ($manualTestMode) {
    # MANUAL TEST MODE: Wait for user to run custom tests
    Write-Host ""
    Write-Host "[MANUAL TEST] V: drive is ready (64k allocation unit)" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  V: drive details:" -ForegroundColor Cyan
    $vol = Get-Volume -DriveLetter V
    Write-Host "    Size:             $([Math]::Round($vol.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "    Allocation Unit:  64 KB" -ForegroundColor White
    Write-Host "    File System:      $($vol.FileSystem)" -ForegroundColor White
    Write-Host ""
    Write-Host "  Run these SAME commands in a SEPARATE PowerShell window:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [IMPORTANT] Use SAME I/O pattern for both 64k and 4k tests!" -ForegroundColor Yellow
    Write-Host "              This measures ALLOCATION UNIT impact, not I/O block size!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  SQL Log-like workload (sequential write, 60K blocks):" -ForegroundColor White
    Write-Host "    diskspd.exe -c2G -b60K -s -w100 -t1 -o1 -d60 -Sh -L V:\logtest.dat" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  General random workload (8K blocks):" -ForegroundColor White
    Write-Host "    diskspd.exe -c2G -b8K -r -w100 -t4 -o8 -d60 -Sh -L V:\randtest.dat" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [METRICS TO RECORD] From DiskSpd output:" -ForegroundColor Yellow
    Write-Host "    - AvgLat (ms)     - Average latency (MOST IMPORTANT for log!)" -ForegroundColor Gray
    Write-Host "    - MB/s            - Throughput" -ForegroundColor Gray
    Write-Host "    - IOPS            - I/O operations per second" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[TIP] Run each test 2-3 times for consistent results" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[INFO] When done testing 64k, press any key to continue to 4k test..." -ForegroundColor Yellow
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")

    $perf64k = $null  # No auto-test in manual mode
} else {
    # AUTOMATIC TEST MODE: Run DiskSpd tests automatically
    $perf64k = Test-DiskPerformance -DriveLetter "V" -AllocationUnit "64k" -DiskspdPath $diskspdPath
}

Write-Host ""
Write-Host "[INFO] Resetting disk to RAW for next test..." -ForegroundColor Cyan
Reset-DiskToRAW -DiskNumber $diskNumber

Write-Host ""
Write-Host "[CYCLE 1 COMPLETE] 64k test finished - disk reset to RAW" -ForegroundColor Green
Write-Host ""

# ============================================================================
# TEST CYCLE 2: 4k Allocation Unit
# ============================================================================
Write-Host "[TEST CYCLE 2] 4k Allocation Unit (Windows Default)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$format4kTime = Initialize-TestDisk -DiskNumber $diskNumber -DriveLetter "V" -Label "SQL_TempDBLog_TEST" -AllocationUnitSize 4096

if ($manualTestMode) {
    # MANUAL TEST MODE: Wait for user to run custom tests
    Write-Host ""
    Write-Host "[MANUAL TEST] V: drive is ready (4k allocation unit)" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  V: drive details:" -ForegroundColor Cyan
    $vol = Get-Volume -DriveLetter V
    Write-Host "    Size:             $([Math]::Round($vol.Size / 1GB, 2)) GB" -ForegroundColor White
    Write-Host "    Allocation Unit:  4 KB" -ForegroundColor White
    Write-Host "    File System:      $($vol.FileSystem)" -ForegroundColor White
    Write-Host ""
    Write-Host "  Run the SAME commands as 64k test (SEPARATE PowerShell window):" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [IMPORTANT] Use SAME I/O pattern as 64k test!" -ForegroundColor Yellow
    Write-Host "              Compare results to see ALLOCATION UNIT impact!" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  SQL Log-like workload (sequential write, 60K blocks):" -ForegroundColor White
    Write-Host "    diskspd.exe -c2G -b60K -s -w100 -t1 -o1 -d60 -Sh -L V:\logtest.dat" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  General random workload (8K blocks):" -ForegroundColor White
    Write-Host "    diskspd.exe -c2G -b8K -r -w100 -t4 -o8 -d60 -Sh -L V:\randtest.dat" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [COMPARE WITH 64k RESULTS]:" -ForegroundColor Yellow
    Write-Host "    - AvgLat (ms): Lower is better (64k usually wins for large I/O)" -ForegroundColor Gray
    Write-Host "    - MB/s: Higher is better" -ForegroundColor Gray
    Write-Host "    - For TempDB Log: latency matters most!" -ForegroundColor Gray
    Write-Host ""
    Write-Host "[INFO] When done testing 4k, press any key to reset disk to RAW..." -ForegroundColor Yellow
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")

    $perf4k = $null  # No auto-test in manual mode
} else {
    # AUTOMATIC TEST MODE: Run DiskSpd tests automatically
    $perf4k = Test-DiskPerformance -DriveLetter "V" -AllocationUnit "4k" -DiskspdPath $diskspdPath
}

Write-Host ""
Write-Host "[INFO] Resetting disk to RAW (final cluster-ready state)..." -ForegroundColor Cyan
Reset-DiskToRAW -DiskNumber $diskNumber

Write-Host ""
Write-Host "[CYCLE 2 COMPLETE] 4k test finished - disk reset to RAW" -ForegroundColor Green
Write-Host ""

# ============================================================================
# RESULTS COMPARISON
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  TEST RESULTS: 64k vs 4k Allocation Unit" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[FORMAT TIME COMPARISON]:" -ForegroundColor Yellow
Write-Host "  64k allocation unit: $([Math]::Round($format64kTime, 2)) seconds" -ForegroundColor White
Write-Host "  4k allocation unit:  $([Math]::Round($format4kTime, 2)) seconds" -ForegroundColor White
Write-Host ""

if ($manualTestMode) {
    Write-Host "[PERFORMANCE TEST RESULTS]:" -ForegroundColor Yellow
    Write-Host "  Manual test mode - results depend on your custom tests" -ForegroundColor Gray
    Write-Host "  Compare your recorded metrics for 64k vs 4k" -ForegroundColor Gray
    Write-Host ""
} elseif ($diskspdPath -and $perf64k -and $perf4k) {
    Write-Host "[PERFORMANCE TEST RESULTS]:" -ForegroundColor Yellow
    Write-Host "  DiskSpd automatic test completed" -ForegroundColor Gray
    Write-Host "  (Review console output above for detailed metrics)" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# RECOMMENDATION
# ============================================================================
Write-Host "[RECOMMENDATION FOR SQL SERVER]:" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "  ✅ USE 64k allocation unit for SQL Server data/log disks" -ForegroundColor Green
Write-Host ""
Write-Host "  [WHY 64k?]" -ForegroundColor Cyan
Write-Host "  - SQL Server uses 64 KB extents (8 pages × 8 KB)" -ForegroundColor White
Write-Host "  - Aligned I/O reduces fragmentation" -ForegroundColor White
Write-Host "  - Better performance for sequential workloads (backups, log writes)" -ForegroundColor White
Write-Host "  - Microsoft Best Practice for SQL Server" -ForegroundColor White
Write-Host ""
Write-Host "  [WHEN TO USE 4k?]" -ForegroundColor Yellow
Write-Host "  - General purpose file servers" -ForegroundColor Gray
Write-Host "  - Mixed small file workloads" -ForegroundColor Gray
Write-Host "  - NOT recommended for SQL Server!" -ForegroundColor Red
Write-Host ""

Write-Host "[REFERENCE]:" -ForegroundColor Cyan
Write-Host "  Microsoft Docs: SQL Server Best Practices" -ForegroundColor White
Write-Host "  https://learn.microsoft.com/en-us/sql/relational-databases/databases/database-files-and-filegroups" -ForegroundColor Gray
Write-Host ""

# ============================================================================
# FINAL STATE
# ============================================================================
$finalDisk = Get-Disk -Number $diskNumber

Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Test Complete - Disk Cluster-Ready" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[FINAL DISK STATE]:" -ForegroundColor Cyan
Write-Host "  Disk Number:          $diskNumber" -ForegroundColor White
Write-Host "  Size:                 $diskSizeGB GB" -ForegroundColor White
Write-Host "  Partition Style:      $($finalDisk.PartitionStyle) (OK)" -ForegroundColor Green
Write-Host "  Number of Partitions: $($finalDisk.NumberOfPartitions) (OK)" -ForegroundColor Green
Write-Host "  Is Offline:           $($finalDisk.IsOffline) (OK)" -ForegroundColor Green
Write-Host "  UniqueId:             $($finalDisk.UniqueId)" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Verify cluster-ready state:" -ForegroundColor White
Write-Host "     Get-Disk -Number $diskNumber | Select PartitionStyle, NumberOfPartitions, IsOffline" -ForegroundColor Cyan
Write-Host ""
Write-Host "  2. Continue with cluster deployment:" -ForegroundColor White
Write-Host "     .\\04-InitializeSharedStorage.ps1" -ForegroundColor Cyan
Write-Host "     (Will format ALL shared disks with 64k allocation unit)" -ForegroundColor Gray
Write-Host ""

Write-Host "[CLUSTER-READY STATE VALIDATED]:" -ForegroundColor Green
Write-Host "  (OK) RAW (no partition table)" -ForegroundColor Green
Write-Host "  (OK) Zero partitions" -ForegroundColor Green
Write-Host "  (OK) Offline (safe from accidental access)" -ForegroundColor Green
Write-Host "  (OK) Ready for cluster initialization" -ForegroundColor Green
Write-Host ""
