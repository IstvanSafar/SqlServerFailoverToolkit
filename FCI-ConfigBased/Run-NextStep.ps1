<#
.SYNOPSIS
    Smart deployment helper - shows what to run next

.DESCRIPTION
    Analyzes current deployment state and recommends next step.
    Can execute the step locally or remotely.

.EXAMPLE
    .\Run-NextStep.ps1
    Shows what to run next, asks if you want to run it

.EXAMPLE
    .\Run-NextStep.ps1 -AutoRun
    Automatically runs the next step without asking

.NOTES
    Author: István Sáfár
    Date: 2025-11-05
#>

[CmdletBinding()]
param(
    [switch]$AutoRun,
    [switch]$ShowAll
)

$ErrorActionPreference = "Stop"
$ScriptRoot = $PSScriptRoot

Import-Module "$ScriptRoot\ConfigHelper.psm1" -Force
$Config = Get-Config

# ============================================================================
# Configuration
# ============================================================================
$EnvironmentType = Get-ConfigValue -Config $Config -Section "Environment" -Key "EnvironmentType" -Default "Lab"
$EnableRemoteExecution = Get-ConfigValue -Config $Config -Section "Environment" -Key "EnableRemoteExecution" -Default "No"
$DeploymentShare = Get-ConfigValue -Config $Config -Section "Environment" -Key "DeploymentShare" -Default ""
$PrimaryNode = Get-ConfigValue -Config $Config -Section "Nodes" -Key "PrimaryNode"
$Node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
$Node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"
$DCName = Get-ConfigValue -Config $Config -Section "DomainController" -Key "DCName"
$CurrentNode = $env:COMPUTERNAME

# ============================================================================
# Deployment Steps Definition
# ============================================================================
$DeploymentSteps = @(
    # Phase 0: DC (only in Lab)
    @{ ID=1; Script="dc\DC-PrepareServer.ps1"; Node=$DCName; Phase=0; Desc="Setup AD DS, DNS, iSCSI"; LabOnly=$true }
    @{ ID=2; Script="dc\01-CreateADAccounts.ps1"; Node=$DCName; Phase=0; Desc="Create AD accounts (CNO, VCO)"; LabOnly=$true }
    @{ ID=3; Script="dc\02-PrepareSQLMedia.ps1"; Node=$DCName; Phase=0; Desc="Prepare SQL media share"; LabOnly=$true }
    @{ ID=4; Script="dc\03-CreateWitnessShare.ps1"; Node=$DCName; Phase=0; Desc="Create witness share"; LabOnly=$true }

    # Phase 1: Both Nodes
    @{ ID=10; Script="install\00-FirstBoot.ps1"; Node=$Node1; Phase=1; Desc="Configure Node1 (network, hostname)" }
    @{ ID=11; Script="install\00-FirstBoot.ps1"; Node=$Node2; Phase=1; Desc="Configure Node2 (network, hostname)" }
    @{ ID=12; Script="install\01-JoinDomain.ps1"; Node=$Node1; Phase=1; Desc="Join Node1 to domain"; NeedsReboot=$true }
    @{ ID=13; Script="install\01-JoinDomain.ps1"; Node=$Node2; Phase=1; Desc="Join Node2 to domain"; NeedsReboot=$true }
    @{ ID=14; Script="install\02-InitializeLocalDisks.ps1"; Node=$Node1; Phase=1; Desc="Initialize F: on Node1" }
    @{ ID=15; Script="install\02-InitializeLocalDisks.ps1"; Node=$Node2; Phase=1; Desc="Initialize F: on Node2" }
    @{ ID=16; Script="install\03-InstallFailoverClustering.ps1"; Node=$Node1; Phase=1; Desc="Install clustering on Node1"; NeedsReboot=$true }
    @{ ID=17; Script="install\03-InstallFailoverClustering.ps1"; Node=$Node2; Phase=1; Desc="Install clustering on Node2"; NeedsReboot=$true }
    @{ ID=18; Script="install\03a-ConnectISCSI.ps1"; Node=$Node1; Phase=1; Desc="Connect iSCSI on Node1" }
    @{ ID=19; Script="install\03a-ConnectISCSI.ps1"; Node=$Node2; Phase=1; Desc="Connect iSCSI on Node2" }

    # Phase 2: Primary Node Only
    @{ ID=20; Script="install\04-InitializeSharedStorage.ps1"; Node=$PrimaryNode; Phase=2; Desc="Initialize D: and L: shared disks" }
    @{ ID=21; Script="install\05-CreateCluster.ps1"; Node=$PrimaryNode; Phase=2; Desc="Create Windows Failover Cluster" }
    @{ ID=22; Script="install\06-AddSharedDisks.ps1"; Node=$PrimaryNode; Phase=2; Desc="Add shared disks to cluster" }

    # Phase 3: SQL Installation
    @{ ID=30; Script="install\07-InstallFCI.ps1"; Node=$PrimaryNode; Phase=3; Desc="Install SQL FCI (CreateFCI)"; Params=@{Phase="CreateFCI"} }
    @{ ID=31; Script="install\08-OpenFirewall.ps1"; Node=$Node1; Phase=3; Desc="Open firewall on Node1" }
    @{ ID=32; Script="install\08-OpenFirewall.ps1"; Node=$Node2; Phase=3; Desc="Open firewall on Node2" }
    @{ ID=33; Script="install\07-InstallFCI.ps1"; Node=$Node2; Phase=3; Desc="Add Node2 to FCI (AddNode)"; Params=@{Phase="AddNode"} }

    # Phase 4: Post-Install
    @{ ID=40; Script="dc\05-RegisterSPNs.ps1"; Node=$DCName; Phase=4; Desc="Register SPNs for Kerberos" }
    @{ ID=41; Script="install\09-InstallSQLCU.ps1"; Node=$PrimaryNode; Phase=4; Desc="Install SQL CU (optional)"; Optional=$true }
    @{ ID=42; Script="install\10-ConfigureCAU.ps1"; Node=$PrimaryNode; Phase=4; Desc="Configure CAU (optional)"; Optional=$true }
)

# Filter out Lab-only steps in Production
if ($EnvironmentType -eq "Production") {
    $DeploymentSteps = $DeploymentSteps | Where-Object { -not $_.LabOnly }
}

# ============================================================================
# Check Step Completion
# ============================================================================
function Test-StepCompleted {
    param($Step)

    $scriptPath = Join-Path $ScriptRoot $Step.Script

    # Simple heuristics to check if step was completed
    # More sophisticated checks can be added per script

    switch -Wildcard ($Step.Script) {
        "*DC-PrepareServer.ps1" {
            # Check if AD DS is installed
            try {
                $dc = Get-ADDomainController -ErrorAction Stop
                return $true
            } catch {
                return $false
            }
        }
        "*01-JoinDomain.ps1" {
            # Check if node is domain-joined
            $domain = (Get-WmiObject Win32_ComputerSystem).Domain
            $configDomain = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
            return ($domain -eq $configDomain)
        }
        "*03-InstallFailoverClustering.ps1" {
            # Check if feature installed
            $feature = Get-WindowsFeature -Name Failover-Clustering -ErrorAction SilentlyContinue
            return ($feature -and $feature.Installed)
        }
        "*04-InitializeSharedStorage.ps1" {
            # Check if D: and L: exist
            $dataDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedDataDrive"
            $logDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedLogDrive"
            return (Test-Path "${dataDrive}:" -and Test-Path "${logDrive}:")
        }
        "*05-CreateCluster.ps1" {
            # Check if cluster exists
            try {
                $clusterName = Get-ConfigValue -Config $Config -Section "Cluster" -Key "ClusterName"
                $cluster = Get-Cluster -Name $clusterName -ErrorAction Stop
                return $true
            } catch {
                return $false
            }
        }
        "*07-InstallFCI.ps1*CreateFCI*" {
            # Check if FCI exists
            try {
                $instanceName = Get-ConfigValue -Config $Config -Section "FCI" -Key "InstanceName"
                $fciGroupName = if ($instanceName -eq "MSSQLSERVER") { "SQL Server (MSSQLSERVER)" } else { "SQL Server ($instanceName)" }
                $fciGroup = Get-ClusterGroup -Name $fciGroupName -ErrorAction Stop
                return $true
            } catch {
                return $false
            }
        }
        default {
            # Unknown - assume not completed
            return $false
        }
    }
}

# ============================================================================
# Find Next Step
# ============================================================================
Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  FCI Deployment Helper - Next Step Finder" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Environment:      $EnvironmentType" -ForegroundColor White
Write-Host "Current Node:     $CurrentNode" -ForegroundColor White
Write-Host "Primary Node:     $PrimaryNode" -ForegroundColor White
Write-Host ""

# Find first incomplete step
$nextStep = $null
$completedCount = 0

foreach ($step in $DeploymentSteps) {
    $completed = Test-StepCompleted -Step $step

    if ($completed) {
        $completedCount++
    }

    if (-not $completed -and -not $nextStep) {
        $nextStep = $step
        if (-not $ShowAll) {
            break  # Stop after finding first incomplete
        }
    }

    if ($ShowAll) {
        $status = if ($completed) { "[OK] DONE" } else { "[  ] TODO" }
        $color = if ($completed) { "Green" } else { "Gray" }
        $nodeInfo = if ($step.Node) { " (on $($step.Node))" } else { "" }
        Write-Host "$status Step $($step.ID): $($step.Desc)$nodeInfo" -ForegroundColor $color
    }
}

if (-not $nextStep) {
    Write-Host "[SUCCESS] All deployment steps completed!" -ForegroundColor Green
    Write-Host ""
    exit 0
}

# ============================================================================
# Show Next Step
# ============================================================================
Write-Host "----------------------------------------------------------------" -ForegroundColor Cyan
Write-Host "  NEXT STEP" -ForegroundColor Cyan
Write-Host "----------------------------------------------------------------" -ForegroundColor Cyan
Write-Host ""
Write-Host "Step $($nextStep.ID): $($nextStep.Desc)" -ForegroundColor Yellow
Write-Host ""
Write-Host "Script:     $($nextStep.Script)" -ForegroundColor White
Write-Host "Run on:     $($nextStep.Node)" -ForegroundColor White

if ($nextStep.NeedsReboot) {
    Write-Host "Reboot:     YES - Reboot required after this step" -ForegroundColor Yellow
}

if ($nextStep.Optional) {
    Write-Host "Optional:   This step can be skipped" -ForegroundColor Gray
}

Write-Host ""
Write-Host "Progress:   $completedCount / $($DeploymentSteps.Count) steps completed" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Execution Options
# ============================================================================
$scriptPath = Join-Path $ScriptRoot $nextStep.Script

if ($CurrentNode -eq $nextStep.Node) {
    Write-Host "[INFO] This step should run on THIS node ($CurrentNode)" -ForegroundColor Green
    Write-Host ""

    if (-not $AutoRun) {
        $runNow = Read-Host "Run this step now? (Y/N)"
    } else {
        $runNow = "Y"
    }

    if ($runNow -eq "Y" -or $runNow -eq "y") {
        Write-Host ""
        Write-Host "[RUNNING] Executing: $scriptPath" -ForegroundColor Cyan
        Write-Host ""

        $params = if ($nextStep.Params) { $nextStep.Params } else { @{} }

        & $scriptPath @params

        Write-Host ""
        Write-Host "[DONE] Step completed" -ForegroundColor Green
        Write-Host ""
        Write-Host "Run .\Run-NextStep.ps1 again to see next step" -ForegroundColor Cyan
    }
} else {
    Write-Host "[INFO] This step should run on: $($nextStep.Node)" -ForegroundColor Yellow
    Write-Host "[INFO] Current node: $CurrentNode" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "OPTIONS:" -ForegroundColor Cyan
    Write-Host "  1. RDP to $($nextStep.Node) and run: .\$($nextStep.Script)" -ForegroundColor White
    Write-Host "  2. Use remote execution (requires PSRemoting enabled)" -ForegroundColor White
    Write-Host ""

    $choice = Read-Host "Execute remotely via PSRemoting? (Y/N)"

    if ($choice -eq "Y" -or $choice -eq "y") {
        Write-Host ""

        # Check if using shared deployment folder
        if ($DeploymentShare -and $EnableRemoteExecution -eq "Yes") {
            Write-Host "[REMOTE] Using shared deployment folder method" -ForegroundColor Cyan
            Write-Host "[INFO] Share: $DeploymentShare" -ForegroundColor Gray
            Write-Host ""

            try {
                # Verify share is accessible
                if (-not (Test-Path $DeploymentShare)) {
                    throw "Deployment share not accessible: $DeploymentShare. Run Setup-RemoteExecution.ps1 first!"
                }

                # Execute from shared folder
                $params = if ($nextStep.Params) { $nextStep.Params } else { @{} }
                $remoteScriptPath = Join-Path $DeploymentShare $nextStep.Script

                Write-Host "[REMOTE] Executing on $($nextStep.Node)..." -ForegroundColor Cyan
                Write-Host "[REMOTE] Script: $remoteScriptPath" -ForegroundColor Gray
                Write-Host ""

                Invoke-Command -ComputerName $nextStep.Node -ScriptBlock {
                    param($deploymentShare, $scriptPath, $params)

                    # Change to deployment share (config.ini is here!)
                    Set-Location $deploymentShare

                    # Execute script
                    & $scriptPath @params

                } -ArgumentList $DeploymentShare, $nextStep.Script, $params

                Write-Host ""
                Write-Host "[DONE] Remote execution completed successfully" -ForegroundColor Green
            } catch {
                Write-Host ""
                Write-Host "[ERROR] Remote execution failed: $_" -ForegroundColor Red
                Write-Host ""
                Write-Host "[TROUBLESHOOTING]" -ForegroundColor Yellow
                Write-Host "  1. Run Setup-RemoteExecution.ps1 first:" -ForegroundColor White
                Write-Host "     .\Setup-RemoteExecution.ps1" -ForegroundColor Gray
                Write-Host ""
                Write-Host "  2. Ensure PSRemoting is enabled on $($nextStep.Node):" -ForegroundColor White
                Write-Host "     Enable-PSRemoting -Force" -ForegroundColor Gray
                Write-Host ""
                Write-Host "  3. Verify deployment share is accessible:" -ForegroundColor White
                Write-Host "     Test-Path $DeploymentShare" -ForegroundColor Gray
                Write-Host ""
                Write-Host "[FALLBACK] RDP to $($nextStep.Node) and run manually:" -ForegroundColor Yellow
                Write-Host "  cd $DeploymentShare" -ForegroundColor Gray
                Write-Host "  .\$($nextStep.Script)" -ForegroundColor Gray
            }
        } else {
            Write-Host "[ERROR] Remote execution not configured!" -ForegroundColor Red
            Write-Host ""
            Write-Host "[SOLUTION]" -ForegroundColor Yellow
            Write-Host "  1. Run Setup-RemoteExecution.ps1 to create shared deployment folder" -ForegroundColor White
            Write-Host "  2. Update config.ini:" -ForegroundColor White
            Write-Host "     [Environment]" -ForegroundColor Gray
            Write-Host "     EnableRemoteExecution=Yes" -ForegroundColor Gray
            Write-Host "     DeploymentShare=\\LAB-DC\FCIDeployment" -ForegroundColor Gray
            Write-Host ""
            Write-Host "[ALTERNATIVE] RDP to $($nextStep.Node) and run:" -ForegroundColor Cyan
            Write-Host "  cd $ScriptRoot" -ForegroundColor Gray
            Write-Host "  .\$($nextStep.Script)" -ForegroundColor Gray
        }
    }
}

Write-Host ""
