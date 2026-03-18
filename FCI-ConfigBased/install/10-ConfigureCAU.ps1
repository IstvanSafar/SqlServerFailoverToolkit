<#
.SYNOPSIS
    Configures Cluster-Aware Updating (CAU) for SQL Server FCI cluster.

.DESCRIPTION
    Installs and configures Cluster-Aware Updating (CAU) to automatically
    apply Windows Updates to cluster nodes with zero downtime.

    CAU orchestrates failovers to ensure SQL FCI remains online while
    patching cluster nodes one at a time.

    Features:
    - Self-updating mode (cluster updates itself automatically)
    - Scheduled update runs (configurable maintenance windows)
    - Safety settings (max failed nodes, retries, etc.)
    - Windows Update or WSUS support
    - Firewall rule configuration

.PARAMETER Force
    Skip confirmation prompts (for automation)

.EXAMPLE
    .\10-ConfigureCAU.ps1
    Interactive mode - prompts for confirmation

.EXAMPLE
    .\10-ConfigureCAU.ps1 -Force
    Automated mode - no prompts

.NOTES
    Author: István Sáfár
    Date: 2025-11-02
    Prerequisites:
    - Run on one of the cluster nodes
    - Cluster already created (05-CreateCluster.ps1)
    - Administrator privileges
    - All cluster nodes online
#>

[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Cluster-Aware Updating (CAU) Configuration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Read configuration
Write-Host "[INFO] Reading configuration..." -ForegroundColor Cyan
$Config = Get-Config

# Extract CAU configuration
$DaysOfWeek = Get-ConfigValue -Config $Config -Section "CAU" -Key "DaysOfWeek"
$WeeksOfMonth = Get-ConfigValue -Config $Config -Section "CAU" -Key "WeeksOfMonth"
$StartTime = Get-ConfigValue -Config $Config -Section "CAU" -Key "StartTime"
$MaxDurationHours = Get-ConfigValue -Config $Config -Section "CAU" -Key "MaxDurationHours"
$MaxFailedNodes = Get-ConfigValue -Config $Config -Section "CAU" -Key "MaxFailedNodes"
$MaxRetriesPerNode = Get-ConfigValue -Config $Config -Section "CAU" -Key "MaxRetriesPerNode"
$RequireAllNodesOnline = Get-ConfigValue -Config $Config -Section "CAU" -Key "RequireAllNodesOnline"
$StopOnPluginFailure = Get-ConfigValue -Config $Config -Section "CAU" -Key "StopOnPluginFailure"
$WarnAfterClusterSuspension = Get-ConfigValue -Config $Config -Section "CAU" -Key "WarnAfterClusterSuspension"
$UpdateSource = Get-ConfigValue -Config $Config -Section "CAU" -Key "UpdateSource"
$EnableFirewallRules = Get-ConfigValue -Config $Config -Section "CAU" -Key "EnableFirewallRules"
$IncludeRecommendedUpdates = Get-ConfigValue -Config $Config -Section "CAU" -Key "IncludeRecommendedUpdates"
$PostUpdateScript = Get-ConfigValue -Config $Config -Section "CAU" -Key "PostUpdateScript" -Default ""
$VirtualComputerObjectName = Get-ConfigValue -Config $Config -Section "CAU" -Key "VirtualComputerObjectName" -Default ""

# Cluster configuration
$ClusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"

Write-Host "[CONFIG] Cluster: $ClusterName" -ForegroundColor Green
Write-Host "[CONFIG] Update Schedule:" -ForegroundColor Green
Write-Host "  Days:     $DaysOfWeek" -ForegroundColor White
Write-Host "  Weeks:    $WeeksOfMonth" -ForegroundColor White
Write-Host "  Time:     $StartTime" -ForegroundColor White
Write-Host "  Duration: No hard limit (runs until complete or max retries)" -ForegroundColor Gray
Write-Host "[CONFIG] Update Source: $UpdateSource" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Verify cluster status
# ============================================================================
Write-Host "[STEP 1] Verifying cluster status..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Import-Module FailoverClusters -ErrorAction Stop
} catch {
    Write-Host "[ERROR] Failover Clustering module not available!" -ForegroundColor Red
    Write-Host "[ERROR] Install Failover Clustering feature first (03-InstallFailoverClustering.ps1)" -ForegroundColor Red
    exit 1
}

# Check if cluster exists
try {
    $cluster = Get-Cluster -Name $ClusterName -ErrorAction Stop
    Write-Host "[OK] Cluster found: $($cluster.Name)" -ForegroundColor Green
    Write-Host "     Domain: $($cluster.Domain)" -ForegroundColor Cyan
} catch {
    Write-Host "[ERROR] Cluster not found: $ClusterName" -ForegroundColor Red
    Write-Host "[ERROR] Create cluster first (05-CreateCluster.ps1)" -ForegroundColor Red
    exit 1
}

# Check cluster nodes
$nodes = Get-ClusterNode -Cluster $ClusterName
Write-Host "[OK] Cluster nodes: $($nodes.Count)" -ForegroundColor Green
foreach ($node in $nodes) {
    $stateColor = if ($node.State -eq "Up") { "Green" } else { "Red" }
    Write-Host "     - $($node.Name): $($node.State)" -ForegroundColor $stateColor
}
Write-Host ""

# Check if all nodes are online (if required)
if ($RequireAllNodesOnline -eq "True" -or $RequireAllNodesOnline -eq $true) {
    $offlineNodes = $nodes | Where-Object { $_.State -ne "Up" }
    if ($offlineNodes) {
        Write-Host "[ERROR] Not all cluster nodes are online!" -ForegroundColor Red
        Write-Host "[ERROR] CAU configuration requires all nodes online (RequireAllNodesOnline=True)" -ForegroundColor Red
        Write-Host ""
        Write-Host "[OFFLINE NODES]:" -ForegroundColor Yellow
        $offlineNodes | ForEach-Object {
            Write-Host "  - $($_.Name): $($_.State)" -ForegroundColor Red
        }
        Write-Host ""
        exit 1
    }
}

# ============================================================================
# STEP 2: Install CAU feature on all cluster nodes
# ============================================================================
Write-Host "[STEP 2] Installing CAU feature on all cluster nodes..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

foreach ($node in $nodes) {
    Write-Host "[INFO] Checking CAU feature on $($node.Name)..." -ForegroundColor Cyan

    try {
        $cauFeature = Invoke-Command -ComputerName $node.Name -ScriptBlock {
            Get-WindowsFeature -Name RSAT-Clustering-AutomationServer
        } -ErrorAction Stop

        if ($cauFeature.Installed) {
            Write-Host "[OK] CAU feature already installed on $($node.Name)" -ForegroundColor Yellow
        } else {
            Write-Host "[INFO] Installing CAU feature on $($node.Name)..." -ForegroundColor Cyan
            Invoke-Command -ComputerName $node.Name -ScriptBlock {
                 Install-WindowsFeature -Name RSAT-Clustering-AutomationServer -IncludeManagementTools
            } -ErrorAction Stop | Out-Null
            Write-Host "[OK] CAU feature installed on $($node.Name)" -ForegroundColor Green
        }
    } catch {
        Write-Host "[ERROR] Failed to install CAU on $($node.Name): $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

Write-Host ""

# ============================================================================
# STEP 3: Enable CAU on cluster (self-updating mode)
# ============================================================================
Write-Host "[STEP 3] Enabling CAU self-updating mode on cluster..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Convert boolean strings to boolean (needed for Add-CauClusterRole)
$EnableFirewallRulesBool = ($EnableFirewallRules -eq "True" -or $EnableFirewallRules -eq $true)

Write-Host "[CONFIG] EnableFirewallRules: $EnableFirewallRulesBool" -ForegroundColor Cyan
if ($VirtualComputerObjectName) {
    Write-Host "[CONFIG] CAU VCO Name: $VirtualComputerObjectName" -ForegroundColor Cyan
} else {
    Write-Host "[CONFIG] CAU VCO Name: <auto-generated>" -ForegroundColor Cyan
}
Write-Host ""

try {
    # Check if CAU is already enabled
    $cauClusterRole = Get-ClusterResource -Cluster $ClusterName -ErrorAction SilentlyContinue |
        Where-Object { $_.ResourceType -eq "ClusterAwareUpdatingResource" }

    if ($cauClusterRole) {
        Write-Host "[OK] CAU self-updating mode already enabled" -ForegroundColor Yellow
        Write-Host "     CAU Cluster Role: $($cauClusterRole.Name)" -ForegroundColor Cyan
        Write-Host ""
    } else {
        Write-Host "[INFO] Enabling CAU self-updating mode..." -ForegroundColor Cyan
        Write-Host "[INFO] This will create a CAU cluster role (virtual computer object)" -ForegroundColor Cyan
        Write-Host ""

        if (-not $Force) {
            $continue = Read-Host "Continue with CAU self-updating mode? [Y/n]"
            if ($continue -eq 'n' -or $continue -eq 'N') {
                Write-Host "[ABORTED] CAU configuration cancelled by user" -ForegroundColor Yellow
                exit 0
            }
        }

        # Enable CAU with self-updating mode
        # Build CAU role parameters
        $cauRoleParams = @{
            ClusterName = $ClusterName
            Force = $true
            ErrorAction = 'Stop'
        }

        # Add optional parameters
        if ($EnableFirewallRulesBool) {
            $cauRoleParams['EnableFirewallRules'] = $true
        }

        if ($VirtualComputerObjectName) {
            # Validate VCO name length (max 15 characters)
            if ($VirtualComputerObjectName.Length -gt 15) {
                Write-Host "[ERROR] VirtualComputerObjectName is too long: '$VirtualComputerObjectName' (max 15 characters)" -ForegroundColor Red
                Write-Host "[ERROR] Please shorten the name in config [CAU].VirtualComputerObjectName" -ForegroundColor Red
                exit 1
            }
            $cauRoleParams['VirtualComputerObjectName'] = $VirtualComputerObjectName
            Write-Host "[INFO] Using custom VCO name: $VirtualComputerObjectName" -ForegroundColor Cyan
        }

        if ($EnableFirewallRulesBool) {
            Write-Host "[INFO] Enabling CAU with automatic firewall rules configuration..." -ForegroundColor Cyan
        } else {
            Write-Host "[INFO] Enabling CAU without automatic firewall configuration..." -ForegroundColor Cyan
            Write-Host "[WARNING] You will need to manually enable 'Remote Shutdown' firewall rule on all nodes" -ForegroundColor Yellow
        }

        # Execute Add-CauClusterRole
        Add-CauClusterRole @cauRoleParams

        if ($EnableFirewallRulesBool) {
            Write-Host "[OK] CAU self-updating mode enabled (firewall rules configured automatically)" -ForegroundColor Green
        } else {
            Write-Host "[OK] CAU self-updating mode enabled (firewall rules NOT configured - manual setup required)" -ForegroundColor Yellow
        }
        Write-Host ""
    }
} catch {
    Write-Host "[ERROR] Failed to enable CAU: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 4: Configure CAU schedule and options
# ============================================================================
Write-Host "[STEP 4] Configuring CAU schedule and options..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Parse days of week and convert to bitmask (required by Set-CauClusterRole)
$DaysArray = $DaysOfWeek -split ',' | ForEach-Object { $_.Trim() }
$DaysBitmask = 0
$dayMapping = @{
    'Monday'    = 1
    'Tuesday'   = 2
    'Wednesday' = 4
    'Thursday'  = 8
    'Friday'    = 16
    'Saturday'  = 32
    'Sunday'    = 64
}
foreach ($day in $DaysArray) {
    if ($dayMapping.ContainsKey($day)) {
        $DaysBitmask += $dayMapping[$day]
    } else {
        Write-Host "[WARNING] Unknown day: $day (skipping)" -ForegroundColor Yellow
    }
}

# Parse weeks of month
$WeeksArray = $WeeksOfMonth -split ',' | ForEach-Object { [int]$_.Trim() }

# Convert boolean strings to boolean (EnableFirewallRulesBool already converted in STEP 3)
$RequireAllNodesOnlineBool = ($RequireAllNodesOnline -eq "True" -or $RequireAllNodesOnline -eq $true)
$StopOnPluginFailureBool = ($StopOnPluginFailure -eq "True" -or $StopOnPluginFailure -eq $true)
$IncludeRecommendedUpdatesBool = ($IncludeRecommendedUpdates -eq "True" -or $IncludeRecommendedUpdates -eq $true)

Write-Host "[INFO] Configuring CAU options:" -ForegroundColor Cyan
Write-Host "  DaysOfWeek:                 $($DaysArray -join ', ') (bitmask: $DaysBitmask)" -ForegroundColor White
Write-Host "  WeeksOfMonth:               $($WeeksArray -join ', ')" -ForegroundColor White
Write-Host "  StartTime:                  $StartTime" -ForegroundColor White
Write-Host "  IncludeRecommendedUpdates:  $IncludeRecommendedUpdates" -ForegroundColor White
Write-Host "  MaxFailedNodes:             $MaxFailedNodes" -ForegroundColor White
Write-Host "  MaxRetriesPerNode:          $MaxRetriesPerNode" -ForegroundColor White
Write-Host "  RequireAllNodesOnline:      $RequireAllNodesOnlineBool" -ForegroundColor White
Write-Host "  StopOnPluginFailure:        $StopOnPluginFailureBool" -ForegroundColor White
Write-Host "  WarnAfterClusterSuspension: $WarnAfterClusterSuspension min" -ForegroundColor White
Write-Host "  EnableFirewallRules:        $EnableFirewallRulesBool" -ForegroundColor White
Write-Host ""

try {
    # Parse StartTime to DateTime (CAU needs DateTime, not string)
    # StartTime format from config: "3:00:00 AM"
    try {
        $startDateTime = Get-Date $StartTime -ErrorAction Stop
    } catch {
        # If parsing fails, use default 3:00 AM
        Write-Host "[WARNING] Could not parse StartTime '$StartTime', using default 3:00 AM" -ForegroundColor Yellow
        $startDateTime = Get-Date "3:00:00 AM"
    }

    # Build CAU options hashtable (matching GUI-generated command format)
    # Reference GUI command (from Configure Cluster Updating wizard):
    # Set-CauClusterRole -ClusterName SQLFCI-CLUSTER -Force
    #   -CauPluginName Microsoft.WindowsUpdatePlugin
    #   -MaxFailedNodes 1 -MaxRetriesPerNode 3 -RequireAllNodesOnline
    #   -WarnAfter "0:00:00.000006"
    #   -CauPluginArguments @{ 'IncludeRecommendedUpdates' = 'False' }
    #   -StartDate "11/3/2025 10:00:00 PM"
    #   -DaysOfWeek 127  # BITMASK (127 = all days)
    #   -WeeksOfMonth @(1,2,3,4)
    #   -UseDefault -EnableFirewallRules
    # Enable-CauClusterRole -ClusterName SQLFCI-CLUSTER -Force

    $cauOptions = @{
        ClusterName = $ClusterName
        DaysOfWeek = [int]$DaysBitmask  # Bitmask (not array!) - GUI uses this format
        WeeksOfMonth = $WeeksArray
        StartDate = $startDateTime  # DateTime object (GUI needs this!)
        CauPluginName = "Microsoft.WindowsUpdatePlugin"  # Single string (not array)
        CauPluginArguments = @{
            'IncludeRecommendedUpdates' = $IncludeRecommendedUpdates  # From config: True/False
        }
        MaxFailedNodes = [int]$MaxFailedNodes
        MaxRetriesPerNode = [int]$MaxRetriesPerNode
        RequireAllNodesOnline = $RequireAllNodesOnlineBool
        StopOnPluginFailure = $StopOnPluginFailureBool
        WarnAfter = [timespan]::FromMinutes([int]$WarnAfterClusterSuspension)  # TimeSpan, not int
        UseDefault = $true  # Use default plugin settings
        EnableFirewallRules = $EnableFirewallRulesBool
        Force = $true
    }

    # Note: MaxDurationHours from config cannot be set via Set-CauClusterRole
    # CAU runs until all nodes are updated or max retries reached
    # The config value is kept for documentation purposes only

    # Add update source specific options
    if ($UpdateSource -eq "WSUS") {
        $WSUSServer = Get-ConfigValue -Config $Config -Section "CAU" -Key "WSUSServer" -Default ""
        if ($WSUSServer) {
            Write-Host "[INFO] Using WSUS server: $WSUSServer" -ForegroundColor Cyan
            # Note: WSUS configuration is handled via Group Policy or registry
            # CAU will use node's configured update source
            # The Microsoft.WindowsUpdatePlugin automatically uses WSUS if configured
        }
    } else {
        Write-Host "[INFO] Using Windows Update (Microsoft servers)" -ForegroundColor Cyan
    }

    # Add post-update script if configured
    if ($PostUpdateScript -and (Test-Path $PostUpdateScript)) {
        Write-Host "[INFO] Post-update script: $PostUpdateScript" -ForegroundColor Cyan
        $cauOptions["PostUpdateScript"] = $PostUpdateScript
    }

    # Configure CAU schedule
    Write-Host "[INFO] Setting CAU schedule..." -ForegroundColor Cyan

    # Set-CauClusterRole configures the existing CAU cluster role
    Set-CauClusterRole @cauOptions

    Write-Host "[OK] CAU schedule and options configured" -ForegroundColor Green
    Write-Host ""

    # Enable CAU cluster role (same as GUI wizard does)
    Write-Host "[INFO] Enabling CAU cluster role..." -ForegroundColor Cyan
    Enable-CauClusterRole -ClusterName $ClusterName -Force

    Write-Host "[OK] CAU cluster role enabled" -ForegroundColor Green
    Write-Host ""

} catch {
    Write-Host "[ERROR] Failed to configure CAU: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Verify all nodes are online: Get-ClusterNode" -ForegroundColor White
    Write-Host "  2. Check CAU cluster role: Get-ClusterGroup | Where-Object GroupType -eq 'ClusterUpdateGroup'" -ForegroundColor White
    Write-Host "  3. View CAU logs: Get-WinEvent -LogName Microsoft-Windows-FailoverClustering-CauPlugin/Operational" -ForegroundColor White
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 5: Verification and Summary
# ============================================================================
Write-Host "[STEP 5] Verification and Summary..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Get CAU cluster role status
    $cauRole = Get-CauClusterRole -ClusterName $ClusterName

    Write-Host "[SUMMARY] Cluster-Aware Updating Configuration:" -ForegroundColor Cyan
    Write-Host ""

    Write-Host "CLUSTER:" -ForegroundColor Yellow
    Write-Host "  Name:             $ClusterName" -ForegroundColor White
    Write-Host "  CAU Status:       Enabled (Self-Updating Mode)" -ForegroundColor Green
    Write-Host ""

    # Decode DaysOfWeek bitmask to readable format
    $daysDecoded = @()
    $dayBitmask = [int]$cauRole.DaysOfWeek
    if ($dayBitmask -band 1) { $daysDecoded += "Monday" }
    if ($dayBitmask -band 2) { $daysDecoded += "Tuesday" }
    if ($dayBitmask -band 4) { $daysDecoded += "Wednesday" }
    if ($dayBitmask -band 8) { $daysDecoded += "Thursday" }
    if ($dayBitmask -band 16) { $daysDecoded += "Friday" }
    if ($dayBitmask -band 32) { $daysDecoded += "Saturday" }
    if ($dayBitmask -band 64) { $daysDecoded += "Sunday" }

    Write-Host "UPDATE SCHEDULE:" -ForegroundColor Yellow
    Write-Host "  Days of Week:     $($daysDecoded -join ', ') (bitmask: $dayBitmask)" -ForegroundColor White
    Write-Host "  Weeks of Month:   $($cauRole.WeeksOfMonth -join ', ')" -ForegroundColor White
    Write-Host "  Start Time:       $($cauRole.StartDate.ToString('h:mm:ss tt'))" -ForegroundColor White
    Write-Host "  Plugin:           $($cauRole.CauPluginName)" -ForegroundColor White
    Write-Host "  Plugin Args:      IncludeRecommendedUpdates = $($cauRole.CauPluginArguments['IncludeRecommendedUpdates'])" -ForegroundColor White
    Write-Host "  (Duration: CAU runs until all nodes updated or max retries reached)" -ForegroundColor Gray
    Write-Host ""

    Write-Host "SAFETY SETTINGS:" -ForegroundColor Yellow
    Write-Host "  Max Failed Nodes: $($cauRole.MaxFailedNodes)" -ForegroundColor White
    Write-Host "  Max Retries:      $($cauRole.MaxRetriesPerNode)" -ForegroundColor White
    Write-Host "  All Nodes Online: $($cauRole.RequireAllNodesOnline)" -ForegroundColor White
    Write-Host ""

    Write-Host "UPDATE SOURCE:" -ForegroundColor Yellow
    Write-Host "  Source:           $UpdateSource" -ForegroundColor White
    Write-Host ""

    # Get next scheduled run
    Write-Host "NEXT SCHEDULED RUN:" -ForegroundColor Yellow
    Write-Host "  Calculating next run based on schedule..." -ForegroundColor Cyan

    # CAU automatically calculates next run
    $nextRun = Get-ClusterGroup -Cluster $ClusterName |
        Where-Object { $_.GroupType -eq "ClusterUpdateGroup" } |
        Select-Object -First 1

    if ($nextRun) {
        Write-Host "  CAU is active and scheduled" -ForegroundColor Green
        Write-Host "  View status: Get-CauRun -ClusterName $ClusterName" -ForegroundColor White
    }
    Write-Host ""

} catch {
    Write-Host "[WARNING] Could not retrieve CAU status: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  CAU Configuration Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[WHAT HAPPENS NOW?]" -ForegroundColor Cyan
Write-Host ""
Write-Host "CAU will automatically:" -ForegroundColor Yellow
Write-Host "  1. Check for Windows Updates on configured schedule" -ForegroundColor White
Write-Host "  2. Drain SQL FCI roles from node being patched" -ForegroundColor White
Write-Host "  3. Apply updates and reboot node if needed" -ForegroundColor White
Write-Host "  4. Bring node back online and move to next node" -ForegroundColor White
Write-Host "  5. Repeat until all nodes are patched" -ForegroundColor White
Write-Host ""
Write-Host "SQL Server FCI remains online throughout the process!" -ForegroundColor Green
Write-Host ""

Write-Host "[MANUAL COMMANDS]:" -ForegroundColor Cyan
Write-Host ""
Write-Host "Verify CAU configuration (check schedule in GUI):" -ForegroundColor Yellow
Write-Host "  Get-CauClusterRole -ClusterName $ClusterName | Format-List *" -ForegroundColor White
Write-Host ""
Write-Host "Run CAU immediately (on-demand):" -ForegroundColor Yellow
Write-Host "  Invoke-CauRun -ClusterName $ClusterName -Force" -ForegroundColor White
Write-Host ""
Write-Host "Check CAU status:" -ForegroundColor Yellow
Write-Host "  Get-CauRun -ClusterName $ClusterName" -ForegroundColor White
Write-Host ""
Write-Host "View CAU history:" -ForegroundColor Yellow
Write-Host "  Get-CauReport -ClusterName $ClusterName -Detailed" -ForegroundColor White
Write-Host ""
Write-Host "Disable CAU (if needed):" -ForegroundColor Yellow
Write-Host "  Disable-CauClusterRole -ClusterName $ClusterName -Force" -ForegroundColor White
Write-Host ""
Write-Host "Open CAU GUI (Failover Cluster Manager):" -ForegroundColor Yellow
Write-Host "  1. Open 'Failover Cluster Manager' (cluadmin.msc)" -ForegroundColor White
Write-Host "  2. Connect to cluster: $ClusterName" -ForegroundColor White
Write-Host "  3. Click on cluster name -> Actions -> Configure Cluster Updating Options" -ForegroundColor White
Write-Host "  4. You should see the schedule configured (Days, Start Time, etc.)" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "1. (Optional) Run a test update:" -ForegroundColor Cyan
Write-Host "   Invoke-CauScan -ClusterName $ClusterName" -ForegroundColor White
Write-Host ""
Write-Host "2. Deployment complete! SQL Server FCI is ready for production." -ForegroundColor Cyan
Write-Host ""
Write-Host "3. Monitor CAU execution:" -ForegroundColor Cyan
Write-Host "   - Event Viewer: Applications and Services Logs -> Microsoft -> Windows -> FailoverClustering-CauPlugin" -ForegroundColor White
Write-Host "   - Cluster Manager: Check CAU role status" -ForegroundColor White
Write-Host ""
