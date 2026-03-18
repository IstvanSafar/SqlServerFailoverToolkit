<#
.SYNOPSIS
    Checks if this SQL Server has linked servers pointing to a target server.

.DESCRIPTION
    This script identifies all linked servers on the current SQL Server instance
    that reference the target server (e.g., OLDSQLFCI).

    USE CASE FOR MIGRATION:
    Run this script on ALL other SQL Servers in your environment to discover
    which servers have linked server connections to the source FCI that is
    being migrated.

    After DNS cutover (OLDSQLFCI A-record → new FCI IP), these linked servers
    will automatically point to the new FCI without any configuration changes.

.PARAMETER TargetServerName
    The SQL Server name to search for in linked server configurations.
    Example: "OLDSQLFCI"

.PARAMETER ServerList
    Optional. Path to a text file containing list of SQL Server instances to check.
    One server name per line.
    If not specified, checks only the local default instance.

.EXAMPLE
    .\Check-ReverseLinkedServers.ps1 -TargetServerName "OLDSQLFCI"
    # Checks local SQL Server for linked servers pointing to OLDSQLFCI

.EXAMPLE
    .\Check-ReverseLinkedServers.ps1 -TargetServerName "OLDSQLFCI" -ServerList "C:\servers.txt"
    # Checks all SQL Servers listed in servers.txt

.EXAMPLE
    # servers.txt content:
    # FCIDB03
    # FCIDB09
    # FCIDB10
    # FCISQLDWH

.NOTES
    Author: Istvan Safar
    Date: 2026-01-07
    Purpose: FCI migration dependency discovery

    IMPORTANT: This script does NOT check application connection strings!
    You must separately inventory applications connecting to the target server.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TargetServerName,

    [string]$ServerList = $null
)

$ErrorActionPreference = "Continue"

Write-Host "`n===========================================" -ForegroundColor Cyan
Write-Host "  REVERSE LINKED SERVER CHECK" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[INFO] Searching for linked servers pointing to: $TargetServerName" -ForegroundColor Cyan
Write-Host ""

# Get list of servers to check
$serversToCheck = @()

if ($ServerList -and (Test-Path $ServerList)) {
    Write-Host "[INFO] Loading server list from: $ServerList" -ForegroundColor Cyan
    $serversToCheck = Get-Content $ServerList | Where-Object { $_ -and $_.Trim() -ne "" }
    Write-Host "[INFO] Servers to check: $($serversToCheck.Count)" -ForegroundColor Cyan
} else {
    # Check local default instance
    $serversToCheck = @($env:COMPUTERNAME)
    Write-Host "[INFO] No server list provided - checking local instance only" -ForegroundColor Yellow
}

Write-Host ""

# Results collection
$results = @()

foreach ($server in $serversToCheck) {
    Write-Host "--- Checking: $server ---" -ForegroundColor Green

    try {
        # Test connectivity
        $testQuery = "SELECT @@SERVERNAME AS ServerName"
        $testResult = Invoke-Sqlcmd -ServerInstance $server -Query $testQuery -ConnectionTimeout 5 -QueryTimeout 5 -ErrorAction Stop

        Write-Host "[OK] Connected to: $($testResult.ServerName)" -ForegroundColor Green

        # Check for linked servers pointing to target
        $linkedServerQuery = @"
SELECT
    srv.name AS LinkedServerName,
    srv.data_source AS DataSource,
    srv.provider AS Provider,
    srv.is_remote_login_enabled AS RemoteLoginEnabled,
    CASE
        WHEN srv.data_source LIKE '%$TargetServerName%' THEN 'Yes'
        WHEN srv.name LIKE '%$TargetServerName%' THEN 'Yes'
        ELSE 'No'
    END AS PointsToTarget
FROM sys.servers srv
WHERE srv.is_linked = 1
  AND (
      srv.data_source LIKE '%$TargetServerName%'
      OR srv.name LIKE '%$TargetServerName%'
  )
ORDER BY srv.name
"@

        $linkedServers = Invoke-Sqlcmd -ServerInstance $server -Query $linkedServerQuery -ErrorAction Stop

        if ($linkedServers) {
            Write-Host "[FOUND] $($linkedServers.Count) linked server(s) pointing to $TargetServerName" -ForegroundColor Yellow

            foreach ($ls in $linkedServers) {
                Write-Host "  - Linked Server: $($ls.LinkedServerName)" -ForegroundColor White
                Write-Host "    Data Source: $($ls.DataSource)" -ForegroundColor White
                Write-Host "    Provider: $($ls.Provider)" -ForegroundColor White

                # Add to results
                $results += [PSCustomObject]@{
                    SourceServer = $testResult.ServerName
                    LinkedServerName = $ls.LinkedServerName
                    DataSource = $ls.DataSource
                    Provider = $ls.Provider
                    RemoteLoginEnabled = $ls.RemoteLoginEnabled
                }
            }
        } else {
            Write-Host "[INFO] No linked servers pointing to $TargetServerName" -ForegroundColor Cyan
        }

    } catch {
        Write-Host "[ERROR] Cannot connect to $server" -ForegroundColor Red
        Write-Host "  Error: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
}

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n===========================================" -ForegroundColor Cyan
Write-Host "  SUMMARY" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Cyan
Write-Host ""

if ($results.Count -gt 0) {
    Write-Host "[DEPENDENCIES FOUND]:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "The following servers have linked servers pointing to $TargetServerName`:" -ForegroundColor Yellow
    Write-Host ""

    $results | Format-Table -AutoSize

    Write-Host ""
    Write-Host "[CUTOVER IMPACT ANALYSIS]:" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "After DNS A-record switch (OLDSQLFCI → new FCI IP):" -ForegroundColor White
    Write-Host "  - All these linked servers will AUTOMATICALLY point to new FCI" -ForegroundColor Green
    Write-Host "  - NO configuration changes needed on these servers" -ForegroundColor Green
    Write-Host "  - Test in isolated environment (hosts file) before production cutover" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[ACTION REQUIRED]:" -ForegroundColor Yellow
    Write-Host "  1. Document these dependencies" -ForegroundColor White
    Write-Host "  2. Plan testing in Test Cutover LAB (isolated DNS)" -ForegroundColor White
    Write-Host "  3. Notify owners of dependent servers about cutover window" -ForegroundColor White
    Write-Host "  4. Test connectivity from these servers after cutover" -ForegroundColor White
    Write-Host ""

    # Export results
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $reportFile = "ReverseLinkedServerCheck_$timestamp.csv"
    $results | Export-Csv -Path $reportFile -NoTypeInformation -Encoding UTF8
    Write-Host "[OK] Results exported to: $reportFile" -ForegroundColor Green

} else {
    Write-Host "[OK] No dependencies found!" -ForegroundColor Green
    Write-Host "No other SQL Servers have linked servers pointing to $TargetServerName" -ForegroundColor Green
}

Write-Host ""

exit 0
