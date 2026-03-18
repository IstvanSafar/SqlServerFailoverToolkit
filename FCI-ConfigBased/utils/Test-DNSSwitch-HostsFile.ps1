<#
.SYNOPSIS
    Simulates DNS switch for testing linked server connectivity before cutover.

.DESCRIPTION
    This script modifies the Windows hosts file to simulate DNS A-record switch
    for testing purposes. It redirects the old FCI name (OLDSQLFCI) to the new
    FCI IP address, allowing you to test connectivity BEFORE production cutover.

    **SAFETY:**
    - Creates backup of original hosts file
    - Provides rollback functionality
    - Warns about administrator privileges required

    **USE CASE:**
    - Test linked server connectivity to new FCI before cutover
    - Validate application connections to new FCI
    - Practice cutover procedure in isolated test environment

.PARAMETER OldFCIName
    The current FCI DNS name (e.g., "OLDSQLFCI")

.PARAMETER NewFCIIP
    The new FCI IP address (e.g., "192.168.1.14")

.PARAMETER Action
    Action to perform:
    - "Add" - Add hosts file entry (simulate DNS switch)
    - "Remove" - Remove hosts file entry (rollback)
    - "Show" - Show current hosts file content

.EXAMPLE
    .\Test-DNSSwitch-HostsFile.ps1 -OldFCIName "OLDSQLFCI" -NewFCIIP "192.168.1.14" -Action Add
    # Simulate DNS switch: OLDSQLFCI → 192.168.1.14

.EXAMPLE
    .\Test-DNSSwitch-HostsFile.ps1 -OldFCIName "OLDSQLFCI" -Action Remove
    # Rollback: Remove hosts file override

.EXAMPLE
    .\Test-DNSSwitch-HostsFile.ps1 -Action Show
    # Show current hosts file content

.NOTES
    Author: Istvan Safar
    Date: 2026-01-07
    Purpose: FCI cutover testing

    **IMPORTANT:**
    - Requires Administrator privileges
    - Only affects LOCAL machine DNS resolution
    - Does NOT affect network DNS or other machines
    - Always test in isolated environment first!

    **HOSTS FILE LOCATION:**
    C:\Windows\System32\drivers\etc\hosts
#>

[CmdletBinding()]
param(
    [string]$OldFCIName,

    [string]$NewFCIIP,

    [Parameter(Mandatory)]
    [ValidateSet("Add", "Remove", "Show")]
    [string]$Action
)

$ErrorActionPreference = "Stop"

# Hosts file path
$hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
$hostsBackup = "$env:SystemRoot\System32\drivers\etc\hosts.backup_$(Get-Date -Format 'yyyyMMdd_HHmmss')"

Write-Host "`n===========================================" -ForegroundColor Cyan
Write-Host "  DNS SWITCH SIMULATION (HOSTS FILE)" -ForegroundColor Cyan
Write-Host "===========================================" -ForegroundColor Cyan
Write-Host ""

# Check administrator privileges
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "[ERROR] Administrator privileges required!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Please run PowerShell as Administrator:" -ForegroundColor Yellow
    Write-Host "  1. Right-click PowerShell" -ForegroundColor White
    Write-Host "  2. Select 'Run as Administrator'" -ForegroundColor White
    Write-Host "  3. Re-run this script" -ForegroundColor White
    Write-Host ""
    exit 1
}

# ============================================================================
# ACTION: Show hosts file
# ============================================================================
if ($Action -eq "Show") {
    Write-Host "[INFO] Current hosts file content:" -ForegroundColor Cyan
    Write-Host ""
    Get-Content $hostsFile | Write-Host
    Write-Host ""
    exit 0
}

# ============================================================================
# ACTION: Add hosts file entry
# ============================================================================
if ($Action -eq "Add") {
    if (-not $OldFCIName -or -not $NewFCIIP) {
        Write-Host "[ERROR] -OldFCIName and -NewFCIIP parameters required for Add action!" -ForegroundColor Red
        exit 1
    }

    Write-Host "[INFO] Simulating DNS switch:" -ForegroundColor Cyan
    Write-Host "  Old FCI Name: $OldFCIName" -ForegroundColor White
    Write-Host "  New FCI IP: $NewFCIIP" -ForegroundColor White
    Write-Host ""

    # Create backup
    Write-Host "[BACKUP] Creating hosts file backup: $hostsBackup" -ForegroundColor Yellow
    Copy-Item -Path $hostsFile -Destination $hostsBackup -Force
    Write-Host "[OK] Backup created" -ForegroundColor Green
    Write-Host ""

    # Check if entry already exists
    $hostsContent = Get-Content $hostsFile
    $existingEntry = $hostsContent | Where-Object { $_ -match "^\s*[\d\.]+\s+$OldFCIName\s*$" }

    if ($existingEntry) {
        Write-Host "[WARNING] Entry already exists in hosts file:" -ForegroundColor Yellow
        Write-Host "  $existingEntry" -ForegroundColor White
        Write-Host ""
        Write-Host "Do you want to replace it? (Y/N)" -ForegroundColor Yellow
        $confirm = Read-Host
        if ($confirm -ne "Y" -and $confirm -ne "y") {
            Write-Host "[CANCELLED] Operation cancelled" -ForegroundColor Yellow
            exit 0
        }

        # Remove old entry
        $hostsContent = $hostsContent | Where-Object { $_ -notmatch "^\s*[\d\.]+\s+$OldFCIName\s*$" }
    }

    # Add new entry
    $newEntry = "$NewFCIIP`t$OldFCIName`t# FCI cutover test - added $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    $hostsContent += ""
    $hostsContent += "# ===== FCI CUTOVER TEST - START ====="
    $hostsContent += $newEntry
    $hostsContent += "# ===== FCI CUTOVER TEST - END ====="

    # Write hosts file
    $hostsContent | Out-File -FilePath $hostsFile -Encoding ASCII -Force

    Write-Host "[OK] Hosts file updated successfully!" -ForegroundColor Green
    Write-Host ""
    Write-Host "[VERIFICATION] Testing DNS resolution:" -ForegroundColor Cyan

    # Clear DNS cache
    Write-Host "  Clearing DNS cache..." -ForegroundColor White
    ipconfig /flushdns | Out-Null

    # Test DNS resolution
    try {
        $resolved = [System.Net.Dns]::GetHostEntry($OldFCIName)
        Write-Host "  $OldFCIName resolves to: $($resolved.AddressList[0].IPAddressToString)" -ForegroundColor Green

        if ($resolved.AddressList[0].IPAddressToString -eq $NewFCIIP) {
            Write-Host "[SUCCESS] DNS override working correctly!" -ForegroundColor Green
        } else {
            Write-Host "[WARNING] DNS resolved to unexpected IP!" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "[ERROR] DNS resolution failed: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "[NEXT STEPS]:" -ForegroundColor Cyan
    Write-Host "  1. Test SQL Server connectivity: sqlcmd -S $OldFCIName -E" -ForegroundColor White
    Write-Host "  2. Test linked server queries from dependent servers" -ForegroundColor White
    Write-Host "  3. Test application connections" -ForegroundColor White
    Write-Host "  4. When done testing, run: .\Test-DNSSwitch-HostsFile.ps1 -OldFCIName '$OldFCIName' -Action Remove" -ForegroundColor White
    Write-Host ""
    Write-Host "[IMPORTANT]:" -ForegroundColor Yellow
    Write-Host "  - This override only affects THIS machine" -ForegroundColor White
    Write-Host "  - Other machines still resolve $OldFCIName to old IP" -ForegroundColor White
    Write-Host "  - Remember to remove override after testing!" -ForegroundColor White
    Write-Host ""
}

# ============================================================================
# ACTION: Remove hosts file entry
# ============================================================================
if ($Action -eq "Remove") {
    if (-not $OldFCIName) {
        Write-Host "[ERROR] -OldFCIName parameter required for Remove action!" -ForegroundColor Red
        exit 1
    }

    Write-Host "[INFO] Rolling back DNS override for: $OldFCIName" -ForegroundColor Cyan
    Write-Host ""

    # Create backup
    Write-Host "[BACKUP] Creating hosts file backup: $hostsBackup" -ForegroundColor Yellow
    Copy-Item -Path $hostsFile -Destination $hostsBackup -Force
    Write-Host "[OK] Backup created" -ForegroundColor Green
    Write-Host ""

    # Read hosts file
    $hostsContent = Get-Content $hostsFile

    # Check if entry exists
    $existingEntry = $hostsContent | Where-Object { $_ -match "^\s*[\d\.]+\s+$OldFCIName\s*" }

    if (-not $existingEntry) {
        Write-Host "[INFO] No entry found for $OldFCIName in hosts file" -ForegroundColor Cyan
        Write-Host ""
        exit 0
    }

    Write-Host "[FOUND] Entry to remove:" -ForegroundColor Yellow
    $existingEntry | ForEach-Object { Write-Host "  $_" -ForegroundColor White }
    Write-Host ""

    # Remove entry and test markers
    $hostsContent = $hostsContent | Where-Object {
        $_ -notmatch "^\s*[\d\.]+\s+$OldFCIName\s*" -and
        $_ -notmatch "# ===== FCI CUTOVER TEST"
    }

    # Write hosts file
    $hostsContent | Out-File -FilePath $hostsFile -Encoding ASCII -Force

    Write-Host "[OK] Hosts file entry removed!" -ForegroundColor Green
    Write-Host ""

    # Clear DNS cache
    Write-Host "[INFO] Clearing DNS cache..." -ForegroundColor Cyan
    ipconfig /flushdns | Out-Null
    Write-Host "[OK] DNS cache cleared" -ForegroundColor Green
    Write-Host ""

    Write-Host "[VERIFICATION] Testing DNS resolution:" -ForegroundColor Cyan
    try {
        $resolved = [System.Net.Dns]::GetHostEntry($OldFCIName)
        Write-Host "  $OldFCIName now resolves to: $($resolved.AddressList[0].IPAddressToString)" -ForegroundColor Green
        Write-Host "  (This should be the original/production IP)" -ForegroundColor White
    } catch {
        Write-Host "[ERROR] DNS resolution failed: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "[SUCCESS] Rollback complete!" -ForegroundColor Green
    Write-Host ""
}

exit 0
