<#
.SYNOPSIS
    Installs Windows Server Update Services (WSUS) on Domain Controller for LAB CAU testing.

.DESCRIPTION
    Installs WSUS role on LAB-DC to provide Windows Update source for:
    - Cluster-Aware Updating (CAU) testing
    - Controlled update deployment in LAB environment
    - Offline update management

    PRODUCTION: In production, use existing WSUS infrastructure or Windows Update directly.

.NOTES
    Author: István Sáfár
    Date: 2026-01-06
    Prerequisites:
    - Run on LAB-DC (Domain Controller)
    - Run as Administrator
    - Minimum 40 GB free disk space (for update storage)
    - Internet connection (for initial update sync)

    WSUS Configuration:
    - Updates stored in: C:\WSUS
    - Database: WID (Windows Internal Database)
    - Port: 8530 (HTTP), 8531 (HTTPS)
    - Products: Windows Server 2019/2022
    - Classifications: Critical Updates, Security Updates

.EXAMPLE
    .\07-InstallWSUS.ps1

.EXAMPLE
    .\07-InstallWSUS.ps1 -ContentPath D:\WSUS
#>

[CmdletBinding()]
param(
    [string]$ContentPath = "C:\WSUS",
    [switch]$SkipInitialSync
)

$ErrorActionPreference = "Stop"

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Install WSUS for CAU Testing (LAB Environment)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

$config = Get-Config

# Verify this is LAB environment
$envType = Get-ConfigValue -Config $config -Section "Environment" -Key "EnvironmentType" -Default "Production"
if ($envType -ne "Lab") {
    Write-Host "[WARNING] This script is intended for LAB environments only!" -ForegroundColor Yellow
    Write-Host "[INFO] Current environment: $envType" -ForegroundColor Yellow
    Write-Host ""
    $confirm = Read-Host "Continue anyway? (Type 'YES' to proceed)"
    if ($confirm -ne 'YES') {
        Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
        exit 0
    }
}

Write-Host "[INFO] WSUS Installation Configuration:" -ForegroundColor Cyan
Write-Host "  Content Path:  $ContentPath" -ForegroundColor White
Write-Host "  Database:      WID (Windows Internal Database)" -ForegroundColor White
Write-Host "  HTTP Port:     8530" -ForegroundColor White
Write-Host "  HTTPS Port:    8531" -ForegroundColor White
Write-Host ""

# ============================================================================
# STEP 1: Check Disk Space
# ============================================================================
Write-Host "[STEP 1] Check Disk Space" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$drive = Split-Path $ContentPath -Qualifier
$disk = Get-Volume -DriveLetter $drive.TrimEnd(':')
$freeSpaceGB = [math]::Round($disk.SizeRemaining / 1GB, 2)

Write-Host "[INFO] Drive $drive free space: $freeSpaceGB GB" -ForegroundColor Cyan

if ($freeSpaceGB -lt 40) {
    Write-Host "[WARNING] Less than 40 GB free space!" -ForegroundColor Yellow
    Write-Host "[INFO] WSUS requires minimum 40 GB for LAB (100+ GB for production)" -ForegroundColor Yellow
    Write-Host ""
    $continue = Read-Host "Continue anyway? (Type 'YES' to proceed)"
    if ($continue -ne 'YES') {
        Write-Host "[INFO] Operation cancelled - free up disk space first" -ForegroundColor Yellow
        exit 0
    }
} else {
    Write-Host "[OK] Sufficient disk space available" -ForegroundColor Green
}

Write-Host ""

# ============================================================================
# STEP 2: Install WSUS Role
# ============================================================================
Write-Host "[STEP 2] Install WSUS Role" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Checking if WSUS is already installed..." -ForegroundColor Cyan

$wsusFeature = Get-WindowsFeature -Name UpdateServices

if ($wsusFeature.Installed) {
    Write-Host "[INFO] WSUS role already installed" -ForegroundColor Yellow
    Write-Host ""
} else {
    Write-Host "[INFO] Installing WSUS role (this may take 10-15 minutes)..." -ForegroundColor Cyan
    Write-Host ""

    try {
        Install-WindowsFeature -Name UpdateServices -IncludeManagementTools

        Write-Host ""
        Write-Host "[OK] WSUS role installed successfully" -ForegroundColor Green
        Write-Host ""
    } catch {
        Write-Host "[ERROR] Failed to install WSUS role: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# ============================================================================
# STEP 3: Create Content Directory
# ============================================================================
Write-Host "[STEP 3] Create Content Directory" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (-not (Test-Path $ContentPath)) {
    Write-Host "[INFO] Creating content directory: $ContentPath" -ForegroundColor Cyan
    New-Item -Path $ContentPath -ItemType Directory -Force | Out-Null
    Write-Host "[OK] Content directory created" -ForegroundColor Green
} else {
    Write-Host "[INFO] Content directory already exists: $ContentPath" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# STEP 4: Configure WSUS Post-Installation
# ============================================================================
Write-Host "[STEP 4] Configure WSUS Post-Installation" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Running WSUS post-installation configuration..." -ForegroundColor Cyan
Write-Host "[INFO] This may take 5-10 minutes..." -ForegroundColor Cyan
Write-Host ""

try {
    # Check if already configured
    $wsusServer = $null
    try {
        $wsusServer = Get-WsusServer -ErrorAction SilentlyContinue
    } catch {
        # Not configured yet
    }

    if ($wsusServer) {
        Write-Host "[INFO] WSUS already configured" -ForegroundColor Yellow
        Write-Host "  Server: $($wsusServer.Name)" -ForegroundColor Gray
        Write-Host "  Port:   $($wsusServer.PortNumber)" -ForegroundColor Gray
    } else {
        # Run post-install configuration
        $postInstallCmd = "C:\Program Files\Update Services\Tools\wsusutil.exe"

        Write-Host "[INFO] Running: wsusutil.exe postinstall CONTENT_DIR=$ContentPath" -ForegroundColor Cyan

        & $postInstallCmd postinstall CONTENT_DIR=$ContentPath

        if ($LASTEXITCODE -ne 0) {
            Write-Host "[ERROR] WSUS post-install failed with exit code: $LASTEXITCODE" -ForegroundColor Red
            Write-Host "[INFO] Check logs in: C:\Program Files\Update Services\LogFiles\" -ForegroundColor Yellow
            exit 1
        }

        Write-Host ""
        Write-Host "[OK] WSUS post-installation completed" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] WSUS post-installation failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 5: Configure WSUS Settings
# ============================================================================
Write-Host "[STEP 5] Configure WSUS Settings" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Loading WSUS configuration..." -ForegroundColor Cyan

$wsusServer = Get-WsusServer
$wsusConfig = $wsusServer.GetConfiguration()
$wsusSubscription = $wsusServer.GetSubscription()

# Configure update source (Microsoft Update)
Write-Host "[INFO] Configuring update source: Microsoft Update" -ForegroundColor Cyan
$wsusSubscription.SynchronizeAutomatically = $false  # Manual sync for LAB
$wsusSubscription.Save()

# Configure products (Windows Server only for LAB)
Write-Host "[INFO] Configuring products: Windows Server 2019/2022" -ForegroundColor Cyan

# Clear existing products first
try {
    $currentProducts = $wsusSubscription.GetUpdateCategories()
    if ($currentProducts.Count -gt 0) {
        Write-Host "[INFO] Clearing existing products ($($currentProducts.Count) items)" -ForegroundColor Yellow
        $currentProducts.Clear()
    }
} catch {
    Write-Host "[WARNING] Could not clear products: $($_.Exception.Message)" -ForegroundColor Yellow
}

# Add Windows Server products
$allProducts = $wsusServer.GetSubscription().GetUpdateCategories()
$addedCount = 0

foreach ($product in $allProducts) {
    if ($product.Title -like "*Windows Server 2019*" -or $product.Title -like "*Windows Server 2022*") {
        try {
            $wsusSubscription.GetUpdateCategories().Add($product) | Out-Null
            Write-Host "  + $($product.Title)" -ForegroundColor Gray
            $addedCount++
        } catch {
            # Already exists - ignore
            Write-Host "  - $($product.Title) (already configured)" -ForegroundColor DarkGray
        }
    }
}

if ($addedCount -eq 0) {
    Write-Host "[INFO] Products already configured (no changes)" -ForegroundColor Yellow
}

# Configure classifications
Write-Host "[INFO] Configuring update classifications" -ForegroundColor Cyan

$classifications = $wsusServer.GetUpdateClassifications()
$currentClassifications = $wsusSubscription.GetUpdateClassifications()

# Clear existing classifications first
if ($currentClassifications.Count -gt 0) {
    Write-Host "[INFO] Clearing existing classifications ($($currentClassifications.Count) items)" -ForegroundColor Yellow
    $currentClassifications.Clear()
}

$addedCount = 0

foreach ($classification in $classifications) {
    if ($classification.Title -in @("Critical Updates", "Security Updates", "Definition Updates", "Updates")) {
        try {
            $wsusSubscription.GetUpdateClassifications().Add($classification) | Out-Null
            Write-Host "  + $($classification.Title)" -ForegroundColor Gray
            $addedCount++
        } catch {
            # Already exists - ignore
            Write-Host "  - $($classification.Title) (already configured)" -ForegroundColor DarkGray
        }
    }
}

if ($addedCount -eq 0) {
    Write-Host "[INFO] Classifications already configured (no changes)" -ForegroundColor Yellow
}

$wsusSubscription.Save()

# Configure synchronization schedule (manual for LAB)
$wsusConfig.ServerId = [System.Guid]::NewGuid()
$wsusConfig.Save()

Write-Host ""
Write-Host "[OK] WSUS settings configured" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 6: Initial Synchronization (Optional)
# ============================================================================
if (-not $SkipInitialSync) {
    Write-Host "[STEP 6] Initial Synchronization" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Starting initial synchronization with Microsoft Update..." -ForegroundColor Cyan
    Write-Host "[WARNING] This may take 30-60 minutes depending on internet speed!" -ForegroundColor Yellow
    Write-Host ""

    $sync = Read-Host "Start synchronization now? (Type 'YES' to proceed, or 'SKIP' to do it later)"

    if ($sync -eq 'YES') {
        try {
            $wsusSubscription.StartSynchronization()

            Write-Host "[INFO] Synchronization started..." -ForegroundColor Cyan
            Write-Host "[INFO] You can monitor progress in WSUS console (wsus.msc)" -ForegroundColor Cyan
            Write-Host ""

            # Wait for sync to complete (or timeout after 10 minutes)
            $timeout = 600  # 10 minutes
            $elapsed = 0
            $interval = 10

            while ($wsusSubscription.GetSynchronizationStatus() -eq 'Running' -and $elapsed -lt $timeout) {
                Write-Host "[INFO] Synchronization in progress... ($elapsed seconds elapsed)" -ForegroundColor Cyan
                Start-Sleep -Seconds $interval
                $elapsed += $interval
            }

            if ($wsusSubscription.GetSynchronizationStatus() -eq 'Running') {
                Write-Host "[INFO] Synchronization still running after $timeout seconds" -ForegroundColor Yellow
                Write-Host "[INFO] Monitor progress in WSUS console (wsus.msc)" -ForegroundColor Cyan
            } else {
                Write-Host ""
                Write-Host "[OK] Synchronization completed" -ForegroundColor Green
            }
        } catch {
            Write-Host "[ERROR] Synchronization failed: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "[INFO] You can retry sync later from WSUS console" -ForegroundColor Yellow
        }
    } else {
        Write-Host "[INFO] Skipping initial synchronization" -ForegroundColor Yellow
        Write-Host "[INFO] Run synchronization manually later:" -ForegroundColor Cyan
        Write-Host "  1. Open WSUS console (wsus.msc)" -ForegroundColor White
        Write-Host "  2. Right-click server name" -ForegroundColor White
        Write-Host "  3. Select 'Synchronize Now'" -ForegroundColor White
    }

    Write-Host ""
} else {
    Write-Host "[STEP 6] Initial Synchronization - SKIPPED" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host ""
}

# ============================================================================
# STEP 7: Configure Firewall
# ============================================================================
Write-Host "[STEP 7] Configure Firewall" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

Write-Host "[INFO] Opening firewall ports for WSUS..." -ForegroundColor Cyan

$firewallRules = @(
    @{Name = "WSUS-HTTP-In"; Port = 8530; Protocol = "TCP"; Description = "WSUS HTTP (CAU clients)"}
    @{Name = "WSUS-HTTPS-In"; Port = 8531; Protocol = "TCP"; Description = "WSUS HTTPS (CAU clients)"}
)

foreach ($rule in $firewallRules) {
    $existing = Get-NetFirewallRule -Name $rule.Name -ErrorAction SilentlyContinue

    if ($existing) {
        Write-Host "[INFO] Firewall rule already exists: $($rule.Name)" -ForegroundColor Yellow
    } else {
        Write-Host "[INFO] Creating firewall rule: $($rule.Name) (Port $($rule.Port))" -ForegroundColor Cyan

        New-NetFirewallRule -Name $rule.Name `
            -DisplayName $rule.Name `
            -Description $rule.Description `
            -Direction Inbound `
            -Protocol $rule.Protocol `
            -LocalPort $rule.Port `
            -Action Allow `
            -Profile Domain,Private `
            -Enabled True | Out-Null

        Write-Host "[OK] Firewall rule created" -ForegroundColor Green
    }
}

Write-Host ""

# ============================================================================
# SUCCESS
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  WSUS Installation Complete!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$dcName = $env:COMPUTERNAME
$domainName = Get-ConfigValue -Config $config -Section "General" -Key "DomainName"
$wsusURL = "http://$dcName`:8530"

Write-Host "[WSUS SERVER]:" -ForegroundColor Cyan
Write-Host "  Server:        $dcName" -ForegroundColor White
Write-Host "  URL:           $wsusURL" -ForegroundColor White
Write-Host "  Content Path:  $ContentPath" -ForegroundColor White
Write-Host "  Console:       wsus.msc" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Open WSUS Console:" -ForegroundColor White
Write-Host "     Start → Administrative Tools → Windows Server Update Services" -ForegroundColor Cyan
Write-Host ""
Write-Host "  2. Initial Synchronization (if not done above):" -ForegroundColor White
Write-Host "     Right-click server → Synchronize Now" -ForegroundColor Cyan
Write-Host "     (This may take 30-60 minutes for first sync)" -ForegroundColor Yellow
Write-Host ""
Write-Host "  3. Approve Updates:" -ForegroundColor White
Write-Host "     WSUS → Updates → All Updates → Right-click → Approve" -ForegroundColor Cyan
Write-Host "     Select: All Computers → Approved for Install" -ForegroundColor Cyan
Write-Host ""
Write-Host "  4. Configure CAU to Use WSUS:" -ForegroundColor White
Write-Host "     Update config.ini:" -ForegroundColor Cyan
Write-Host "       [CAU]" -ForegroundColor White
Write-Host "       UpdateSource=WSUS" -ForegroundColor White
Write-Host "       WSUSServer=http://$dcName`:8530" -ForegroundColor White
Write-Host ""
Write-Host "  5. Configure SQL Nodes to Use WSUS:" -ForegroundColor White
Write-Host "     Run on BOTH SQL nodes (SQLNODE01, SQLNODE02):" -ForegroundColor Cyan
Write-Host "     Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Name WUServer -Value '$wsusURL'" -ForegroundColor White
Write-Host "     Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Name WUStatusServer -Value '$wsusURL'" -ForegroundColor White
Write-Host "     Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -Name UseWUServer -Value 1" -ForegroundColor White
Write-Host "     Restart-Service wuauserv" -ForegroundColor White
Write-Host ""
Write-Host "  6. Test CAU:" -ForegroundColor White
Write-Host "     cd C:\SQLFCIToolkit\FCI-ConfigBased\install" -ForegroundColor Cyan
Write-Host "     .\10-ConfigureCAU.ps1" -ForegroundColor Cyan
Write-Host ""

Write-Host "[VERIFY]:" -ForegroundColor Cyan
Write-Host "  Check WSUS console:" -ForegroundColor White
Write-Host "    Start → wsus.msc" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Check update synchronization status:" -ForegroundColor White
Write-Host "    Get-WsusServer | Select Name, PortNumber" -ForegroundColor Cyan
Write-Host "    (Get-WsusServer).GetSubscription().GetSynchronizationStatus()" -ForegroundColor Cyan
Write-Host ""
