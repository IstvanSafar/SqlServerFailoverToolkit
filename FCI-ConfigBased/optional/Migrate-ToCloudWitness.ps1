<#
.SYNOPSIS
    Migrates cluster quorum from File Share or Disk Witness to Azure Cloud Witness.

.DESCRIPTION
    This script handles two scenarios:
    1. BEFORE cluster creation: Updates config.ini only
    2. AFTER cluster creation: Switches active cluster to Cloud Witness

.PARAMETER Scenario
    Migration scenario:
    - BeforeCluster: Cluster not created yet (config.ini update only)
    - AfterCluster: Cluster already exists (live migration)

.EXAMPLE
    .\Migrate-ToCloudWitness.ps1 -Scenario BeforeCluster
    # Updates config.ini before cluster creation

.EXAMPLE
    .\Migrate-ToCloudWitness.ps1 -Scenario AfterCluster
    # Migrates existing cluster to Cloud Witness

.NOTES
    Author: István Sáfár
    Date: 2026-01-05
    Prerequisites:
    - Azure Cloud Witness storage account created
    - Access key available
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("BeforeCluster", "AfterCluster", "Auto")]
    [string]$Scenario = "Auto"
)

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Migrate to Azure Cloud Witness" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 0: Detect Scenario (if Auto)
# ============================================================================
if ($Scenario -eq "Auto") {
    Write-Host "[STEP 0] Detecting scenario..." -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    try {
        Import-Module FailoverClusters -ErrorAction SilentlyContinue
        $cluster = Get-Cluster -ErrorAction SilentlyContinue

        if ($cluster) {
            Write-Host "[INFO] Cluster detected: $($cluster.Name)" -ForegroundColor Cyan
            $Scenario = "AfterCluster"
        } else {
            Write-Host "[INFO] No cluster found" -ForegroundColor Cyan
            $Scenario = "BeforeCluster"
        }
    } catch {
        Write-Host "[INFO] Failover Clustering not available" -ForegroundColor Cyan
        $Scenario = "BeforeCluster"
    }

    Write-Host "[INFO] Detected scenario: $Scenario" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 1: Verify Azure Cloud Witness Configuration
# ============================================================================
Write-Host "`n[STEP 1] Verify Azure Cloud Witness Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$config = Get-Config
$accountName = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessAccountName"
$accountKey = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessKey"

if (-not $accountName) {
    Write-Host "[ERROR] CloudWitnessAccountName not configured in config.ini!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION REQUIRED]:" -ForegroundColor Yellow
    Write-Host "  1. Create Azure Storage Account:" -ForegroundColor White
    Write-Host "     .\Setup-AzureCloudWitness.ps1" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  2. Update config.ini [Quorum] section:" -ForegroundColor White
    Write-Host "     QuorumType=CloudWitness" -ForegroundColor Gray
    Write-Host "     CloudWitnessAccountName=your-storage-account" -ForegroundColor Gray
    Write-Host "     CloudWitnessKey=<your-access-key>" -ForegroundColor Gray
    Write-Host ""
    exit 1
}

if (-not $accountKey) {
    Write-Host "[ERROR] CloudWitnessKey not configured in config.ini!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION REQUIRED]:" -ForegroundColor Yellow
    Write-Host "  Get access key from Azure Portal:" -ForegroundColor White
    Write-Host "  Storage Account → Access Keys → key1 → Copy" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  Add to config.ini:" -ForegroundColor White
    Write-Host "  CloudWitnessKey=<your-access-key>" -ForegroundColor Gray
    Write-Host ""
    exit 1
}

Write-Host "[OK] Cloud Witness configuration found" -ForegroundColor Green
Write-Host "  Storage Account: $accountName" -ForegroundColor White
Write-Host "  Access Key: $($accountKey.Substring(0, 10))..." -ForegroundColor White
Write-Host ""

# Test connectivity
$endpoint = "$accountName.blob.core.windows.net"
Write-Host "[INFO] Testing connectivity to $endpoint..." -ForegroundColor Cyan

try {
    $testConn = Test-NetConnection -ComputerName $endpoint -Port 443 -WarningAction SilentlyContinue
    if ($testConn.TcpTestSucceeded) {
        Write-Host "[OK] Connectivity to Azure storage successful" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Cannot connect to Azure storage endpoint" -ForegroundColor Yellow
        Write-Host "[INFO] Ensure port 443 (HTTPS) is allowed outbound" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[WARNING] Connectivity test failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# SCENARIO EXECUTION
# ============================================================================

if ($Scenario -eq "BeforeCluster") {
    # ========================================================================
    # SCENARIO A: Before Cluster Creation (Config Update Only)
    # ========================================================================
    Write-Host "`n[SCENARIO A] Before Cluster Creation" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Current config.ini quorum setting:" -ForegroundColor Cyan
    $currentQuorumType = Get-ConfigValue -Config $config -Section "Quorum" -Key "QuorumType"
    Write-Host "  QuorumType: $currentQuorumType" -ForegroundColor White
    Write-Host ""

    if ($currentQuorumType -eq "CloudWitness") {
        Write-Host "[OK] QuorumType is already set to CloudWitness!" -ForegroundColor Green
        Write-Host "[INFO] No changes needed - ready for cluster creation" -ForegroundColor Cyan
    } else {
        Write-Host "[ACTION REQUIRED] Update config.ini:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  1. Open config.ini in editor:" -ForegroundColor White
        Write-Host "     notepad $RootDir\config.ini" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  2. Find [Quorum] section and update:" -ForegroundColor White
        Write-Host ""
        Write-Host "     # Comment out current configuration:" -ForegroundColor Gray
        Write-Host "     # QuorumType=$currentQuorumType" -ForegroundColor Gray
        if ($currentQuorumType -eq "NodeAndFileShareMajority") {
            $witnessShare = Get-ConfigValue -Config $config -Section "Quorum" -Key "WitnessShare"
            Write-Host "     # WitnessShare=$witnessShare" -ForegroundColor Gray
        }
        Write-Host ""
        Write-Host "     # Add Cloud Witness configuration:" -ForegroundColor Gray
        Write-Host "     QuorumType=CloudWitness" -ForegroundColor Green
        Write-Host "     CloudWitnessAccountName=$accountName" -ForegroundColor Green
        Write-Host "     CloudWitnessKey=$($accountKey.Substring(0,10))..." -ForegroundColor Green
        Write-Host ""
        Write-Host "  3. Save config.ini" -ForegroundColor White
        Write-Host ""
    }

    Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
    Write-Host "  1. Create Windows Failover Cluster:" -ForegroundColor White
    Write-Host "     .\install\05-CreateCluster.ps1" -ForegroundColor Cyan
    Write-Host "     (Cloud Witness will be configured automatically)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  2. Verify quorum:" -ForegroundColor White
    Write-Host "     Get-ClusterQuorum" -ForegroundColor Cyan
    Write-Host ""

} elseif ($Scenario -eq "AfterCluster") {
    # ========================================================================
    # SCENARIO B: After Cluster Creation (Live Migration)
    # ========================================================================
    Write-Host "`n[SCENARIO B] After Cluster Creation (Live Migration)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    # Get cluster info
    try {
        Import-Module FailoverClusters -ErrorAction Stop
        $cluster = Get-Cluster -ErrorAction Stop
        $clusterName = $cluster.Name
        $quorum = Get-ClusterQuorum -Cluster $clusterName -ErrorAction Stop

        Write-Host "[INFO] Current cluster configuration:" -ForegroundColor Cyan
        Write-Host "  Cluster Name: $clusterName" -ForegroundColor White
        Write-Host "  Quorum Resource: $($quorum.QuorumResource)" -ForegroundColor White
        Write-Host "  Quorum Type: $($quorum.QuorumType)" -ForegroundColor White
        Write-Host ""

    } catch {
        Write-Host "[ERROR] Cannot access cluster: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "[INFO] Make sure you run this script on a cluster node" -ForegroundColor Yellow
        exit 1
    }

    # Check if already Cloud Witness
    if ($quorum.QuorumResource -like "*Cloud Witness*") {
        Write-Host "[OK] Cluster is already using Cloud Witness!" -ForegroundColor Green
        Write-Host "[INFO] No migration needed" -ForegroundColor Cyan
        Write-Host ""
        exit 0
    }

    # Migrate to Cloud Witness
    Write-Host "[STEP 2] Migrate Cluster to Cloud Witness" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Switching quorum to Cloud Witness..." -ForegroundColor Yellow
    Write-Host "[INFO] This is a live operation (no downtime)" -ForegroundColor Cyan
    Write-Host ""

    try {
        Set-ClusterQuorum -Cluster $clusterName -CloudWitness -AccountName $accountName -AccessKey $accountKey -ErrorAction Stop
        Write-Host "[OK] Successfully migrated to Cloud Witness!" -ForegroundColor Green
        Write-Host ""

    } catch {
        Write-Host "[ERROR] Failed to migrate: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host ""
        Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
        Write-Host "  - Verify access key is correct" -ForegroundColor White
        Write-Host "  - Check network connectivity to Azure (port 443)" -ForegroundColor White
        Write-Host "  - Ensure storage account exists" -ForegroundColor White
        Write-Host ""
        exit 1
    }

    # Verify migration
    Write-Host "[STEP 3] Verify Migration" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    $newQuorum = Get-ClusterQuorum -Cluster $clusterName -ErrorAction Stop

    Write-Host "[INFO] New quorum configuration:" -ForegroundColor Green
    Write-Host "  Cluster: $($newQuorum.Cluster)" -ForegroundColor White
    Write-Host "  Quorum Resource: $($newQuorum.QuorumResource)" -ForegroundColor White
    Write-Host "  Quorum Type: $($newQuorum.QuorumType)" -ForegroundColor White
    Write-Host ""

    if ($newQuorum.QuorumResource -like "*Cloud Witness*") {
        Write-Host "[OK] Migration successful!" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] Quorum resource does not show Cloud Witness" -ForegroundColor Yellow
        Write-Host "[INFO] Run: Get-ClusterQuorum to verify manually" -ForegroundColor Cyan
    }

    Write-Host ""
    Write-Host "[OPTIONAL] Cleanup Old Witness Resources" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""

    if ($quorum.QuorumResource -like "*File Share*") {
        Write-Host "[INFO] Old witness was: File Share Witness" -ForegroundColor Cyan
        Write-Host "[INFO] You can optionally delete the file share:" -ForegroundColor White
        $witnessShare = Get-ConfigValue -Config $config -Section "Quorum" -Key "WitnessShare"
        Write-Host "  $witnessShare" -ForegroundColor Gray
        Write-Host ""
        Write-Host "  To remove (on DC):" -ForegroundColor White
        Write-Host "  Remove-SmbShare -Name 'SQLCLUSTER01-Witness' -Force" -ForegroundColor Gray
        Write-Host ""
    } elseif ($quorum.QuorumResource -like "*Disk*" -or $quorum.QuorumResource -like "*Physical Disk*") {
        Write-Host "[INFO] Old witness was: Disk Witness" -ForegroundColor Cyan
        Write-Host "[INFO] To remove the disk witness from cluster:" -ForegroundColor White
        Write-Host "  See: .\Remove-QuorumDisk.ps1" -ForegroundColor Cyan
        Write-Host ""
    }
}

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Migration Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CLOUD WITNESS]:" -ForegroundColor Green
Write-Host "  Storage Account: $accountName" -ForegroundColor White
Write-Host "  Endpoint: $accountName.blob.core.windows.net" -ForegroundColor White
Write-Host ""

if ($Scenario -eq "AfterCluster") {
    Write-Host "[CLUSTER]:" -ForegroundColor Green
    Write-Host "  Name: $clusterName" -ForegroundColor White
    Write-Host "  Quorum: Cloud Witness" -ForegroundColor White
    Write-Host ""
}

Write-Host "[VERIFICATION]:" -ForegroundColor Cyan
Write-Host "  Get-ClusterQuorum" -ForegroundColor White
Write-Host "  Get-ClusterResource 'Cloud Witness'" -ForegroundColor White
Write-Host ""

Write-Host "[DOCUMENTATION]:" -ForegroundColor Cyan
Write-Host "  See: docs\AZURE-CLOUD-WITNESS-GUIDE.md" -ForegroundColor White
Write-Host ""
