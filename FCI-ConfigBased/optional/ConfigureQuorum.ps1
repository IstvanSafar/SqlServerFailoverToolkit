<#
.SYNOPSIS
    Configures cluster quorum for SQL Server FCI.

.DESCRIPTION
    Configures cluster quorum mode based on config.ini settings:
    - NodeAndDiskMajority (recommended for 2-node with shared storage)
    - NodeAndFileShareMajority (default from 05-CreateCluster.ps1)
    - NodeMajority (3+ nodes)
    - CloudWitness (Azure)

.EXAMPLE
    .\06-ConfigureQuorum.ps1
    # Configure quorum from config.ini

.NOTES
    Author: István Sáfár
    Date: 2025-11-01
    Prerequisites:
    - Windows Failover Cluster created (05-CreateCluster.ps1)
    - Witness resource configured (file share, disk, or cloud)
    - Run as Domain Administrator

    NOTE: 05-CreateCluster.ps1 already sets up File Share Witness.
          Only run this script if you want to change quorum type!
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Cluster Quorum Configuration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read config - automatic hierarchical merge (root + local)
$config = Get-Config

$clusterName = Get-ConfigValue -Config $config -Section "Cluster" -Key "ClusterName"
$quorumType = Get-ConfigValue -Config $config -Section "Quorum" -Key "QuorumType"

Write-Host "[INFO] Cluster: $clusterName" -ForegroundColor Cyan
Write-Host "[INFO] Quorum Type: $quorumType" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Check Current Quorum Configuration
# ============================================================================
Write-Host "`n[STEP 1] Check Current Quorum" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $currentQuorum = Get-ClusterQuorum -Cluster $clusterName -ErrorAction Stop

    Write-Host "[INFO] Current quorum configuration:" -ForegroundColor Cyan
    Write-Host "  Cluster: $($currentQuorum.Cluster)" -ForegroundColor White
    Write-Host "  Quorum Resource: $($currentQuorum.QuorumResource)" -ForegroundColor White
    Write-Host "  Quorum Type: $($currentQuorum.QuorumType)" -ForegroundColor White
    Write-Host ""

} catch {
    Write-Host "[ERROR] Cannot get cluster quorum: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 2: Configure Quorum Based on Type
# ============================================================================
Write-Host "`n[STEP 2] Configure Quorum" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

switch ($quorumType) {
    "NodeAndDiskMajority" {
        Write-Host "[INFO] Configuring Node and Disk Majority quorum..." -ForegroundColor Cyan
        Write-Host "[INFO] This is recommended for 2-node clusters with shared storage" -ForegroundColor Cyan
        Write-Host ""

        try {
            # Get available cluster disks
            $clusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

            if ($clusterDisks.Count -eq 0) {
                Write-Host "[ERROR] No cluster disks available for witness!" -ForegroundColor Red
                Write-Host "[INFO] Add a disk to cluster first" -ForegroundColor Yellow
                exit 1
            }

            Write-Host "[INFO] Available cluster disks:" -ForegroundColor Cyan
            $clusterDisks | Format-Table Name, State, OwnerNode -AutoSize

            # Use first available disk as witness
            $witnessDisk = $clusterDisks[0]
            Write-Host ""
            Write-Host "[INFO] Using disk as witness: $($witnessDisk.Name)" -ForegroundColor Cyan

            # Configure quorum
            Set-ClusterQuorum -Cluster $clusterName -NodeAndDiskMajority $witnessDisk.Name -ErrorAction Stop

            Write-Host "[OK] Quorum configured: Node and Disk Majority" -ForegroundColor Green

        } catch {
            Write-Host "[ERROR] Failed to configure quorum: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    "NodeAndFileShareMajority" {
        $witnessShare = Get-ConfigValue -Config $config -Section "Quorum" -Key "WitnessShare"

        Write-Host "[INFO] Configuring Node and File Share Majority quorum..." -ForegroundColor Cyan
        Write-Host "[INFO] Witness share: $witnessShare" -ForegroundColor Cyan
        Write-Host ""

        if (-not $witnessShare) {
            Write-Host "[ERROR] WitnessShare not specified in config.ini!" -ForegroundColor Red
            exit 1
        }

        # Verify share accessibility
        if (Test-Path $witnessShare) {
            Write-Host "[OK] Witness share is accessible" -ForegroundColor Green
        } else {
            Write-Host "[ERROR] Cannot access witness share: $witnessShare" -ForegroundColor Red
            exit 1
        }

        try {
            Set-ClusterQuorum -Cluster $clusterName -NodeAndFileShareMajority $witnessShare -ErrorAction Stop
            Write-Host "[OK] Quorum configured: Node and File Share Majority" -ForegroundColor Green

        } catch {
            Write-Host "[ERROR] Failed to configure quorum: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    "NodeMajority" {
        Write-Host "[INFO] Configuring Node Majority quorum..." -ForegroundColor Cyan
        Write-Host "[WARNING] Not recommended for 2-node clusters!" -ForegroundColor Yellow
        Write-Host "[INFO] Use only for clusters with 3+ nodes" -ForegroundColor Cyan
        Write-Host ""

        try {
            Set-ClusterQuorum -Cluster $clusterName -NodeMajority -ErrorAction Stop
            Write-Host "[OK] Quorum configured: Node Majority" -ForegroundColor Green

        } catch {
            Write-Host "[ERROR] Failed to configure quorum: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    "CloudWitness" {
        $accountName = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessAccountName"
        $accountKey = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessKey"

        Write-Host "[INFO] Configuring Cloud Witness (Azure) quorum..." -ForegroundColor Cyan
        Write-Host "[INFO] Storage account: $accountName" -ForegroundColor Cyan
        Write-Host ""

        if (-not $accountName -or -not $accountKey) {
            Write-Host "[ERROR] CloudWitnessAccountName or CloudWitnessKey not specified in config.ini!" -ForegroundColor Red
            exit 1
        }

        try {
            Set-ClusterQuorum -Cluster $clusterName -CloudWitness -AccountName $accountName -AccessKey $accountKey -ErrorAction Stop
            Write-Host "[OK] Quorum configured: Cloud Witness" -ForegroundColor Green

        } catch {
            Write-Host "[ERROR] Failed to configure quorum: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
    }

    default {
        Write-Host "[ERROR] Unknown quorum type: $quorumType" -ForegroundColor Red
        Write-Host "[INFO] Valid options: NodeAndDiskMajority, NodeAndFileShareMajority, NodeMajority, CloudWitness" -ForegroundColor Yellow
        exit 1
    }
}

# ============================================================================
# STEP 3: Verify Quorum Configuration
# ============================================================================
Write-Host "`n[STEP 3] Verify Quorum Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $finalQuorum = Get-ClusterQuorum -Cluster $clusterName -ErrorAction Stop

    Write-Host "[INFO] Quorum configuration:" -ForegroundColor Green
    Write-Host "  Cluster: $($finalQuorum.Cluster)" -ForegroundColor White
    Write-Host "  Quorum Resource: $($finalQuorum.QuorumResource)" -ForegroundColor White
    Write-Host "  Quorum Type: $($finalQuorum.QuorumType)" -ForegroundColor White
    Write-Host ""

} catch {
    Write-Host "[WARNING] Cannot verify quorum: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ============================================================================
# Summary and Next Steps
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Quorum Configuration Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[QUORUM INFO]:" -ForegroundColor Green
Write-Host "  Type: $quorumType" -ForegroundColor White
Write-Host ""
Write-Host "[WHY QUORUM MATTERS]:" -ForegroundColor Cyan
Write-Host "  - Prevents 'split-brain' scenarios" -ForegroundColor White
Write-Host "  - Ensures cluster stays online with majority of votes" -ForegroundColor White
Write-Host "  - For 2-node clusters: witness provides tie-breaker vote" -ForegroundColor White
Write-Host ""
Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Verify in Failover Cluster Manager or: Get-ClusterQuorum" -ForegroundColor White
Write-Host "  2. Add shared disks to cluster (D:, L:)" -ForegroundColor White
Write-Host "  3. Install SQL Server FCI:" -ForegroundColor White
Write-Host "     .\install\07-InstallFCI.ps1 -Phase CreateFCI (on SQLNODE1)" -ForegroundColor Gray
Write-Host "     .\install\07-InstallFCI.ps1 -Phase AddNode (on SQLNODE2)" -ForegroundColor Gray
Write-Host "  4. Test failover: Move-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
Write-Host ""
