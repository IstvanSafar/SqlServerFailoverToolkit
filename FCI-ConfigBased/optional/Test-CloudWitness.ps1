<#
.SYNOPSIS
    Tests Azure Cloud Witness connectivity and configuration.

.DESCRIPTION
    This script verifies:
    1. Cloud Witness configuration in config.ini
    2. Network connectivity to Azure storage endpoint
    3. Cluster quorum status (if cluster exists)
    4. Azure storage account accessibility

.EXAMPLE
    .\Test-CloudWitness.ps1
    # Run all tests

.NOTES
    Author: István Sáfár
    Date: 2026-01-05
    Prerequisites:
    - config.ini configured with CloudWitness settings
    - Internet connectivity to Azure
#>

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Azure Cloud Witness Test & Verification" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# TEST 1: Check config.ini Configuration
# ============================================================================
Write-Host "`n[TEST 1] Check config.ini Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$config = Get-Config
$quorumType = Get-ConfigValue -Config $config -Section "Quorum" -Key "QuorumType"
$accountName = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessAccountName"
$accountKey = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessKey"

Write-Host "  Quorum Type: $quorumType" -ForegroundColor White

if ($quorumType -eq "CloudWitness") {
    Write-Host "  [OK] QuorumType is set to CloudWitness" -ForegroundColor Green
} else {
    Write-Host "  [WARNING] QuorumType is NOT set to CloudWitness!" -ForegroundColor Yellow
    Write-Host "  [INFO] Current value: $quorumType" -ForegroundColor Cyan
    Write-Host "  [INFO] To use Cloud Witness, set QuorumType=CloudWitness in config.ini" -ForegroundColor Cyan
}

Write-Host ""

if ($accountName) {
    Write-Host "  [OK] CloudWitnessAccountName is configured: $accountName" -ForegroundColor Green
} else {
    Write-Host "  [ERROR] CloudWitnessAccountName is NOT configured!" -ForegroundColor Red
    Write-Host "  [INFO] Add CloudWitnessAccountName=<your-storage-account> to [Quorum] section" -ForegroundColor Yellow
}

if ($accountKey) {
    $keyPreview = $accountKey.Substring(0, [Math]::Min(10, $accountKey.Length)) + "..."
    Write-Host "  [OK] CloudWitnessKey is configured: $keyPreview" -ForegroundColor Green
} else {
    Write-Host "  [ERROR] CloudWitnessKey is NOT configured!" -ForegroundColor Red
    Write-Host "  [INFO] Add CloudWitnessKey=<your-access-key> to [Quorum] section" -ForegroundColor Yellow
}

Write-Host ""

# Stop if config is incomplete
if (-not $accountName -or -not $accountKey) {
    Write-Host "[ERROR] Cloud Witness configuration is incomplete!" -ForegroundColor Red
    Write-Host "[INFO] Run .\Setup-AzureCloudWitness.ps1 to configure" -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

# ============================================================================
# TEST 2: Test Network Connectivity to Azure Storage
# ============================================================================
Write-Host "`n[TEST 2] Test Network Connectivity to Azure Storage" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$storageEndpoint = "$accountName.blob.core.windows.net"

Write-Host "  Testing connectivity to: $storageEndpoint" -ForegroundColor White
Write-Host ""

try {
    $testConnection = Test-NetConnection -ComputerName $storageEndpoint -Port 443 -WarningAction SilentlyContinue

    if ($testConnection.TcpTestSucceeded) {
        Write-Host "  [OK] TCP connectivity successful!" -ForegroundColor Green
        Write-Host "    Remote Address: $($testConnection.RemoteAddress)" -ForegroundColor White
        Write-Host "    Port: 443 (HTTPS)" -ForegroundColor White

        if ($testConnection.PingReplyDetails) {
            Write-Host "    Latency: $($testConnection.PingReplyDetails.RoundtripTime) ms" -ForegroundColor White
        }

        Write-Host ""
        Write-Host "  [INFO] Network connectivity to Azure storage is working" -ForegroundColor Cyan

    } else {
        Write-Host "  [ERROR] TCP connectivity FAILED!" -ForegroundColor Red
        Write-Host "  [INFO] Possible causes:" -ForegroundColor Yellow
        Write-Host "    - Firewall blocking outbound HTTPS (port 443)" -ForegroundColor White
        Write-Host "    - Proxy server not configured" -ForegroundColor White
        Write-Host "    - DNS resolution issues" -ForegroundColor White
        Write-Host ""
        Write-Host "  [ACTION] Check firewall rules:" -ForegroundColor Yellow
        Write-Host "    Get-NetFirewallRule -Direction Outbound | Where-Object { `$_.Enabled -eq `$true }" -ForegroundColor Gray
    }

} catch {
    Write-Host "  [ERROR] Connectivity test failed: $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ""

# ============================================================================
# TEST 3: Check Cluster Quorum Status (if cluster exists)
# ============================================================================
Write-Host "`n[TEST 3] Check Cluster Quorum Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterName = Get-ConfigValue -Config $config -Section "Cluster" -Key "ClusterName"

try {
    Import-Module FailoverClusters -ErrorAction SilentlyContinue

    if (-not (Get-Module FailoverClusters)) {
        Write-Host "  [INFO] Failover Clustering module not available" -ForegroundColor Yellow
        Write-Host "  [INFO] This test requires Windows Failover Clustering feature" -ForegroundColor Cyan
        Write-Host "  [INFO] Skipping cluster quorum check" -ForegroundColor Cyan
    } else {
        try {
            $cluster = Get-Cluster -Name $clusterName -ErrorAction Stop
            $quorum = Get-ClusterQuorum -Cluster $clusterName -ErrorAction Stop

            Write-Host "  Cluster Name: $($quorum.Cluster)" -ForegroundColor White
            Write-Host "  Quorum Type: $($quorum.QuorumType)" -ForegroundColor White
            Write-Host "  Quorum Resource: $($quorum.QuorumResource)" -ForegroundColor White
            Write-Host ""

            if ($quorum.QuorumResource -like "*Cloud Witness*") {
                Write-Host "  [OK] Cloud Witness is configured on cluster!" -ForegroundColor Green
            } else {
                Write-Host "  [WARNING] Cloud Witness is NOT configured on cluster" -ForegroundColor Yellow
                Write-Host "  [INFO] Current quorum: $($quorum.QuorumResource)" -ForegroundColor Cyan
                Write-Host "  [ACTION] Run .\ConfigureQuorum.ps1 to configure Cloud Witness" -ForegroundColor Yellow
            }

        } catch {
            Write-Host "  [INFO] Cluster not found or not accessible: $clusterName" -ForegroundColor Yellow
            Write-Host "  [INFO] This is normal if cluster hasn't been created yet" -ForegroundColor Cyan
        }
    }

} catch {
    Write-Host "  [INFO] Cannot check cluster status: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# TEST 4: Test Azure Storage Account Accessibility
# ============================================================================
Write-Host "`n[TEST 4] Test Azure Storage Account Accessibility" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Check if Az.Storage module is available
$azStorageModule = Get-Module -ListAvailable -Name Az.Storage

if (-not $azStorageModule) {
    Write-Host "  [INFO] Az.Storage module not installed" -ForegroundColor Yellow
    Write-Host "  [INFO] Skipping storage account accessibility test" -ForegroundColor Cyan
    Write-Host "  [INFO] Install with: Install-Module -Name Az.Storage" -ForegroundColor Gray
} else {
    try {
        Import-Module Az.Storage -ErrorAction Stop

        Write-Host "  [INFO] Testing storage account accessibility..." -ForegroundColor Cyan
        Write-Host ""

        # Create storage context
        $ctx = New-AzStorageContext -StorageAccountName $accountName -StorageAccountKey $accountKey -ErrorAction Stop

        # Try to list containers (Cloud Witness creates a container automatically)
        $containers = Get-AzStorageContainer -Context $ctx -ErrorAction SilentlyContinue

        Write-Host "  [OK] Storage account is accessible!" -ForegroundColor Green
        Write-Host "    Account: $accountName" -ForegroundColor White

        if ($containers) {
            Write-Host "    Containers: $($containers.Count)" -ForegroundColor White

            # Check for msft-cloud-witness container (created by Windows)
            $witnessContainer = $containers | Where-Object { $_.Name -eq 'msft-cloud-witness' }
            if ($witnessContainer) {
                Write-Host "    Cloud Witness Container: Found (msft-cloud-witness)" -ForegroundColor Green
            } else {
                Write-Host "    Cloud Witness Container: Not found (will be created automatically by Windows)" -ForegroundColor Yellow
            }
        } else {
            Write-Host "    Containers: 0 (will be created automatically by Windows)" -ForegroundColor Yellow
        }

    } catch {
        Write-Host "  [ERROR] Cannot access storage account: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "  [INFO] Possible causes:" -ForegroundColor Yellow
        Write-Host "    - Incorrect storage account name" -ForegroundColor White
        Write-Host "    - Incorrect access key" -ForegroundColor White
        Write-Host "    - Storage account does not exist" -ForegroundColor White
        Write-Host ""
        Write-Host "  [ACTION] Verify credentials in config.ini" -ForegroundColor Yellow
    }
}

Write-Host ""

# ============================================================================
# Summary
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Test Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CONFIGURATION]:" -ForegroundColor Green
Write-Host "  Storage Account: $accountName" -ForegroundColor White
Write-Host "  Endpoint: $storageEndpoint" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. If cluster doesn't exist yet:" -ForegroundColor White
Write-Host "     .\install\05-CreateCluster.ps1" -ForegroundColor Cyan
Write-Host "     (Cloud Witness will be configured automatically)" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. If cluster already exists:" -ForegroundColor White
Write-Host "     .\ConfigureQuorum.ps1" -ForegroundColor Cyan
Write-Host "     (Switch to Cloud Witness quorum)" -ForegroundColor Gray
Write-Host ""
Write-Host "  3. Verify quorum after configuration:" -ForegroundColor White
Write-Host "     Get-ClusterQuorum" -ForegroundColor Cyan
Write-Host ""

Write-Host "[DOCUMENTATION]:" -ForegroundColor Cyan
Write-Host "  See: docs\AZURE-CLOUD-WITNESS-GUIDE.md" -ForegroundColor White
Write-Host ""
