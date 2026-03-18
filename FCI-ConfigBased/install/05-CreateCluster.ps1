$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Windows Failover Cluster Creation" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Step 1: Checking prerequisites..." -ForegroundColor Yellow

$feature = Get-WindowsFeature -Name Failover-Clustering
if (-not $feature.Installed) {
    Write-Host "ERROR: Failover Clustering feature is not installed!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Please run first:" -ForegroundColor Yellow
    Write-Host "  .\05-InstallFailoverClustering.ps1" -ForegroundColor White
    exit 1
}
Write-Host "  [OK] Failover Clustering feature installed" -ForegroundColor Green

Write-Host "  Loading FailoverClusters module..." -ForegroundColor Yellow
try {
    Import-Module FailoverClusters -ErrorAction Stop
    Write-Host "  [OK] FailoverClusters module loaded" -ForegroundColor Green
} catch {
    Write-Host "  [ERROR] Cannot load FailoverClusters module!" -ForegroundColor Red
    Write-Host "  Error: $_" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Try installing PowerShell tools:" -ForegroundColor Yellow
    Write-Host "    Install-WindowsFeature -Name RSAT-Clustering-PowerShell" -ForegroundColor White
    exit 1
}

$ClusterName = $Config.Cluster.ClusterName
$ClusterIP = $Config.Cluster.ClusterIP
$Node1 = $Config.Nodes.Node1
$Node2 = $Config.Nodes.Node2
$DCName = $Config.DomainController.DCName
$PrimaryNode = Get-ConfigValue -Config $Config -Section "Nodes" -Key "PrimaryNode"

# ============================================================================
# NODE VALIDATION: Ensure this runs on Primary Node only
# ============================================================================
$currentNode = $env:COMPUTERNAME

if ($PrimaryNode -and $currentNode -ne $PrimaryNode) {
    Write-Host ""
    Write-Host "[ERROR] This script should run on the PRIMARY NODE only!" -ForegroundColor Red
    Write-Host ""
    Write-Host "  Current node:  $currentNode" -ForegroundColor Yellow
    Write-Host "  Primary node:  $PrimaryNode (from config.ini)" -ForegroundColor Green
    Write-Host ""
    Write-Host "  Creating the cluster should be done from ONE node only." -ForegroundColor White
    Write-Host "  The other node will automatically join during cluster creation." -ForegroundColor White
    Write-Host ""
    Write-Host "  Please run this script on: $PrimaryNode" -ForegroundColor Cyan
    Write-Host ""

    $override = Read-Host "Override and continue anyway? (Type 'FORCE' to override)"
    if ($override -ne 'FORCE') {
        Write-Host "[INFO] Operation cancelled - run on $PrimaryNode instead" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "[WARNING] Overriding node validation!" -ForegroundColor Yellow
    Write-Host ""
}

Write-Host ""
Write-Host "Step 2: Creating Windows Failover Cluster..." -ForegroundColor Yellow
Write-Host "  Cluster Name: $ClusterName" -ForegroundColor White
Write-Host "  Cluster IP: $ClusterIP" -ForegroundColor White
Write-Host "  Nodes: $Node1, $Node2" -ForegroundColor White
Write-Host ""

try {
    $cluster = New-Cluster -Name $ClusterName -StaticAddress $ClusterIP -Node $Node1,$Node2 -NoStorage -ErrorAction Stop
    Write-Host "  [OK] Cluster created successfully!" -ForegroundColor Green
} catch {
    Write-Host "  [ERROR] Failed to create cluster: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Step 3: Configuring Quorum Witness..." -ForegroundColor Yellow

# Read quorum configuration from config.ini
$QuorumType = Get-ConfigValue -Config $Config -Section "Quorum" -Key "QuorumType"
Write-Host "  Quorum Type: $QuorumType" -ForegroundColor White

if ($QuorumType -eq "NodeAndFileShareMajority") {
    # Configure File Share Witness
    $WitnessShare = "\\$DCName\$ClusterName-Witness"
    Write-Host "  Witness Share: $WitnessShare" -ForegroundColor White

    try {
        Set-ClusterQuorum -FileShareWitness $WitnessShare -ErrorAction Stop | Out-Null
        Write-Host "  [OK] File Share Witness configured" -ForegroundColor Green
    } catch {
        Write-Host "  [WARNING] Failed to configure File Share Witness: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "  [INFO] You can configure it manually later with: Set-ClusterQuorum -FileShareWitness $WitnessShare" -ForegroundColor Cyan
    }
} elseif ($QuorumType -eq "NodeAndDiskMajority") {
    # Disk Witness will be configured later in 06-AddSharedDisks.ps1
    Write-Host "  [INFO] Disk Witness will be configured when adding shared disks" -ForegroundColor Cyan
    Write-Host "  [INFO] Run 06-AddSharedDisks.ps1 to add witness disk and configure quorum" -ForegroundColor Cyan
} elseif ($QuorumType -eq "CloudWitness") {
    # Cloud Witness configuration (Azure)
    $accountName = Get-ConfigValue -Config $Config -Section "Quorum" -Key "CloudWitnessAccountName"
    $accountKey = Get-ConfigValue -Config $Config -Section "Quorum" -Key "CloudWitnessKey"

    if (-not $accountName -or -not $accountKey) {
        Write-Host "  [WARNING] CloudWitnessAccountName or CloudWitnessKey not specified in config.ini!" -ForegroundColor Yellow
        Write-Host "  [INFO] You can configure it manually later with:" -ForegroundColor Cyan
        Write-Host "    Set-ClusterQuorum -CloudWitness -AccountName <name> -AccessKey <key>" -ForegroundColor Gray
        Write-Host "  [INFO] Or run: .\optional\ConfigureQuorum.ps1" -ForegroundColor Cyan
    } else {
        Write-Host "  Cloud Witness Account: $accountName" -ForegroundColor White
        try {
            Set-ClusterQuorum -CloudWitness -AccountName $accountName -AccessKey $accountKey -ErrorAction Stop | Out-Null
            Write-Host "  [OK] Cloud Witness configured successfully!" -ForegroundColor Green
        } catch {
            Write-Host "  [WARNING] Failed to configure Cloud Witness: $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host "  [INFO] You can configure it manually later with:" -ForegroundColor Cyan
            Write-Host "    .\optional\ConfigureQuorum.ps1" -ForegroundColor Gray
        }
    }
} else {
    Write-Host "  [WARNING] Unknown QuorumType: $QuorumType" -ForegroundColor Yellow
    Write-Host "  [INFO] Using default cluster quorum configuration" -ForegroundColor Cyan
}
Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Cluster Created Successfully!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "Cluster Information:" -ForegroundColor Cyan
Write-Host "  Name: $ClusterName" -ForegroundColor White
Write-Host "  IP: $ClusterIP" -ForegroundColor White
Write-Host "  Nodes: $Node1, $Node2" -ForegroundColor White
if ($QuorumType -eq "NodeAndFileShareMajority") {
    Write-Host "  Quorum: File Share Witness" -ForegroundColor White
} elseif ($QuorumType -eq "NodeAndDiskMajority") {
    Write-Host "  Quorum: Disk Witness (to be configured in 06-AddSharedDisks.ps1)" -ForegroundColor Yellow
} else {
    Write-Host "  Quorum: $QuorumType" -ForegroundColor White
}
Write-Host ""
Write-Host '[VERIFICATION COMMANDS]:' -ForegroundColor Cyan
Write-Host "  Get-Cluster" -ForegroundColor White
Write-Host "  Get-ClusterNode" -ForegroundColor White
Write-Host "  Get-ClusterQuorum" -ForegroundColor White
Write-Host "  Get-ClusterResource" -ForegroundColor White
Write-Host ""
Write-Host '[NEXT STEPS]:' -ForegroundColor Yellow
Write-Host "  1. Add shared disks to cluster (on SQLNODE1):" -ForegroundColor White
Write-Host "     .\06-AddSharedDisks.ps1" -ForegroundColor Cyan
Write-Host ""
Write-Host "  2. CRITICAL: Grant CNO permissions (on DC):" -ForegroundColor Red
Write-Host "     cd ..\dc" -ForegroundColor Cyan
Write-Host "     .\06-GrantCNO-CreateComputerObjects.ps1" -ForegroundColor Cyan
Write-Host "     (Required for SQL FCI installation!)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  3. Install SQL Server FCI on first node:" -ForegroundColor White
Write-Host "     .\07-InstallFCI.ps1 (on SQLNODE1)" -ForegroundColor Cyan
Write-Host ""
Write-Host "  4. Add second node to FCI:" -ForegroundColor White
Write-Host "     .\08-AddNodeToFCI.ps1 (on SQLNODE2)" -ForegroundColor Cyan
Write-Host ""
