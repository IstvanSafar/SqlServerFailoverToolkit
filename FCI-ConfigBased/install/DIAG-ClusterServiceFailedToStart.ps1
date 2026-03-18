<#
.SYNOPSIS
    Diagnoses and fixes "Cluster service failed to start" errors.

.DESCRIPTION
    This script diagnoses and resolves the cluster service startup error:
    "Cluster service failed to start because this node detected that it does
     not have the latest copy of cluster configuration data."

    Common Causes:
    1. Both nodes restarted simultaneously
    2. Other node was offline when this node tried to rejoin
    3. Network connectivity issues during startup
    4. Quorum configuration problems

    This script will:
    - Check cluster service status on both nodes
    - Verify quorum configuration
    - Attempt to start cluster service
    - Use Force Quorum if necessary (as last resort)

.NOTES
    Author: István Sáfár
    Date: 2026-01-06

    IMPORTANT:
    - This error is COMMON after simultaneous node restarts
    - Usually NOT critical if cluster eventually starts
    - Only critical if cluster won't start at all

.EXAMPLE
    .\DIAG-ClusterServiceFailedToStart.ps1

.EXAMPLE
    .\DIAG-ClusterServiceFailedToStart.ps1 -ForceQuorum
#>

[CmdletBinding()]
param(
    [switch]$ForceQuorum
)

$ErrorActionPreference = "Continue"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Cluster Service Startup Diagnostics" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-Config

$clusterName = Get-ConfigValue -Config $config -Section "Cluster" -Key "ClusterName"
$node1 = Get-ConfigValue -Config $config -Section "Nodes" -Key "Node1"
$node2 = Get-ConfigValue -Config $config -Section "Nodes" -Key "Node2"

Write-Host "[CLUSTER INFO]:" -ForegroundColor Cyan
Write-Host "  Cluster Name:  $clusterName" -ForegroundColor White
Write-Host "  Node 1:        $node1" -ForegroundColor White
Write-Host "  Node 2:        $node2" -ForegroundColor White
Write-Host "  Current Node:  $env:COMPUTERNAME" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Check Current Cluster Service Status
# ============================================================================
Write-Host "[STEP 1] Check Cluster Service Status on This Node" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterService = Get-Service -Name ClusSvc -ErrorAction SilentlyContinue

if (-not $clusterService) {
    Write-Host "[ERROR] Cluster service not found!" -ForegroundColor Red
    Write-Host "[INFO] Is Failover Clustering feature installed?" -ForegroundColor Yellow
    exit 1
}

Write-Host "[INFO] Cluster Service Status: $($clusterService.Status)" -ForegroundColor Cyan

switch ($clusterService.Status) {
    "Running" {
        Write-Host "[OK] Cluster service is RUNNING" -ForegroundColor Green
        Write-Host "[INFO] The error may have been transient (occurred during restart)" -ForegroundColor Yellow
        Write-Host "[INFO] Current state is healthy - no action needed" -ForegroundColor Green
        Write-Host ""

        # Show cluster status
        try {
            $cluster = Get-Cluster -Name $clusterName -ErrorAction Stop
            Write-Host "[CLUSTER STATUS]:" -ForegroundColor Cyan
            Write-Host "  Name:          $($cluster.Name)" -ForegroundColor White
            Write-Host "  Nodes Online:  $($cluster.Nodes.Count)" -ForegroundColor White

            Get-ClusterNode | Format-Table Name, State, @{Label="StatusInfo";Expression={$_.StatusInformation}}

            Write-Host ""
            Write-Host "[CONCLUSION]:" -ForegroundColor Green
            Write-Host "  Cluster is healthy - error was transient" -ForegroundColor White
            Write-Host "  No action required" -ForegroundColor White
            Write-Host ""
            exit 0
        } catch {
            Write-Host "[WARNING] Cluster service running but cluster not accessible" -ForegroundColor Yellow
            Write-Host "[INFO] Continuing diagnostics..." -ForegroundColor Cyan
        }
    }
    "Stopped" {
        Write-Host "[WARNING] Cluster service is STOPPED" -ForegroundColor Yellow
        Write-Host "[INFO] Will attempt to start..." -ForegroundColor Cyan
    }
    "StartPending" {
        Write-Host "[INFO] Cluster service is STARTING..." -ForegroundColor Yellow
        Write-Host "[INFO] Waiting 30 seconds for startup to complete..." -ForegroundColor Cyan

        Start-Sleep -Seconds 30

        $clusterService.Refresh()

        if ($clusterService.Status -eq "Running") {
            Write-Host "[OK] Cluster service started successfully" -ForegroundColor Green
            Write-Host ""
            exit 0
        } else {
            Write-Host "[WARNING] Cluster service still not running after 30 seconds" -ForegroundColor Yellow
        }
    }
    default {
        Write-Host "[WARNING] Cluster service in unexpected state: $($clusterService.Status)" -ForegroundColor Yellow
    }
}

Write-Host ""

# ============================================================================
# STEP 2: Check Other Node Status (if accessible)
# ============================================================================
Write-Host "[STEP 2] Check Other Node Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$otherNode = if ($env:COMPUTERNAME -eq $node1) { $node2 } else { $node1 }

Write-Host "[INFO] Checking connectivity to other node: $otherNode" -ForegroundColor Cyan

$pingResult = Test-Connection -ComputerName $otherNode -Count 2 -Quiet

if ($pingResult) {
    Write-Host "[OK] Other node is reachable" -ForegroundColor Green

    # Check cluster service on other node
    try {
        $otherService = Get-Service -Name ClusSvc -ComputerName $otherNode -ErrorAction Stop

        Write-Host "[INFO] Cluster service on $otherNode`: $($otherService.Status)" -ForegroundColor Cyan

        if ($otherService.Status -eq "Running") {
            Write-Host "[OK] Cluster service is running on $otherNode" -ForegroundColor Green
            Write-Host ""
            Write-Host "[RECOMMENDATION]:" -ForegroundColor Yellow
            Write-Host "  The other node has cluster service running." -ForegroundColor White
            Write-Host "  Try starting cluster service on THIS node to join the cluster." -ForegroundColor White
            Write-Host ""
        } else {
            Write-Host "[WARNING] Cluster service is NOT running on $otherNode" -ForegroundColor Yellow
            Write-Host "[INFO] Both nodes may need cluster service started" -ForegroundColor Yellow
            Write-Host ""
        }
    } catch {
        Write-Host "[WARNING] Cannot check cluster service on $otherNode" -ForegroundColor Yellow
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Gray
    }
} else {
    Write-Host "[ERROR] Other node is NOT reachable!" -ForegroundColor Red
    Write-Host "[INFO] Check network connectivity first" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Verify network cables connected" -ForegroundColor White
    Write-Host "  2. Check firewall settings" -ForegroundColor White
    Write-Host "  3. Verify DNS resolution:" -ForegroundColor White
    Write-Host "     nslookup $otherNode" -ForegroundColor Cyan
    Write-Host "  4. Check cluster network:" -ForegroundColor White
    Write-Host "     Get-ClusterNetwork" -ForegroundColor Cyan
    Write-Host ""
}

Write-Host ""

# ============================================================================
# STEP 3: Check Quorum Configuration
# ============================================================================
Write-Host "[STEP 3] Check Quorum Configuration" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $quorum = Get-ClusterQuorum -ErrorAction Stop

    Write-Host "[OK] Quorum accessible" -ForegroundColor Green
    Write-Host "  Quorum Type:     $($quorum.QuorumType)" -ForegroundColor White
    Write-Host "  Quorum Resource: $($quorum.QuorumResource.Name)" -ForegroundColor White
    Write-Host ""
} catch {
    Write-Host "[WARNING] Cannot access quorum information" -ForegroundColor Yellow
    Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Gray
    Write-Host ""
}

# ============================================================================
# STEP 4: Attempt to Start Cluster Service
# ============================================================================
Write-Host "[STEP 4] Attempt to Start Cluster Service" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if ($clusterService.Status -eq "Running") {
    Write-Host "[INFO] Cluster service already running - skipping" -ForegroundColor Yellow
    Write-Host ""
} else {
    Write-Host "[INFO] Attempting to start cluster service..." -ForegroundColor Cyan

    $startAttempt = Read-Host "Start cluster service now? (Type 'YES' to proceed)"

    if ($startAttempt -eq 'YES') {
        try {
            Start-Service -Name ClusSvc -ErrorAction Stop

            Write-Host "[INFO] Waiting for service to start..." -ForegroundColor Cyan
            Start-Sleep -Seconds 10

            $clusterService.Refresh()

            if ($clusterService.Status -eq "Running") {
                Write-Host ""
                Write-Host "[OK] Cluster service started successfully!" -ForegroundColor Green
                Write-Host ""

                # Verify cluster access
                try {
                    $cluster = Get-Cluster -Name $clusterName
                    Write-Host "[OK] Cluster accessible: $($cluster.Name)" -ForegroundColor Green
                    Write-Host ""

                    Get-ClusterNode | Format-Table Name, State, StatusInformation

                    Write-Host ""
                    Write-Host "[SUCCESS] Cluster service recovered!" -ForegroundColor Green
                    Write-Host ""
                    exit 0
                } catch {
                    Write-Host "[WARNING] Service started but cluster not fully accessible yet" -ForegroundColor Yellow
                    Write-Host "[INFO] Wait a few minutes and check again" -ForegroundColor Cyan
                }
            } else {
                Write-Host ""
                Write-Host "[ERROR] Cluster service failed to start" -ForegroundColor Red
                Write-Host "[INFO] Current status: $($clusterService.Status)" -ForegroundColor Yellow
                Write-Host ""
            }
        } catch {
            Write-Host ""
            Write-Host "[ERROR] Failed to start cluster service" -ForegroundColor Red
            Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host ""
        }
    } else {
        Write-Host "[INFO] Cluster service start skipped" -ForegroundColor Yellow
        Write-Host ""
    }
}

# ============================================================================
# STEP 5: Force Quorum (Last Resort)
# ============================================================================
if ($ForceQuorum -or $clusterService.Status -ne "Running") {
    Write-Host "[STEP 5] Force Quorum (Last Resort)" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""

    Write-Host "[WARNING] Force Quorum should ONLY be used as a last resort!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[RISK]:" -ForegroundColor Red
    Write-Host "  - May cause cluster configuration changes to be lost" -ForegroundColor Yellow
    Write-Host "  - May cause split-brain scenario if both nodes force quorum" -ForegroundColor Yellow
    Write-Host "  - Should only be used when NO nodes have latest cluster config" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[WHEN TO USE]:" -ForegroundColor Cyan
    Write-Host "  - All nodes fail to start cluster service" -ForegroundColor White
    Write-Host "  - Quorum witness is unavailable (disk/file share/cloud)" -ForegroundColor White
    Write-Host "  - You need to recover cluster to make configuration changes" -ForegroundColor White
    Write-Host ""

    $forceConfirm = Read-Host "Force quorum on this node? (Type 'FORCE' to proceed)"

    if ($forceConfirm -eq 'FORCE') {
        Write-Host ""
        Write-Host "[INFO] Forcing quorum on $env:COMPUTERNAME..." -ForegroundColor Yellow

        try {
            Start-ClusterNode -Name $env:COMPUTERNAME -ForceQuorum -ErrorAction Stop

            Write-Host "[INFO] Waiting for cluster to start..." -ForegroundColor Cyan
            Start-Sleep -Seconds 15

            $cluster = Get-Cluster -Name $clusterName

            Write-Host ""
            Write-Host "[OK] Cluster started with forced quorum" -ForegroundColor Green
            Write-Host ""

            Get-ClusterNode | Format-Table Name, State, StatusInformation

            Write-Host ""
            Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
            Write-Host "  1. Verify cluster configuration" -ForegroundColor White
            Write-Host "  2. Start cluster service on other node (if available)" -ForegroundColor White
            Write-Host "  3. Verify quorum configuration:" -ForegroundColor White
            Write-Host "     Get-ClusterQuorum" -ForegroundColor Cyan
            Write-Host "  4. Check cluster logs for warnings:" -ForegroundColor White
            Write-Host "     Get-ClusterLog -TimeSpan 60" -ForegroundColor Cyan
            Write-Host ""

        } catch {
            Write-Host ""
            Write-Host "[ERROR] Force quorum failed: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host ""
            Write-Host "[ESCALATION REQUIRED]:" -ForegroundColor Red
            Write-Host "  1. Check cluster event logs:" -ForegroundColor White
            Write-Host "     Event Viewer → Windows Logs → System (Source: FailoverClustering)" -ForegroundColor Cyan
            Write-Host "  2. Generate cluster log:" -ForegroundColor White
            Write-Host "     Get-ClusterLog -TimeSpan 60 -Destination C:\Temp" -ForegroundColor Cyan
            Write-Host "  3. Contact Microsoft Support" -ForegroundColor White
            Write-Host ""
            exit 1
        }
    } else {
        Write-Host "[INFO] Force quorum cancelled" -ForegroundColor Yellow
        Write-Host ""
    }
}

# ============================================================================
# SUMMARY
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Diagnostic Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CURRENT STATUS]:" -ForegroundColor Cyan

$clusterService.Refresh()
Write-Host "  Cluster Service: $($clusterService.Status)" -ForegroundColor $(if ($clusterService.Status -eq "Running") {"Green"} else {"Red"})

try {
    $cluster = Get-Cluster -Name $clusterName -ErrorAction Stop
    Write-Host "  Cluster Access:  OK" -ForegroundColor Green

    $nodes = Get-ClusterNode
    $onlineNodes = ($nodes | Where-Object {$_.State -eq 'Up'}).Count
    Write-Host "  Nodes Online:    $onlineNodes / $($nodes.Count)" -ForegroundColor $(if ($onlineNodes -gt 0) {"Green"} else {"Red"})
} catch {
    Write-Host "  Cluster Access:  FAILED" -ForegroundColor Red
}

Write-Host ""

if ($clusterService.Status -eq "Running") {
    Write-Host "[CONCLUSION]:" -ForegroundColor Green
    Write-Host "  Cluster service is running" -ForegroundColor White
    Write-Host "  The original error was likely transient (during restart)" -ForegroundColor White
    Write-Host "  Monitor cluster health for next few hours" -ForegroundColor White
    Write-Host ""
    Write-Host "[MONITORING]:" -ForegroundColor Cyan
    Write-Host "  Get-ClusterNode" -ForegroundColor White
    Write-Host "  Get-ClusterResource | Where-Object {`$_.State -ne 'Online'}" -ForegroundColor White
    Write-Host "  Get-ClusterLog -TimeSpan 60" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[CONCLUSION]:" -ForegroundColor Red
    Write-Host "  Cluster service is NOT running" -ForegroundColor White
    Write-Host "  Further investigation required" -ForegroundColor White
    Write-Host ""
    Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
    Write-Host "  1. Check network connectivity between nodes" -ForegroundColor White
    Write-Host "  2. Verify quorum witness accessibility" -ForegroundColor White
    Write-Host "  3. Check cluster event logs" -ForegroundColor White
    Write-Host "  4. Consider Force Quorum (last resort)" -ForegroundColor White
    Write-Host "  5. Contact support if issue persists" -ForegroundColor White
    Write-Host ""
}
