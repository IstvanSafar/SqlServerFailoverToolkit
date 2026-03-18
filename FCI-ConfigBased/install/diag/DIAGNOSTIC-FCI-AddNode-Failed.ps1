# ============================================================================
# DIAGNOSTIC: SQL Server FCI AddNode Failure
# ============================================================================
# Diagnoses "Object reference not set to an instance of an object" error
# when adding Node2 to SQL FCI
# ============================================================================

$ErrorActionPreference = "Continue"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSTIC: FCI AddNode Failure" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$currentNode = $env:COMPUTERNAME
Write-Host "[INFO] Current Node: $currentNode" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 1: Cluster Status
# ============================================================================

Write-Host "[STEP 1] Cluster Status" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    Import-Module FailoverClusters -ErrorAction Stop
    $cluster = Get-Cluster -ErrorAction Stop
    Write-Host "[OK] Cluster: $($cluster.Name)" -ForegroundColor Green
    Write-Host ""

    $nodes = Get-ClusterNode
    Write-Host "Cluster Nodes:" -ForegroundColor Cyan
    $nodes | Format-Table Name, State, NodeWeight -AutoSize
    Write-Host ""

} catch {
    Write-Host "[ERROR] Cannot access cluster: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 2: FCI Detection
# ============================================================================

Write-Host "[STEP 2] SQL Server FCI Detection" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

# Get SQL Server cluster groups
$sqlGroups = Get-ClusterGroup | Where-Object {
    $_.GroupType -eq 'Unknown' -or
    $_.Name -like '*SQL*' -or
    (Get-ClusterResource -Name "$($_.Name)*" -ErrorAction SilentlyContinue |
     Where-Object {$_.ResourceType -like 'SQL*'})
}

if ($sqlGroups) {
    Write-Host "[OK] Found SQL Server FCI Group(s):" -ForegroundColor Green
    $sqlGroups | Format-Table Name, State, OwnerNode -AutoSize
    Write-Host ""
} else {
    Write-Host "[ERROR] No SQL Server FCI found in cluster!" -ForegroundColor Red
    Write-Host "[ERROR] The first node (CreateFCI) must be installed successfully before AddNode!" -ForegroundColor Red
    Write-Host ""
    Write-Host "[ACTION] On Node1, run:" -ForegroundColor Yellow
    Write-Host "  .\07-InstallFCI.ps1" -ForegroundColor White
    Write-Host ""
    exit 1
}

# ============================================================================
# STEP 3: FCI Network Name (Virtual Computer Object)
# ============================================================================

Write-Host "[STEP 3] FCI Virtual Network Name" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$networkNameResources = Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Network Name'}

if ($networkNameResources) {
    Write-Host "Network Name Resources:" -ForegroundColor Cyan
    Write-Host ""

    foreach ($res in $networkNameResources) {
        $dnsName = (Get-ClusterParameter -InputObject $res -Name DnsName -ErrorAction SilentlyContinue).Value
        $name = (Get-ClusterParameter -InputObject $res -Name Name -ErrorAction SilentlyContinue).Value

        $isFCI = $false
        # Check if this Network Name belongs to SQL FCI group
        if ($sqlGroups.Name -contains $res.OwnerGroup) {
            $isFCI = $true
        }

        $color = if ($isFCI) { "Green" } else { "Gray" }
        $tag = if ($isFCI) { "SQL FCI VNN" } else { "Other" }

        Write-Host "  [$tag]" -ForegroundColor $color -NoNewline
        Write-Host " $($res.Name)" -ForegroundColor White
        Write-Host "      Resource Group: $($res.OwnerGroup)" -ForegroundColor Gray
        Write-Host "      DNS Name:       $dnsName" -ForegroundColor Gray
        Write-Host "      State:          $($res.State)" -ForegroundColor $(if($res.State -eq 'Online'){"Green"}else{"Red"})
        Write-Host "      Owner Node:     $($res.OwnerNode)" -ForegroundColor Gray
        Write-Host ""

        if ($isFCI) {
            $fciName = $name
            $fciDnsName = $dnsName
            $fciState = $res.State
            $fciOwner = $res.OwnerNode
        }
    }
} else {
    Write-Host "[ERROR] No Network Name resources found!" -ForegroundColor Red
    Write-Host ""
}

# ============================================================================
# STEP 4: SQL Server Resources
# ============================================================================

Write-Host "[STEP 4] SQL Server Resources" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlResources = Get-ClusterResource | Where-Object {
    $_.ResourceType -like 'SQL*'
}

if ($sqlResources) {
    Write-Host "SQL Resources:" -ForegroundColor Cyan
    $sqlResources | Format-Table Name, ResourceType, State, OwnerNode, OwnerGroup -AutoSize
    Write-Host ""
} else {
    Write-Host "[ERROR] No SQL Server resources found!" -ForegroundColor Red
    Write-Host "[ERROR] FCI installation on Node1 did not complete successfully!" -ForegroundColor Red
    Write-Host ""
}

# ============================================================================
# STEP 5: SQL Server Services (Local Node)
# ============================================================================

Write-Host "[STEP 5] SQL Server Services on $currentNode" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$sqlServices = Get-Service | Where-Object {$_.Name -like 'MSSQL*' -or $_.Name -like 'SQLAgent*'}

if ($sqlServices) {
    Write-Host "SQL Services on $currentNode :" -ForegroundColor Cyan
    $sqlServices | Format-Table Name, Status, StartType -AutoSize
    Write-Host ""
} else {
    Write-Host "[INFO] No SQL Server services found on $currentNode" -ForegroundColor Yellow
    Write-Host "[INFO] This is expected if this is Node2 and AddNode has not yet succeeded" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 6: FCI IP Address
# ============================================================================

Write-Host "[STEP 6] FCI IP Address" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$ipResources = Get-ClusterResource | Where-Object {$_.ResourceType -eq 'IP Address'}

foreach ($ip in $ipResources) {
    $isFCI = ($sqlGroups.Name -contains $ip.OwnerGroup)

    if ($isFCI) {
        $address = (Get-ClusterParameter -InputObject $ip -Name Address -ErrorAction SilentlyContinue).Value
        $subnet = (Get-ClusterParameter -InputObject $ip -Name SubnetMask -ErrorAction SilentlyContinue).Value
        $network = (Get-ClusterParameter -InputObject $ip -Name Network -ErrorAction SilentlyContinue).Value

        Write-Host "[SQL FCI IP]" -ForegroundColor Green
        Write-Host "  Resource:    $($ip.Name)" -ForegroundColor White
        Write-Host "  IP Address:  $address" -ForegroundColor White
        Write-Host "  Subnet Mask: $subnet" -ForegroundColor White
        Write-Host "  Network:     $network" -ForegroundColor White
        Write-Host "  State:       $($ip.State)" -ForegroundColor $(if($ip.State -eq 'Online'){"Green"}else{"Red"})
        Write-Host ""

        $fciIP = $address
        $fciSubnet = $subnet
        $fciNetwork = $network
    }
}

# ============================================================================
# STEP 7: Cluster Disks (for FCI)
# ============================================================================

Write-Host "[STEP 7] Cluster Disks" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$clusterDisks = Get-ClusterResource | Where-Object {$_.ResourceType -eq 'Physical Disk'}

if ($clusterDisks) {
    Write-Host "Cluster Disks:" -ForegroundColor Cyan
    $clusterDisks | Format-Table Name, State, OwnerNode, OwnerGroup -AutoSize
    Write-Host ""
} else {
    Write-Host "[WARNING] No cluster disks found!" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 8: Diagnosis Summary
# ============================================================================

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DIAGNOSIS SUMMARY" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

$issues = @()
$warnings = @()

# Check 1: FCI exists
if (-not $sqlGroups) {
    $issues += "No SQL Server FCI found in cluster"
}

# Check 2: FCI Network Name online
if ($fciState -ne 'Online') {
    $issues += "FCI Network Name is NOT online (State: $fciState)"
}

# Check 3: SQL Resources exist
if ($sqlResources.Count -eq 0) {
    $issues += "No SQL Server resources found (FCI not installed?)"
}

# Check 4: FCI IP online
$fciIPResource = Get-ClusterResource | Where-Object {
    $_.ResourceType -eq 'IP Address' -and
    $sqlGroups.Name -contains $_.OwnerGroup
}

if ($fciIPResource -and $fciIPResource.State -ne 'Online') {
    $issues += "FCI IP Address is NOT online"
}

# Display results
if ($issues.Count -eq 0) {
    Write-Host "[OK] FCI appears to be correctly configured!" -ForegroundColor Green
    Write-Host ""
    Write-Host "FCI Configuration:" -ForegroundColor Cyan
    Write-Host "  FCI Name:    $fciName" -ForegroundColor White
    Write-Host "  DNS Name:    $fciDnsName" -ForegroundColor White
    Write-Host "  IP Address:  $fciIP" -ForegroundColor White
    Write-Host "  Network:     $fciNetwork" -ForegroundColor White
    Write-Host "  Owner Node:  $fciOwner" -ForegroundColor White
    Write-Host ""

    Write-Host "[NEXT STEPS for AddNode]:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "On Node2, run:" -ForegroundColor White
    Write-Host "  .\07-InstallFCI.ps1" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Ensure the command uses:" -ForegroundColor Yellow
    Write-Host "  /FAILOVERCLUSTERNETWORKNAME=$fciName" -ForegroundColor White
    Write-Host "  /FAILOVERCLUSTERIPADDRESSES=IPv4;$fciIP;$fciNetwork;$fciSubnet" -ForegroundColor White
    Write-Host ""

} else {
    Write-Host "[ERRORS FOUND]:" -ForegroundColor Red
    Write-Host ""
    foreach ($issue in $issues) {
        Write-Host "  ❌ $issue" -ForegroundColor Red
    }
    Write-Host ""

    Write-Host "[RESOLUTION]:" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "1. Ensure FCI is successfully installed on Node1 FIRST!" -ForegroundColor White
    Write-Host "   Run on Node1:" -ForegroundColor Cyan
    Write-Host "     .\07-InstallFCI.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "2. Verify FCI is online:" -ForegroundColor White
    Write-Host "     Get-ClusterGroup | Where-Object {`$_.Name -like '*SQL*'}" -ForegroundColor Gray
    Write-Host ""
    Write-Host "3. Then retry AddNode on Node2" -ForegroundColor White
    Write-Host ""
}

Write-Host ""
