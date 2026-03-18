<#
.SYNOPSIS
    Installs SQL Server Failover Cluster Instance (FCI)

.DESCRIPTION
    Automates SQL Server FCI installation on cluster nodes:
    - Phase 1: Run on Node1 - Creates FCI (setup.exe /ACTION=InstallFailoverCluster)
    - Phase 2: Run on Node2 - Adds node to FCI (setup.exe /ACTION=AddNode)

.PARAMETER Phase
    Installation phase: "CreateFCI" (Node1) or "AddNode" (Node2)

.PARAMETER WhatIf
    Test mode - generates and displays the setup command without executing it.
    Includes validation checks for config issues (passwords, paths, etc.)

.EXAMPLE
    # Test command generation (dry run):
    .\07-InstallFCI.ps1 -Phase CreateFCI -WhatIf

.EXAMPLE
    # On Node1 (creates FCI):
    .\07-InstallFCI.ps1 -Phase CreateFCI

.EXAMPLE
    # On Node2 (adds node to FCI):
    .\07-InstallFCI.ps1 -Phase AddNode

.EXAMPLE
    # Test AddNode phase:
    .\07-InstallFCI.ps1 -Phase AddNode -WhatIf

.NOTES
    Prerequisites:
    - Windows Failover Cluster created (07-CreateCluster.ps1)
    - Shared disk added to cluster (02-InitializeSharedStorage.ps1)
    - SQL Server Enterprise installation media accessible
    - Run as Domain Administrator

    Use -WhatIf to validate configuration before production deployment
#>

[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("CreateFCI", "AddNode")]
    [string]$Phase
)

$ErrorActionPreference = "Stop"

# Import config
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force
$Config = Get-Config

# ============================================================================
# WhatIf Mode: Skip infrastructure checks and require Phase parameter
# ============================================================================
if ($WhatIfPreference -and -not $Phase) {
    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "  WHAT-IF MODE: Test Setup Command Generation" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[ERROR] -Phase parameter is required in WhatIf mode" -ForegroundColor Red
    Write-Host ""
    Write-Host "Usage:" -ForegroundColor Yellow
    Write-Host "  .\07-InstallFCI.ps1 -Phase CreateFCI -WhatIf" -ForegroundColor White
    Write-Host "  .\07-InstallFCI.ps1 -Phase AddNode -WhatIf" -ForegroundColor White
    Write-Host ""
    exit 1
}

# ============================================================================
# Auto-detect Phase if not specified (skip in WhatIf mode)
# ============================================================================
if (-not $Phase) {
    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "  Auto-Detecting Installation Phase" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""

    $currentNode = $env:COMPUTERNAME
    $fciName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
    $instanceName = Get-ConfigValue -Config $Config -Section "FCI" -Key "InstanceName"

    Write-Host "[INFO] Current Node: $currentNode" -ForegroundColor Cyan
    Write-Host "[INFO] FCI Name: $fciName" -ForegroundColor Cyan
    Write-Host ""

    # Check if FCI cluster group exists
    Write-Host "[INFO] Checking if FCI already exists..." -ForegroundColor Cyan

    try {
        Import-Module FailoverClusters -ErrorAction Stop

        $fciGroupName = if ($instanceName -eq "MSSQLSERVER") {
            "SQL Server (MSSQLSERVER)"
        } else {
            "SQL Server ($instanceName)"
        }

        $fciGroup = Get-ClusterGroup -Name $fciGroupName -ErrorAction SilentlyContinue

        if ($fciGroup) {
            Write-Host "[DETECTED] FCI already exists: $fciGroupName" -ForegroundColor Yellow
            Write-Host "[DETECTED] Owner Node: $($fciGroup.OwnerNode)" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "[AUTO-SELECT] Phase = AddNode" -ForegroundColor Green
            Write-Host "[REASON] FCI exists, adding this node to existing FCI" -ForegroundColor Gray
            $Phase = "AddNode"
        } else {
            Write-Host "[DETECTED] FCI does not exist yet" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "[AUTO-SELECT] Phase = CreateFCI" -ForegroundColor Green
            Write-Host "[REASON] First node, creating new FCI" -ForegroundColor Gray
            $Phase = "CreateFCI"
        }

    } catch {
        Write-Host "[WARNING] Cannot check cluster, assuming CreateFCI" -ForegroundColor Yellow
        Write-Host "[REASON] Failover Clustering module not available or cluster not created yet" -ForegroundColor Gray
        $Phase = "CreateFCI"
    }

    Write-Host ""
    Write-Host "Press ENTER to continue with Phase: $Phase (or CTRL+C to cancel)" -ForegroundColor Yellow
    Read-Host
}

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server FCI Installation - $Phase" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

if ($WhatIfPreference) {
    Write-Host "[MODE] What-If: Skipping infrastructure checks" -ForegroundColor Yellow
    Write-Host "[INFO] Only generating setup command and validating configuration" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# NODE VALIDATION: Check node assignment for CreateFCI phase (skip in WhatIf)
# ============================================================================
if (-not $WhatIfPreference) {
    $currentNode = $env:COMPUTERNAME
    $PrimaryNode = Get-ConfigValue -Config $Config -Section "Nodes" -Key "PrimaryNode"
    $Node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
    $Node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"

if ($Phase -eq "CreateFCI") {
    if ($PrimaryNode -and $currentNode -ne $PrimaryNode) {
        Write-Host ""
        Write-Host "[WARNING] CreateFCI should typically run on the PRIMARY NODE!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  Current node:  $currentNode" -ForegroundColor Yellow
        Write-Host "  Primary node:  $PrimaryNode (from config.ini)" -ForegroundColor Green
        Write-Host ""
        Write-Host "  CreateFCI should run on the same node that initialized storage" -ForegroundColor White
        Write-Host "  and created the cluster ($PrimaryNode)." -ForegroundColor White
        Write-Host ""

        $override = Read-Host "Continue on $currentNode anyway? [y/N]"
        if ($override -ne 'y' -and $override -ne 'Y') {
            Write-Host "[INFO] Operation cancelled - run on $PrimaryNode instead" -ForegroundColor Yellow
            exit 1
        }
        Write-Host "[WARNING] Continuing on $currentNode (non-primary node)" -ForegroundColor Yellow
        Write-Host ""
    }
} elseif ($Phase -eq "AddNode") {
    if ($PrimaryNode -and $currentNode -eq $PrimaryNode) {
        Write-Host ""
        Write-Host "[WARNING] AddNode is running on the PRIMARY NODE!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  Current node:  $currentNode" -ForegroundColor Yellow
        Write-Host "  Primary node:  $PrimaryNode (from config.ini)" -ForegroundColor Green
        Write-Host ""
        Write-Host "  AddNode should run on SECONDARY nodes only ($Node2)," -ForegroundColor White
        Write-Host "  not on the primary node that created the FCI." -ForegroundColor White
        Write-Host ""

        $override = Read-Host "Continue anyway? [y/N]"
        if ($override -ne 'y' -and $override -ne 'Y') {
            Write-Host "[INFO] Operation cancelled - run on secondary node instead" -ForegroundColor Yellow
            exit 1
        }
        Write-Host "[WARNING] Continuing on primary node" -ForegroundColor Yellow
        Write-Host ""
    }
}

# ============================================================================
# CLUSTER VALIDATION TEST (Production Best Practice)
# ============================================================================
if ($Phase -eq "CreateFCI") {
    Write-Host "`n[BEST PRACTICE] Cluster Validation Test" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[INFO] Microsoft Support requires cluster validation report for FCI issues" -ForegroundColor Cyan
    Write-Host ""

    # Check if validation report already exists
    # Note: Windows creates .htm files (not .html)
    $recentReports = Get-ChildItem "C:\Windows\Cluster\Reports\Validation*.htm*" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-7) } |
        Sort-Object LastWriteTime -Descending

    if ($recentReports) {
        Write-Host "[INFO] Found recent validation report:" -ForegroundColor Yellow
        Write-Host "  File: $($recentReports[0].Name)" -ForegroundColor White
        Write-Host "  Date: $($recentReports[0].LastWriteTime)" -ForegroundColor White
        Write-Host ""

        $runValidation = Read-Host "Run validation test again? [y/N] (takes 10-15 minutes)"
        $skipValidation = ($runValidation -ne 'y' -and $runValidation -ne 'Y')
    } else {
        Write-Host "[WARNING] No recent validation report found!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[RECOMMENDATION] Run cluster validation test:" -ForegroundColor Cyan
        Write-Host "  - Required for Microsoft Support" -ForegroundColor White
        Write-Host "  - Verifies cluster health" -ForegroundColor White
        Write-Host "  - Takes 10-15 minutes" -ForegroundColor White
        Write-Host ""

        $runValidation = Read-Host "Run cluster validation test now? [Y/n]"
        $skipValidation = ($runValidation -eq 'n' -or $runValidation -eq 'N')
    }

    if (-not $skipValidation) {
        Write-Host ""
        Write-Host "[RUNNING] Cluster Validation Test..." -ForegroundColor Yellow
        Write-Host "[INFO] This will take 10-15 minutes, please wait..." -ForegroundColor Cyan
        Write-Host ""

        $node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
        $node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"

        try {
            # Run validation test
            $validationResult = Test-Cluster -Node $node1,$node2 -ErrorAction Stop

            Write-Host ""
            Write-Host "[OK] Cluster validation completed!" -ForegroundColor Green
            Write-Host ""

            # Find the latest validation report
            # Note: Windows creates .htm files (not .html)
            $latestReport = Get-ChildItem "C:\Windows\Cluster\Reports\Validation*.htm*" -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending |
                Select-Object -First 1

            if ($latestReport) {
                # Backup ALL cluster reports (not just validation report)
                $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
                $reportsBackupDir = "$RootDir\ClusterReports_$timestamp"

                Write-Host "[INFO] Backing up ALL cluster reports..." -ForegroundColor Cyan

                try {
                    # Create backup directory
                    New-Item -ItemType Directory -Path $reportsBackupDir -Force | Out-Null

                    # Copy ALL files from C:\Windows\Cluster\Reports
                    $clusterReportsPath = "C:\Windows\Cluster\Reports"
                    $reportFiles = Get-ChildItem -Path $clusterReportsPath -File -ErrorAction SilentlyContinue

                    if ($reportFiles) {
                        foreach ($file in $reportFiles) {
                            Copy-Item -Path $file.FullName -Destination $reportsBackupDir -Force -ErrorAction SilentlyContinue
                        }

                        Write-Host "[OK] Backed up $($reportFiles.Count) cluster report file(s)" -ForegroundColor Green
                        Write-Host ""
                    }

                    Write-Host "[INFO] Cluster Reports Backup:" -ForegroundColor Cyan
                    Write-Host "  Original:  $clusterReportsPath" -ForegroundColor White
                    Write-Host "  Backup:    $reportsBackupDir" -ForegroundColor White
                    Write-Host "  Files:     $($reportFiles.Count)" -ForegroundColor White
                    Write-Host ""
                    Write-Host "[IMPORTANT] Save these reports for:" -ForegroundColor Yellow
                    Write-Host "  - Microsoft Support troubleshooting" -ForegroundColor White
                    Write-Host "  - Cluster health baseline documentation" -ForegroundColor White
                    Write-Host "  - Post-deployment verification" -ForegroundColor White
                    Write-Host ""

                } catch {
                    Write-Host "[WARNING] Could not backup all reports: $($_.Exception.Message)" -ForegroundColor Yellow
                    Write-Host ""
                }

                # Ask if user wants to view validation report
                $viewReport = Read-Host "Open validation report now? [y/N]"
                if ($viewReport -eq 'y' -or $viewReport -eq 'Y') {
                    Start-Process $latestReport.FullName
                    Write-Host "[INFO] Press ENTER to continue with SQL FCI installation..." -ForegroundColor Cyan
                    Read-Host
                }
            }

        } catch {
            Write-Host ""
            Write-Host "[WARNING] Cluster validation test failed or had warnings!" -ForegroundColor Yellow
            Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
            Write-Host ""
            Write-Host "[OPTIONS]:" -ForegroundColor Cyan
            Write-Host "  1. Check validation report for details" -ForegroundColor White
            Write-Host "  2. Fix issues and re-run validation" -ForegroundColor White
            Write-Host "  3. Continue anyway (not recommended for production)" -ForegroundColor White
            Write-Host ""

            $continue = Read-Host "Continue with SQL FCI installation anyway? [y/N]"
            if ($continue -ne 'y' -and $continue -ne 'Y') {
                Write-Host ""
                Write-Host "[ABORTED] Fix cluster issues and re-run this script" -ForegroundColor Yellow
                exit 1
            }
        }
    } else {
        Write-Host ""
        Write-Host "[SKIPPED] Cluster validation test" -ForegroundColor Yellow
        Write-Host "[WARNING] Microsoft Support may require validation report!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[INFO] You can run validation manually later:" -ForegroundColor Cyan
        Write-Host "  Test-Cluster -Node $node1,$node2" -ForegroundColor White
        Write-Host ""
    }
}

} # End of: if (-not $WhatIfPreference) - Skip infrastructure checks

# ============================================================================
# Extract config values (runs in both normal and WhatIf modes)
# ============================================================================
$fciName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$fciIP = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIIP"
$instanceName = Get-ConfigValue -Config $Config -Section "FCI" -Key "InstanceName"
$subnetMask = Get-ConfigValue -Config $Config -Section "Network" -Key "SubnetMask" -Default "255.255.255.0"
$sqlMediaPath = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLMediaPath"
$sqlEdition = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SQLEdition" -Default "Developer"
$productKey = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "ProductKey" -Default ""
$sqlAdminGroup = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "SQLAdminGroup"
$sharedDataPath = Get-ConfigValue -Config $Config -Section "Backup" -Key "SharedDataPath"
$sharedLogPath = Get-ConfigValue -Config $Config -Section "Backup" -Key "SharedLogPath"
$sharedTempDBPath = Get-ConfigValue -Config $Config -Section "Backup" -Key "SharedTempDBPath"
$sharedBackupPath = Get-ConfigValue -Config $Config -Section "Backup" -Key "SharedBackupPath"

# TempDB log path - DEFAULT: SharedLogPath (all SQL logs go to L:\SQLLog)
# Can be overridden with explicit SharedTempDBLogPath config
$sharedTempDBLogPath = Get-ConfigValue -Config $Config -Section "Backup" -Key "SharedTempDBLogPath" -Default $sharedLogPath

$collation = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "Collation" -Default "Latin1_General_CI_AS"

# TempDB config
$tempDBFileCount = Get-ConfigValue -Config $Config -Section "TempDB" -Key "FileCount" -Default 8
$tempDBFileSize = Get-ConfigValue -Config $Config -Section "TempDB" -Key "FileSize" -Default 1024
$tempDBFileGrowth = Get-ConfigValue -Config $Config -Section "TempDB" -Key "FileGrowth" -Default 512
$tempDBLogFileSize = Get-ConfigValue -Config $Config -Section "TempDB" -Key "LogFileSize" -Default 512
$tempDBLogFileGrowth = Get-ConfigValue -Config $Config -Section "TempDB" -Key "LogFileGrowth" -Default 256

# ============================================================================
# SERVICE ACCOUNT CONFIGURATION (supports gMSA and Standard accounts)
# ============================================================================
$AccountType = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "AccountType" -Default "Standard"
$DomainNetBIOS = Get-ConfigValue -Config $Config -Section "General" -Key "DomainNetBIOS"

if (-not $WhatIfPreference) {
    # Normal mode: full validation
if ($AccountType -eq "gMSA") {
    # Group Managed Service Account
    $gMSAName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSAName"
    $sqlSvcAccount = "$DomainNetBIOS\$gMSAName$"  # gMSA requires $ at the end
    $sqlSvcPassword = ""  # gMSA doesn't require password (auto-managed)

    Write-Host "[INFO] Using Group Managed Service Account (gMSA)" -ForegroundColor Cyan
    Write-Host "  Account: $sqlSvcAccount" -ForegroundColor White
    Write-Host "  Password: (auto-managed by Active Directory)" -ForegroundColor Gray
    Write-Host ""

    # ========================================================================
    # CRITICAL: Verify gMSA is installed on this node
    # ========================================================================
    Write-Host "[CRITICAL] Checking if gMSA is installed on this node..." -ForegroundColor Yellow
    Write-Host ""

    try {
        Import-Module ActiveDirectory -ErrorAction Stop

        # Test if gMSA can be retrieved on this machine
        $gMSATest = Test-ADServiceAccount -Identity $gMSAName -ErrorAction Stop

        if ($gMSATest) {
            Write-Host "[OK] gMSA is installed and working on this node" -ForegroundColor Green
            Write-Host ""
        } else {
            Write-Host "[ERROR] gMSA is NOT installed on this node!" -ForegroundColor Red
            Write-Host ""
            Write-Host "[ACTION REQUIRED] Install gMSA on this node:" -ForegroundColor Yellow
            Write-Host "  1. Run on this node: Install-ADServiceAccount -Identity $gMSAName" -ForegroundColor White
            Write-Host "  2. Verify: Test-ADServiceAccount -Identity $gMSAName" -ForegroundColor White
            Write-Host "  3. Re-run this script" -ForegroundColor White
            Write-Host ""

            $installNow = Read-Host "Install gMSA now on this node? [Y/n]"
            if ($installNow -ne 'n' -and $installNow -ne 'N') {
                try {
                    Write-Host "[INFO] Installing gMSA on this node..." -ForegroundColor Cyan
                    Install-ADServiceAccount -Identity $gMSAName -ErrorAction Stop
                    Write-Host "[OK] gMSA installed successfully" -ForegroundColor Green
                    Write-Host ""

                    # Verify installation
                    $verifyTest = Test-ADServiceAccount -Identity $gMSAName -ErrorAction Stop
                    if ($verifyTest) {
                        Write-Host "[OK] gMSA verification successful" -ForegroundColor Green
                        Write-Host ""
                    } else {
                        Write-Host "[ERROR] gMSA verification failed after installation!" -ForegroundColor Red
                        Write-Host "[INFO] This may be a permission or replication issue" -ForegroundColor Yellow
                        Write-Host ""
                        exit 1
                    }
                } catch {
                    Write-Host "[ERROR] Failed to install gMSA: $($_.Exception.Message)" -ForegroundColor Red
                    Write-Host ""
                    exit 1
                }
            } else {
                Write-Host "[ERROR] Cannot continue without gMSA installation" -ForegroundColor Red
                exit 1
            }
        }

    } catch {
        Write-Host "[WARNING] Could not verify gMSA installation: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "[INFO] This may be normal if ActiveDirectory module is not available" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "[IMPORTANT] Ensure gMSA is installed on ALL cluster nodes before SQL installation:" -ForegroundColor Yellow
        Write-Host "  Install-ADServiceAccount -Identity $gMSAName" -ForegroundColor White
        Write-Host "  Test-ADServiceAccount -Identity $gMSAName" -ForegroundColor White
        Write-Host ""

        $continue = Read-Host "Continue anyway? [y/N]"
        if ($continue -ne 'y' -and $continue -ne 'Y') {
            exit 1
        }
    }

} elseif ($AccountType -eq "Standard") {
    # Standard Domain Account
    $StandardAccountName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountName"
    $StandardAccountPassword = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountPassword"
    $sqlSvcAccount = "$DomainNetBIOS\$StandardAccountName"

    # For Standard accounts, we need to pass the password
    # Validate password is configured
    if ($StandardAccountPassword -eq "YourPasswordHere" -or [string]::IsNullOrWhiteSpace($StandardAccountPassword)) {
        Write-Host "[ERROR] SQL Service password not configured in config.ini" -ForegroundColor Red
        Write-Host "Edit [ServiceAccounts].StandardAccountPassword" -ForegroundColor Yellow
        exit 1
    }

    $sqlSvcPassword = $StandardAccountPassword

    Write-Host "[INFO] Using Standard Domain Account" -ForegroundColor Cyan
    Write-Host "  Account: $sqlSvcAccount (no $ sign for Standard accounts)" -ForegroundColor White
    Write-Host "  Password: ********" -ForegroundColor Gray
    Write-Host ""

} else {
    Write-Host "[ERROR] Invalid AccountType: '$AccountType' (must be 'gMSA' or 'Standard')" -ForegroundColor Red
    Write-Host "Edit [ServiceAccounts].AccountType in config.ini" -ForegroundColor Yellow
    exit 1
}

} else {
    # WhatIf mode: use config values without validation
    if ($AccountType -eq "gMSA") {
        $gMSAName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "gMSAName"
        $sqlSvcAccount = "$DomainNetBIOS\$gMSAName$"
        $sqlSvcPassword = ""
        Write-Host "[INFO] Using gMSA Account (WhatIf mode - no validation)" -ForegroundColor Cyan
        Write-Host "  Account: $sqlSvcAccount" -ForegroundColor White
        Write-Host ""
    } else {
        $StandardAccountName = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountName"
        $StandardAccountPassword = Get-ConfigValue -Config $Config -Section "ServiceAccounts" -Key "StandardAccountPassword"
        $sqlSvcAccount = "$DomainNetBIOS\$StandardAccountName"
        $sqlSvcPassword = $StandardAccountPassword
        Write-Host "[INFO] Using Standard Account (WhatIf mode - no validation)" -ForegroundColor Cyan
        Write-Host "  Account: $sqlSvcAccount" -ForegroundColor White
        Write-Host ""
    }
}

# Validate SQL media (skip in WhatIf mode)
if (-not $WhatIfPreference) {
    if (-not (Test-Path "$sqlMediaPath\setup.exe")) {
        Write-Host "[ERROR] SQL Server setup.exe not found at: $sqlMediaPath" -ForegroundColor Red
        Write-Host "Please verify SQLMediaPath in config.ini" -ForegroundColor Yellow
        exit 1
    }
}

# ============================================================================
# DETECT CLUSTER NETWORK NAME (used by both CreateFCI and AddNode phases)
# ============================================================================
$clusterNetworkName = "Cluster Network 1"  # Default

if (-not $WhatIfPreference) {
    Write-Host "`n[INFO] Detecting cluster network name..." -ForegroundColor Cyan
    $clusterNetworks = Get-ClusterNetwork -ErrorAction SilentlyContinue

    if ($clusterNetworks) {
        # Use first cluster network with ClusterAndClient role (primary network for client traffic)
        $primaryNetwork = $clusterNetworks | Where-Object { $_.Role -eq 'ClusterAndClient' } | Select-Object -First 1
        if ($primaryNetwork) {
            $clusterNetworkName = $primaryNetwork.Name
            Write-Host "[OK] Using cluster network: $clusterNetworkName" -ForegroundColor Green
        } else {
            Write-Host "[WARNING] Could not detect cluster network with ClusterAndClient role, using default: $clusterNetworkName" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[WARNING] Could not query cluster networks, using default: $clusterNetworkName" -ForegroundColor Yellow
    }
    Write-Host ""
} else {
    Write-Host "`n[INFO] Using default cluster network name: $clusterNetworkName" -ForegroundColor Cyan
    Write-Host ""
}

# Phase-specific setup
if ($Phase -eq "CreateFCI") {
    Write-Host "[INFO] Phase 1: Creating SQL Server FCI on Node1" -ForegroundColor Cyan
    Write-Host "  FCI Name: $fciName" -ForegroundColor White
    Write-Host "  FCI IP: $fciIP" -ForegroundColor White
    Write-Host "  Subnet Mask: $subnetMask" -ForegroundColor White
    Write-Host "  Instance: $instanceName" -ForegroundColor White
    Write-Host "  Data: $sharedDataPath" -ForegroundColor White
    Write-Host ""

    if (-not $WhatIfPreference) {
    # ========================================================================
    # CRITICAL: Ensure cluster disks are owned by current node
    # ========================================================================
    Write-Host "[CRITICAL] Verifying cluster disk ownership..." -ForegroundColor Yellow
    Write-Host ""

    $currentNode = $env:COMPUTERNAME
    Write-Host "[INFO] Current node: $currentNode" -ForegroundColor Cyan

    # Get all cluster physical disks
    $clusterDisks = Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Physical Disk' }

    if ($clusterDisks) {
        Write-Host "[INFO] Cluster disks found: $($clusterDisks.Count)" -ForegroundColor Cyan
        $clusterDisks | Format-Table Name, State, OwnerNode -AutoSize
        Write-Host ""

        # Check if any disk is owned by another node
        $disksOnOtherNode = $clusterDisks | Where-Object { $_.OwnerNode -ne $currentNode }

        if ($disksOnOtherNode) {
            Write-Host "[WARNING] Some disks are owned by other nodes!" -ForegroundColor Yellow
            $disksOnOtherNode | Format-Table Name, OwnerNode -AutoSize
            Write-Host ""
            Write-Host "[ACTION] Moving all cluster disks to current node ($currentNode)..." -ForegroundColor Yellow

            foreach ($disk in $disksOnOtherNode) {
                try {
                    Write-Host "  Moving $($disk.Name) to $currentNode..." -ForegroundColor Cyan
                    Move-ClusterResource -Name $disk.Name -Node $currentNode -ErrorAction Stop
                    Write-Host "  [OK] $($disk.Name) moved successfully" -ForegroundColor Green
                } catch {
                    Write-Host "  [ERROR] Failed to move $($disk.Name): $($_.Exception.Message)" -ForegroundColor Red
                    Write-Host ""
                    Write-Host "[CRITICAL] SQL FCI installation requires all disks on current node!" -ForegroundColor Red
                    Write-Host "[ACTION] Manually move disks to $currentNode or run script from disk owner node" -ForegroundColor Yellow
                    exit 1
                }
            }
            Write-Host ""
            Write-Host "[OK] All cluster disks now owned by $currentNode" -ForegroundColor Green
        } else {
            Write-Host "[OK] All cluster disks already owned by current node ($currentNode)" -ForegroundColor Green
        }
    } else {
        Write-Host "[ERROR] No cluster disks found!" -ForegroundColor Red
        Write-Host "[ACTION] Run 06-AddSharedDisks.ps1 first" -ForegroundColor Yellow
        exit 1
    }
    Write-Host ""

    # ========================================================================
    # CRITICAL: Verify SQL Server directories exist
    # ========================================================================
    Write-Host "[CRITICAL] Verifying SQL Server directories..." -ForegroundColor Yellow
    Write-Host ""

    $requiredDirs = @(
        $sharedDataPath,      # D:\SQLData
        $sharedLogPath,       # L:\SQLLog
        $sharedBackupPath,    # D:\SQLBackup
        $sharedTempDBPath     # T:\SQLTempDB (or D:\SQLTempDB if shared)
    )

    $missingDirs = @()
    $createdDirs = @()

    foreach ($dir in $requiredDirs) {
        if (Test-Path $dir) {
            Write-Host "[OK] Directory exists: $dir" -ForegroundColor Green
        } else {
            Write-Host "[WARNING] Directory missing: $dir" -ForegroundColor Yellow
            $missingDirs += $dir

            # Try to create the directory
            try {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                Write-Host "[CREATED] Directory created: $dir" -ForegroundColor Cyan
                $createdDirs += $dir
            } catch {
                Write-Host "[ERROR] Failed to create directory: $dir" -ForegroundColor Red
                Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
                Write-Host ""
                Write-Host "[CRITICAL] SQL Setup requires all directories to exist!" -ForegroundColor Red
                Write-Host "[ACTION] Manually create missing directories or run 04-InitializeSharedStorage.ps1" -ForegroundColor Yellow
                exit 1
            }
        }
    }

    Write-Host ""

    if ($createdDirs.Count -gt 0) {
        Write-Host "[INFO] Created $($createdDirs.Count) missing director(ies)" -ForegroundColor Yellow
        Write-Host "[RECOMMENDATION] Run 04-InitializeSharedStorage.ps1 to ensure proper setup" -ForegroundColor Yellow
        Write-Host ""
    } else {
        Write-Host "[OK] All required directories exist" -ForegroundColor Green
        Write-Host ""
    }

    } # End: if (-not $WhatIfPreference) - Skip cluster disk ownership and directory checks

    # NOTE: Cluster network name ($clusterNetworkName) already detected above (before if/else block)

    # Get cluster disks (CRITICAL: SQL Setup needs this!)
    if (-not $WhatIfPreference) {
        Write-Host "[INFO] Detecting cluster disks for SQL Server..." -ForegroundColor Cyan

        # CRITICAL: Exclude quorum disk from SQL disk list!
        $quorumConfig = Get-ClusterQuorum -ErrorAction SilentlyContinue
        $quorumDiskName = $null

        if ($quorumConfig -and $quorumConfig.QuorumResource) {
            $quorumDiskName = $quorumConfig.QuorumResource.Name
            Write-Host "[INFO] Quorum configuration detected:" -ForegroundColor Cyan
            Write-Host "      Quorum Type: $($quorumConfig.QuorumType)" -ForegroundColor Gray
            Write-Host "      Quorum Resource: $quorumDiskName" -ForegroundColor Yellow
            Write-Host "      (This disk will be EXCLUDED from SQL FCI disks)" -ForegroundColor Yellow
            Write-Host ""
        } else {
            Write-Host "[INFO] No quorum disk detected (using File Share Witness or Node Majority)" -ForegroundColor Cyan
            Write-Host ""
        }

        # Get all Physical Disks EXCLUDING quorum disk
        $clusterDisks = Get-ClusterResource | Where-Object {
            $_.ResourceType -eq 'Physical Disk' -and
            $_.State -eq 'Online' -and
            $_.Name -ne $quorumDiskName
        }

        if (-not $clusterDisks) {
            Write-Host "[ERROR] No online cluster disks found (excluding quorum disk)!" -ForegroundColor Red
            Write-Host "[ERROR] Run 06-AddSharedDisks.ps1 first to add shared storage to cluster" -ForegroundColor Red
            exit 1
        }

        # Build disk list for SQL Setup
        # SQL Setup expects format: "Cluster Disk 1" "Cluster Disk 2" (space-separated, each quoted)
        # Some SQL versions accept semicolon, others space - using space for better compatibility
        $diskNames = $clusterDisks | ForEach-Object { $_.Name }
        $diskList = ($diskNames | ForEach-Object { "`"$_`"" }) -join " "

        Write-Host "[OK] Found $($clusterDisks.Count) SQL-usable cluster disk(s):" -ForegroundColor Green
        $clusterDisks | ForEach-Object {
            Write-Host "     - $($_.Name) (Owner: $($_.OwnerNode))" -ForegroundColor Gray
        }
        if ($quorumDiskName) {
            Write-Host ""
            Write-Host "[INFO] Excluded from SQL: $quorumDiskName (Quorum Witness Disk)" -ForegroundColor Yellow
        }
        Write-Host ""
        Write-Host "[INFO] SQL Setup will use these disks: $diskList" -ForegroundColor Cyan
        Write-Host "[DEBUG] Disk list format: /FAILOVERCLUSTERDISKS=$diskList" -ForegroundColor Gray
        Write-Host ""
    } else {
        # WhatIf mode: Use placeholder disk list
        # Check if TempDB Log disk is configured (5 disks) or not (4 disks)
        $TempDBLogDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBLogDrive" -Default $null
        $TempDBDrive = Get-ConfigValue -Config $Config -Section "Storage" -Key "SharedTempDBDrive" -Default $null

        if ($TempDBDrive -and $TempDBLogDrive) {
            # 5 disks: TempDB Data, TempDB Log, Data, Log, Backup
            $diskList = "`"Cluster Disk 1`" `"Cluster Disk 2`" `"Cluster Disk 3`" `"Cluster Disk 4`" `"Cluster Disk 5`""
            Write-Host "[INFO] Using placeholder disk list: 5 disks (TempDB Data, TempDB Log, Data, Log, Backup)" -ForegroundColor Cyan
        } elseif ($TempDBDrive) {
            # 4 disks: TempDB Data, Data, Log, Backup
            $diskList = "`"Cluster Disk 1`" `"Cluster Disk 2`" `"Cluster Disk 3`" `"Cluster Disk 4`""
            Write-Host "[INFO] Using placeholder disk list: 4 disks (TempDB, Data, Log, Backup)" -ForegroundColor Cyan
        } else {
            # 3 disks: Data, Log, Backup (TempDB is local)
            $diskList = "`"Cluster Disk 1`" `"Cluster Disk 2`" `"Cluster Disk 3`""
            Write-Host "[INFO] Using placeholder disk list: 3 disks (Data, Log, Backup - TempDB is local)" -ForegroundColor Cyan
        }

        Write-Host "[INFO] Actual disks will be detected during installation" -ForegroundColor Cyan
        Write-Host "[DEBUG] Placeholder: /FAILOVERCLUSTERDISKS=$diskList" -ForegroundColor Gray
        Write-Host ""
    }

    # Build setup arguments for FCI creation

    # Build features list dynamically from config
    # Note: "SQL" = shorthand for SQLEngine+Replication+FullText
    # Reference: https://learn.microsoft.com/en-us/sql/database-engine/install-windows/install-sql-server-from-the-command-prompt
    $installFullTextValue = Get-ConfigValue -Config $Config -Section "Features" -Key "InstallFullText" -Default $false
    $installFullText = if ($installFullTextValue -is [bool]) { $installFullTextValue } elseif ($installFullTextValue -is [string]) { [System.Convert]::ToBoolean($installFullTextValue.Trim()) } else { $false }

    $installSSISValue = Get-ConfigValue -Config $Config -Section "Features" -Key "InstallSSIS" -Default $false
    $installSSIS = if ($installSSISValue -is [bool]) { $installSSISValue } elseif ($installSSISValue -is [string]) { [System.Convert]::ToBoolean($installSSISValue.Trim()) } else { $false }

    # CRITICAL: Integration Services is NOT cluster-aware and cannot be added to FCI
    if ($installSSIS) {
        Write-Host ""
        Write-Host "[ERROR] InstallSSIS=True is NOT supported for FCI installations!" -ForegroundColor Red
        Write-Host ""
        Write-Host "[REASON] Integration Services is NOT cluster-aware and cannot be clustered." -ForegroundColor Yellow
        Write-Host "[REASON] Attempting to add IS to FCI will fail with:" -ForegroundColor Yellow
        Write-Host "  'Rule: Existing clustered or cluster-prepared instance failed'" -ForegroundColor White
        Write-Host ""
        Write-Host "[SOLUTION] Set InstallSSIS=False in config.ini" -ForegroundColor Cyan
        Write-Host "[SOLUTION] After FCI installation, run 08-InstallSSIS.ps1 on EACH node" -ForegroundColor Cyan
        Write-Host "[SOLUTION] This installs SSIS as a standalone service (not clustered)" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "[REFERENCE] Microsoft Learn: Integration Services (SSIS) in a Cluster" -ForegroundColor Gray
        Write-Host "  https://learn.microsoft.com/en-us/sql/integration-services/service/integration-services-ssis-in-a-cluster" -ForegroundColor Gray
        Write-Host ""
        exit 1
    }

    if ($installFullText) {
        # Use "SQL" shorthand = SQLEngine + Replication + FullText
        $features = "SQL"
    } else {
        # SQLEngine only (no Replication, no FullText)
        $features = "SQLEngine"
    }

    $setupArgs = @(
        "/QS"  # Quiet with progress bar (better than /QUIET for troubleshooting)
        "/ACTION=InstallFailoverCluster"
        "/FEATURES=$features"
        "/INSTANCENAME=$instanceName"
        "/FAILOVERCLUSTERNETWORKNAME=$fciName"
        "`"/FAILOVERCLUSTERIPADDRESSES=IPv4;$fciIP;$clusterNetworkName;$subnetMask`""
        "/FAILOVERCLUSTERDISKS=$diskList"  # [WARNING] CRITICAL: Disk list already has quotes in $diskList
        "/SQLSVCACCOUNT=`"$sqlSvcAccount`""
        "/SQLSVCPASSWORD=`"$sqlSvcPassword`""
        "/AGTSVCACCOUNT=`"$sqlSvcAccount`""
        "/AGTSVCPASSWORD=`"$sqlSvcPassword`""
        "/SQLSYSADMINACCOUNTS=`"$sqlAdminGroup`""
        "/INSTALLSQLDATADIR=`"$sharedDataPath`""
        "/SQLBACKUPDIR=`"$sharedBackupPath`""
        "/SQLTEMPDBDIR=`"$sharedTempDBPath`""
        "/SQLTEMPDBLOGDIR=`"$sharedTempDBLogPath`""
        "/SQLTEMPDBFILECOUNT=$tempDBFileCount"
        "/SQLTEMPDBFILESIZE=$tempDBFileSize"
        "/SQLTEMPDBFILEGROWTH=$tempDBFileGrowth"
        "/SQLTEMPDBLOGFILESIZE=$tempDBLogFileSize"
        "/SQLTEMPDBLOGFILEGROWTH=$tempDBLogFileGrowth"
        "/SQLCOLLATION=$collation"
        "/SKIPRULES=Cluster_VerifyForErrors"
        "/IACCEPTSQLSERVERLICENSETERMS"
    )

    # ========================================================================
    # OPTIONAL: User database default locations
    # ========================================================================
    # If SharedDataPath or SharedLogPath are empty in config.ini, SQL Server
    # will use default location: <INSTALLSQLDATADIR>\InstanceID\MSSQL\DATA
    #
    # This allows for unified directory structure where both system and user
    # databases are under the instance root directory.
    #
    # ⚠️ WARNING (Microsoft Documentation):
    # "When installing SQL Server, if you specify the same directory path for
    # INSTANCEDIR and SQLUSERDBDIR, SQL Server Agent and Full Text Search
    # won't start due to missing permissions."
    #
    # RECOMMENDATION: Always specify separate directories for user databases
    # to avoid permission conflicts. Example:
    #   SharedDataPath=D:\SQLData
    #   SharedLogPath=L:\SQLLog
    # ========================================================================

    # Add SQLUSERDBDIR only if explicitly configured
    if (-not [string]::IsNullOrWhiteSpace($sharedDataPath)) {
        $setupArgs += "/SQLUSERDBDIR=`"$sharedDataPath`""
    } else {
        Write-Host "[WARNING] SQLUSERDBDIR not configured - using instance root" -ForegroundColor Yellow
        Write-Host "[WARNING] This may cause SQL Agent and Full Text Search permission issues!" -ForegroundColor Yellow
        Write-Host "[INFO] Microsoft recommends separate directories for user databases" -ForegroundColor Cyan
        Write-Host ""
    }

    # Add SQLUSERDBLOGDIR only if explicitly configured
    if (-not [string]::IsNullOrWhiteSpace($sharedLogPath)) {
        $setupArgs += "/SQLUSERDBLOGDIR=`"$sharedLogPath`""
    } else {
        Write-Host "[WARNING] SQLUSERDBLOGDIR not configured - using instance root" -ForegroundColor Yellow
        Write-Host ""
    }

    # Optional: Product Key for Enterprise/Standard editions
    if (-not [string]::IsNullOrWhiteSpace($productKey)) {
        $setupArgs += "/PID=`"$productKey`""
        Write-Host "[INFO] Using Product Key for $sqlEdition edition" -ForegroundColor Cyan
    } else {
        Write-Host "[INFO] No Product Key specified (using $sqlEdition edition)" -ForegroundColor Cyan
    }

    # Optional: Enable Mixed Mode (SQL Authentication)
    $mixedModeValue = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "EnableMixedMode" -Default "False"
    $mixedModeBool = if ($mixedModeValue -is [bool]) { $mixedModeValue } elseif ($mixedModeValue -is [string]) { [System.Convert]::ToBoolean($mixedModeValue.Trim()) } else { $false }

    if ($mixedModeBool) {
        $saPassword = Get-ConfigValue -Config $Config -Section "SQLInstallation" -Key "SAPassword" -Default ""
        if ([string]::IsNullOrWhiteSpace($saPassword)) {
            Write-Host "[WARNING] Mixed Mode enabled but SAPassword not configured!" -ForegroundColor Yellow
            Write-Host "[INFO] SQL Authentication will be disabled" -ForegroundColor Cyan
        } else {
            $setupArgs += "/SECURITYMODE=SQL"
            $setupArgs += "/SAPWD=`"$saPassword`""
            Write-Host "[INFO] Mixed Mode enabled (Windows + SQL Authentication)" -ForegroundColor Cyan
        }
    } else {
        Write-Host "[INFO] Mixed Mode disabled (Windows Authentication only)" -ForegroundColor Cyan
    }

    # Optional: Instant File Initialization
    $ifiValue = Get-ConfigValue -Config $Config -Section "Features" -Key "EnableInstantFileInit" -Default $false
    $ifiBool = if ($ifiValue -is [bool]) { $ifiValue } elseif ($ifiValue -is [string]) { [System.Convert]::ToBoolean($ifiValue.Trim()) } else { $false }
    if ($ifiBool) {
        $setupArgs += "/SQLSVCINSTANTFILEINIT=True"
        Write-Host "[CONFIG] Instant File Initialization: Enabled" -ForegroundColor Green
    } else {
        Write-Host "[CONFIG] Instant File Initialization: Disabled" -ForegroundColor Yellow
    }

    Write-Host "[INFO] Starting FCI installation (this may take 20-40 minutes)..." -ForegroundColor Yellow
    Write-Host ""

} else {
    # AddNode phase
    Write-Host "[INFO] Phase 2: Adding Node2 to SQL Server FCI" -ForegroundColor Cyan
    Write-Host "  FCI Name: $fciName" -ForegroundColor White
    Write-Host "  Instance: $instanceName" -ForegroundColor White
    Write-Host ""

    # IMPORTANT: When cluster has multiple networks (Cluster Network 1 + 2),
    # SQL Setup may detect it as multi-subnet configuration even if both NICs
    # are on the same subnet (converged network for redundancy).
    #
    # We must explicitly specify /FAILOVERCLUSTERIPADDRESSES to tell setup
    # this is a SINGLE-SUBNET FCI with one IP address, not multi-subnet.

    Write-Host "[INFO] Configuring FCI IP address (single-subnet mode)..." -ForegroundColor Cyan
    Write-Host "  FCI IP: $fciIP" -ForegroundColor White
    Write-Host "  Cluster Network: $clusterNetworkName" -ForegroundColor White
    Write-Host ""

    # NOTE: /FEATURES parameter is NOT allowed for AddNode action!
    # Features are inherited from the CreateFCI phase (already defined).
    # Attempting to specify /FEATURES will fail with error:
    # "The setting 'FEATURES' is not allowed when the value of setting 'ACTION' is 'AddNode'."
    Write-Host "[INFO] Features will be inherited from CreateFCI phase (already installed)" -ForegroundColor Cyan
    Write-Host ""

    # Build setup arguments for adding node
    $setupArgs = @(
        "/QS"  # Quiet with progress bar (better than /QUIET for troubleshooting)
        "/ACTION=AddNode"
        "/INSTANCENAME=$instanceName"
        "/FAILOVERCLUSTERNETWORKNAME=$fciName"
        "`"/FAILOVERCLUSTERIPADDRESSES=IPv4;$fciIP;$clusterNetworkName;$subnetMask`""
        "/CONFIRMIPDEPENDENCYCHANGE=1"
        "/SQLSVCACCOUNT=`"$sqlSvcAccount`""
        "/SQLSVCPASSWORD=`"$sqlSvcPassword`""
        "/AGTSVCACCOUNT=`"$sqlSvcAccount`""
        "/AGTSVCPASSWORD=`"$sqlSvcPassword`""
        "/IACCEPTSQLSERVERLICENSETERMS"
    )

    Write-Host "[INFO] Adding node to FCI (this may take 10-20 minutes)..." -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# Execute setup (or show command if -WhatIf)
# ============================================================================

if ($WhatIfPreference) {
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  WHAT-IF MODE: Command Preview Only" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "[MODE] Test mode - NO installation will be performed" -ForegroundColor Yellow
    Write-Host ""
} else {
    Write-Host "[EXEC] Running SQL Server setup..." -ForegroundColor Cyan
    Write-Host "Setup path: $sqlMediaPath\setup.exe" -ForegroundColor Gray
    Write-Host ""
}

# Show setup command (hide passwords)
Write-Host "[COMMAND] SQL Server setup command line:" -ForegroundColor Yellow
Write-Host "setup.exe \" -ForegroundColor Gray
foreach ($arg in $setupArgs) {
    if ($arg -like "*PASSWORD*" -or $arg -like "*SAPWD*" -or $arg -like "*PID*") {
        Write-Host "  $($arg -replace '="[^"]*"', '="***"') \" -ForegroundColor Gray
    } else {
        Write-Host "  $arg \" -ForegroundColor Gray
    }
}
Write-Host ""

if ($WhatIfPreference) {
    exit 0
}

# Execute setup (real installation)
Write-Host "[INFO] Installation will take 20-40 minutes, please wait..." -ForegroundColor Yellow
Write-Host "[INFO] Progress bar will be shown (/QS mode)" -ForegroundColor Cyan
Write-Host ""

$process = Start-Process -FilePath "$sqlMediaPath\setup.exe" -ArgumentList $setupArgs -Wait -PassThru

# Check result
$exitCode = $process.ExitCode

if ($exitCode -eq 0) {
    Write-Host ""
    Write-Host "[SUCCESS] SQL Server FCI $Phase completed successfully!" -ForegroundColor Green
    Write-Host ""

    if ($Phase -eq "CreateFCI") {
        Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
        Write-Host "  1. Verify FCI is running: Get-ClusterGroup | Where-Object {`$_.Name -like '*SQL*'}" -ForegroundColor White
        Write-Host "  2. Test connectivity: sqlcmd -S $fciName -Q 'SELECT @@SERVERNAME'" -ForegroundColor White
        Write-Host "  3. Open firewall ports on BOTH nodes:" -ForegroundColor White
        Write-Host "     .\08-OpenFirewall.ps1 (run on SQLNODE1 and SQLNODE2)" -ForegroundColor Gray
        Write-Host "  4. Add Node2 to FCI:" -ForegroundColor White
        Write-Host "     .\07-InstallFCI.ps1 -Phase AddNode (run on SQLNODE2)" -ForegroundColor Gray
    } else {
        Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
        Write-Host "  1. Verify both nodes: Get-ClusterNode" -ForegroundColor White
        Write-Host "  2. Open firewall ports (if not done yet):" -ForegroundColor White
        Write-Host "     .\08-OpenFirewall.ps1 (run on both nodes)" -ForegroundColor Gray
        Write-Host "  3. Test failover: Move-ClusterGroup 'SQL Server (MSSQLSERVER)'" -ForegroundColor White
        Write-Host "  4. Test connectivity after failover: sqlcmd -S $fciName -Q 'SELECT @@SERVERNAME'" -ForegroundColor White
        Write-Host "  5. Optional: Install CU: .\09-InstallSQLCU.ps1" -ForegroundColor White
    }

    Write-Host ""

} elseif ($exitCode -eq 3010) {
    Write-Host ""
    Write-Host "[SUCCESS] SQL Server FCI $Phase completed (reboot required)" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "[ACTION REQUIRED] Reboot this server, then continue with next steps" -ForegroundColor Yellow
    Write-Host ""

} else {
    Write-Host ""
    Write-Host "[ERROR] SQL Server FCI $Phase failed with exit code: $exitCode" -ForegroundColor Red
    Write-Host ""
    Write-Host "[TROUBLESHOOTING]:" -ForegroundColor Yellow
    Write-Host "  1. Check setup logs: C:\Program Files\Microsoft SQL Server\*\Setup Bootstrap\Log\Summary.txt" -ForegroundColor White
    Write-Host "  2. Verify cluster disk is online: Get-ClusterResource | Where-Object ResourceType -eq 'Physical Disk'" -ForegroundColor White
    Write-Host "  3. Verify service account has permissions on shared storage" -ForegroundColor White
    Write-Host "  4. Check firewall allows SQL ports (1433, 1434)" -ForegroundColor White
    Write-Host ""
    exit $exitCode
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
