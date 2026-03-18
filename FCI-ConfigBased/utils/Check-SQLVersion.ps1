$ErrorActionPreference = "Continue"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  SQL Server Version Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$nodes = @("SQLNODE1", "SQLNODE2")

foreach ($node in $nodes) {
    Write-Host "Checking $node..." -ForegroundColor Yellow
    
    try {
        $version = Invoke-Command -ComputerName $node -ScriptBlock {
            try {
                $regPath = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.*\MSSQLServer\CurrentVersion" -ErrorAction Stop
                $regPath.CurrentVersion
            } catch {
                "Not Found"
            }
        } -ErrorAction Stop
        
        if ($version -ne "Not Found") {
            Write-Host "  Version: $version" -ForegroundColor White
            
            $parts = $version.Split('.')
            $build = [int]$parts[2]
            
            $cuLevel = switch ($build) {
                { $_ -lt 2000 } { "RTM" }
                { $_ -ge 2000 -and $_ -lt 4003 } { "RTM-CU1 to CU24" }
                { $_ -ge 4003 -and $_ -lt 4033 } { "CU25" }
                { $_ -ge 4033 -and $_ -lt 4123 } { "CU26" }
                { $_ -ge 4123 -and $_ -lt 4316 } { "CU27" }
                { $_ -ge 4316 } { "CU28 or later" }
                default { "Unknown" }
            }
            
            Write-Host "  CU Level: $cuLevel" -ForegroundColor $(if($build -ge 4316){"Green"}else{"Yellow"})
            
            if ($build -lt 4000) {
                Write-Host "  [WARNING] Should update to latest CU!" -ForegroundColor Red
            }
        } else {
            Write-Host "  Version: Not Found" -ForegroundColor Red
            Write-Host "  [ERROR] SQL Server may not be installed" -ForegroundColor Red
        }
        
    } catch {
        Write-Host "  [ERROR] Cannot connect to $node" -ForegroundColor Red
        Write-Host "  Error: $_" -ForegroundColor Gray
    }
    
    Write-Host ""
}

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Version Compatibility Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$versions = @{}
foreach ($node in $nodes) {
    try {
        $ver = Invoke-Command -ComputerName $node -ScriptBlock {
            (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL15.*\MSSQLServer\CurrentVersion" -ErrorAction Stop).CurrentVersion
        } -ErrorAction Stop
        $versions[$node] = $ver
    } catch {
        $versions[$node] = $null
    }
}

$allVersions = $versions.Values | Where-Object { $_ -ne $null } | Select-Object -Unique

if ($allVersions.Count -eq 1) {
    Write-Host "All nodes have matching SQL versions!" -ForegroundColor Green
    Write-Host "  Version: $($allVersions[0])" -ForegroundColor White
} elseif ($allVersions.Count -gt 1) {
    Write-Host "VERSION MISMATCH DETECTED!" -ForegroundColor Red
    Write-Host ""
    foreach ($node in $versions.Keys) {
        Write-Host "  $node : $($versions[$node])" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "CRITICAL: Always On requires identical SQL versions!" -ForegroundColor Red
    Write-Host "Install CU on all nodes to match versions." -ForegroundColor Yellow
} else {
    Write-Host "Cannot determine version compatibility" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "To update SQL Server:" -ForegroundColor Cyan
Write-Host "  .\install\04a-InstallSQLCU.ps1" -ForegroundColor White
Write-Host ""
Write-Host "Documentation:" -ForegroundColor Cyan
Write-Host "  .\docs\SQL-CU-INSTALLATION.md" -ForegroundColor White
