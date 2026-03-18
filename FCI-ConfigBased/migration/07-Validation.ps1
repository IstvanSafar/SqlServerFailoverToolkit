<#
.SYNOPSIS
    Post-migration validation for FCI migration.

.DESCRIPTION
    Validates successful migration from source FCI to target FCI:
    - Database online and accessible
    - No orphaned users
    - SQL Agent jobs present
    - Linked servers configured
    - SSIS packages available
    - Sample table row counts match
    - FCI cluster health (nodes, resources, quorum)

.PARAMETER SourceFCI
    Source FCI name (for comparison). Auto-detects from config.

.PARAMETER TargetFCI
    Target FCI name. Auto-detects from config.

.PARAMETER ValidateTables
    Comma-separated list of tables to validate row counts.

.EXAMPLE
    .\07-Validation.ps1
    # Run all validations

.EXAMPLE
    .\07-Validation.ps1 -ValidateTables "orders,customers,products"
    # Validate specific tables

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
#>

[CmdletBinding()]
param(
    [string]$SourceFCI = $null,
    [string]$TargetFCI = $null,
    [string]$ValidateTables = $null
)

# Import config helper
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force

Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host "  FCI Migration Validation" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""

# Read config
# Read migration config (hierarchical merge: root + migration overrides)
$config = Get-Config

if (-not $SourceFCI) {
    $SourceFCI = Get-ConfigValue -Config $config -Section "Source" -Key "FCIName"
}
if (-not $TargetFCI) {
    $TargetFCI = Get-ConfigValue -Config $config -Section "Target" -Key "FCIName"
}

$sourceInstance = Get-ConfigValue -Config $config -Section "Source" -Key "InstanceName"
$sourceSQLServer = if ($sourceInstance -eq "MSSQLSERVER") { $SourceFCI } else { "$SourceFCI\$sourceInstance" }

$targetInstance = Get-ConfigValue -Config $config -Section "Target" -Key "InstanceName"
$targetSQLServer = if ($targetInstance -eq "MSSQLSERVER") { $TargetFCI } else { "$TargetFCI\$targetInstance" }

$databaseName = Get-ConfigValue -Config $config -Section "Source" -Key "DatabaseName"

if (-not $ValidateTables) {
    $ValidateTables = Get-ConfigValue -Config $config -Section "Validation" -Key "ValidateTables" -Default ""
}

Write-Host "[INFO] Source FCI: $sourceSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Target FCI: $targetSQLServer" -ForegroundColor Cyan
Write-Host "[INFO] Database:   $databaseName" -ForegroundColor Cyan
Write-Host ""

$validationResults = @()

# 1. Database Online
Write-Host "[CHECK] Database state..." -ForegroundColor Yellow
try {
    $dbState = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT state_desc FROM sys.databases WHERE name = '$databaseName'"
    if ($dbState.state_desc -eq 'ONLINE') {
        Write-Host "[OK] Database is ONLINE" -ForegroundColor Green
        $validationResults += "✓ Database Online"
    } else {
        Write-Host "[ERROR] Database state: $($dbState.state_desc)" -ForegroundColor Red
        $validationResults += "✗ Database NOT Online"
    }
} catch {
    Write-Host "[ERROR] Cannot check database state" -ForegroundColor Red
    $validationResults += "✗ Database Check Failed"
}

# 2. Orphaned Users
Write-Host "[CHECK] Orphaned users..." -ForegroundColor Yellow
try {
    $orphans = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Database $databaseName -Query @"
SELECT COUNT(*) AS OrphanCount FROM sys.database_principals dp
LEFT JOIN sys.server_principals sp ON dp.sid = sp.sid
WHERE dp.type IN ('S', 'U') AND sp.sid IS NULL
  AND dp.name NOT IN ('dbo', 'guest', 'INFORMATION_SCHEMA', 'sys')
"@
    if ($orphans.OrphanCount -eq 0) {
        Write-Host "[OK] No orphaned users" -ForegroundColor Green
        $validationResults += "✓ No Orphaned Users"
    } else {
        Write-Host "[WARNING] Found $($orphans.OrphanCount) orphaned users" -ForegroundColor Yellow
        $validationResults += "⚠ $($orphans.OrphanCount) Orphaned Users"
    }
} catch {
    Write-Host "[ERROR] Cannot check orphaned users" -ForegroundColor Red
}

# 3. SQL Agent Jobs
Write-Host "[CHECK] SQL Agent jobs..." -ForegroundColor Yellow
try {
    $jobCount = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT COUNT(*) AS JobCount FROM msdb.dbo.sysjobs WHERE enabled = 1"
    Write-Host "[INFO] Active jobs: $($jobCount.JobCount)" -ForegroundColor Cyan
    $validationResults += "✓ $($jobCount.JobCount) SQL Agent Jobs"
} catch {
    Write-Host "[WARNING] Cannot check SQL Agent jobs" -ForegroundColor Yellow
}

# 4. Linked Servers
Write-Host "[CHECK] Linked servers..." -ForegroundColor Yellow
try {
    $linkedCount = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT COUNT(*) AS LinkedCount FROM sys.servers WHERE is_linked = 1"
    Write-Host "[INFO] Linked servers: $($linkedCount.LinkedCount)" -ForegroundColor Cyan
    $validationResults += "✓ $($linkedCount.LinkedCount) Linked Servers"
} catch {
    Write-Host "[WARNING] Cannot check linked servers" -ForegroundColor Yellow
}

# 5. SSISDB
Write-Host "[CHECK] SSISDB catalog..." -ForegroundColor Yellow
try {
    $ssisdb = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT DB_ID('SSISDB') AS DatabaseID"
    if ($ssisdb.DatabaseID) {
        $ssisPackages = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Query "SELECT COUNT(*) AS PackageCount FROM SSISDB.catalog.packages"
        Write-Host "[OK] SSISDB catalog found ($($ssisPackages.PackageCount) packages)" -ForegroundColor Green
        $validationResults += "✓ SSISDB ($($ssisPackages.PackageCount) packages)"
    } else {
        Write-Host "[INFO] SSISDB catalog not found" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[INFO] SSISDB not available" -ForegroundColor Cyan
}

# 6. Row Count Validation
if ($ValidateTables) {
    Write-Host "`n[CHECK] Table row count validation..." -ForegroundColor Yellow
    $tables = $ValidateTables -split ','
    foreach ($table in $tables) {
        $table = $table.Trim()
        try {
            $sourceCount = Invoke-Sqlcmd -ServerInstance $sourceSQLServer -Database $databaseName -Query "SELECT COUNT_BIG(*) AS RowCount FROM [$table]"
            $targetCount = Invoke-Sqlcmd -ServerInstance $targetSQLServer -Database $databaseName -Query "SELECT COUNT_BIG(*) AS RowCount FROM [$table]"

            if ($sourceCount.RowCount -eq $targetCount.RowCount) {
                Write-Host "[OK] $table : $($targetCount.RowCount) rows (match)" -ForegroundColor Green
                $validationResults += "✓ $table : $($targetCount.RowCount) rows"
            } else {
                Write-Host "[ERROR] $table : Source=$($sourceCount.RowCount), Target=$($targetCount.RowCount) (MISMATCH!)" -ForegroundColor Red
                $validationResults += "✗ $table : Row count mismatch"
            }
        } catch {
            Write-Host "[WARNING] Cannot validate table: $table" -ForegroundColor Yellow
        }
    }
}

# 7. FCI Cluster Health (target FCI only)
Write-Host "`n[CHECK] FCI Cluster Health..." -ForegroundColor Yellow
try {
    Import-Module FailoverClusters -ErrorAction Stop

    # Cluster Status
    $cluster = Get-Cluster -ErrorAction Stop
    $clusterStatus = $cluster.State
    Write-Host "  Cluster: $($cluster.Name) - $clusterStatus" -ForegroundColor $(if($clusterStatus -eq "Up"){"Green"}else{"Red"})

    if ($clusterStatus -eq "Up") {
        $validationResults += "✓ Cluster: $clusterStatus"
    } else {
        $validationResults += "✗ Cluster: $clusterStatus (NOT UP!)"
    }

    # Cluster Nodes
    $clusterNodes = Get-ClusterNode -ErrorAction Stop
    $upNodes = 0
    foreach ($node in $clusterNodes) {
        $nodeStatus = $node.State
        Write-Host "    Node $($node.Name): $nodeStatus" -ForegroundColor $(if($nodeStatus -eq "Up"){"Green"}else{"Red"})
        if ($nodeStatus -eq "Up") { $upNodes++ }
    }
    $validationResults += "✓ Cluster Nodes: $upNodes/$($clusterNodes.Count) UP"

    # FCI Resources (SQL Server, Network Name, IP, Disks)
    $fciResources = Get-ClusterResource -ErrorAction Stop | Where-Object {
        $_.ResourceType -eq 'SQL Server' -or
        $_.ResourceType -eq 'SQL Server Network Name' -or
        $_.ResourceType -eq 'SQL Server IP Address' -or
        $_.ResourceType -eq 'Physical Disk'
    }

    if ($fciResources) {
        $onlineResources = 0
        foreach ($resource in $fciResources) {
            $resState = $resource.State
            Write-Host "    Resource $($resource.Name): $resState" -ForegroundColor $(if($resState -eq "Online"){"Green"}else{"Red"})
            if ($resState -eq "Online") { $onlineResources++ }
        }
        $validationResults += "✓ FCI Resources: $onlineResources/$($fciResources.Count) Online"
    } else {
        Write-Host "  [WARNING] No FCI resources found" -ForegroundColor Yellow
        $validationResults += "⚠ FCI Resources: Not found"
    }

    # Quorum Status
    $quorum = Get-ClusterQuorum -ErrorAction Stop
    Write-Host "    Quorum Type: $($quorum.QuorumType)" -ForegroundColor White
    $validationResults += "✓ Quorum: $($quorum.QuorumType)"

} catch {
    Write-Host "  [ERROR] Cannot access cluster information: $_" -ForegroundColor Red
    $validationResults += "✗ FCI Cluster Health: ERROR"
}

# Summary
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host " Validation Summary" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan
Write-Host ""
foreach ($result in $validationResults) {
    Write-Host "  $result" -ForegroundColor White
}
Write-Host ""
Write-Host "[INFO] Validation complete!" -ForegroundColor Green
Write-Host ""
