<#
.SYNOPSIS
    Sets up Azure Cloud Witness for SQL Server FCI cluster.

.DESCRIPTION
    This script helps you set up Azure Cloud Witness in two modes:
    1. INTERACTIVE: Guides you through creating Azure storage account
    2. AUTOMATED: Uses existing storage account from config.ini

.PARAMETER Mode
    Setup mode: Interactive or Automated (default: Interactive)

.EXAMPLE
    .\Setup-AzureCloudWitness.ps1
    # Interactive mode - creates Azure storage account with guided prompts

.EXAMPLE
    .\Setup-AzureCloudWitness.ps1 -Mode Automated
    # Automated mode - uses existing credentials from config.ini

.NOTES
    Author: István Sáfár
    Date: 2026-01-05
    Prerequisites:
    - Azure subscription (free trial or production)
    - Az PowerShell module (installed automatically if missing)
    - Internet connectivity to Azure

    IMPORTANT: This script creates Azure resources that may incur costs.
    Estimated cost: < $1/month for Cloud Witness storage.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Interactive", "Automated")]
    [string]$Mode = "Interactive"
)

$ErrorActionPreference = "Stop"

# Import config helper
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Azure Cloud Witness Setup" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# STEP 0: Check Azure PowerShell Module
# ============================================================================
Write-Host "[STEP 0] Checking Azure PowerShell module..." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if (-not (Get-Module -ListAvailable -Name Az.Storage)) {
    Write-Host "[INFO] Azure PowerShell module not found. Installing..." -ForegroundColor Yellow
    Write-Host ""

    $install = Read-Host "Install Az.Storage module? (Y/N)"
    if ($install -eq 'Y') {
        try {
            Install-Module -Name Az.Storage -Repository PSGallery -Force -Scope CurrentUser
            Write-Host "[OK] Az.Storage module installed" -ForegroundColor Green
        } catch {
            Write-Host "[ERROR] Failed to install Az.Storage module: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "[INFO] You can install it manually with:" -ForegroundColor Yellow
            Write-Host "  Install-Module -Name Az -Repository PSGallery -Force" -ForegroundColor Gray
            exit 1
        }
    } else {
        Write-Host "[INFO] Skipping installation. You can configure Cloud Witness manually." -ForegroundColor Yellow
        exit 0
    }
}

Write-Host "[OK] Azure PowerShell module is available" -ForegroundColor Green
Write-Host ""

# ============================================================================
# STEP 1: Connect to Azure
# ============================================================================
Write-Host "`n[STEP 1] Connect to Azure" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    # Check if already connected
    $context = Get-AzContext -ErrorAction SilentlyContinue

    if ($context) {
        Write-Host "[INFO] Already connected to Azure" -ForegroundColor Cyan
        Write-Host "  Account: $($context.Account)" -ForegroundColor White
        Write-Host "  Subscription: $($context.Subscription.Name)" -ForegroundColor White
        Write-Host ""

        $reconnect = Read-Host "Use this account? (Y/N)"
        if ($reconnect -ne 'Y') {
            Disconnect-AzAccount | Out-Null
            Connect-AzAccount
        }
    } else {
        Write-Host "[INFO] Connecting to Azure..." -ForegroundColor Yellow
        Write-Host "[INFO] A browser window will open for authentication" -ForegroundColor Cyan
        Write-Host ""
        Connect-AzAccount
    }

    Write-Host "[OK] Connected to Azure successfully" -ForegroundColor Green

} catch {
    Write-Host "[ERROR] Failed to connect to Azure: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ""

# ============================================================================
# STEP 2: Create Storage Account
# ============================================================================
Write-Host "`n[STEP 2] Create Azure Storage Account" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

if ($Mode -eq "Interactive") {
    # Interactive mode - guide user through creation

    Write-Host "[INFO] You'll create a new Azure Storage Account for Cloud Witness" -ForegroundColor Cyan
    Write-Host ""

    # Prompt for storage account name
    Write-Host "[INPUT] Storage account name (lowercase, no special chars, globally unique):" -ForegroundColor Yellow
    $defaultName = "your-storage-account"
    $storageAccountName = Read-Host "  Enter name (default: $defaultName)"
    if (-not $storageAccountName) {
        $storageAccountName = $defaultName
    }

    # Validate storage account name
    if ($storageAccountName -notmatch '^[a-z0-9]{3,24}$') {
        Write-Host "[ERROR] Invalid storage account name!" -ForegroundColor Red
        Write-Host "[INFO] Requirements: 3-24 characters, lowercase letters and numbers only" -ForegroundColor Yellow
        exit 1
    }

    # Prompt for location
    Write-Host ""
    Write-Host "[INPUT] Azure region (e.g., westeurope, northeurope, eastus):" -ForegroundColor Yellow
    $defaultLocation = "westeurope"
    $location = Read-Host "  Enter region (default: $defaultLocation)"
    if (-not $location) {
        $location = $defaultLocation
    }

    # Prompt for resource group
    Write-Host ""
    Write-Host "[INPUT] Resource group name:" -ForegroundColor Yellow
    $defaultRG = "your-resource-group"
    $resourceGroup = Read-Host "  Enter name (default: $defaultRG)"
    if (-not $resourceGroup) {
        $resourceGroup = $defaultRG
    }

} else {
    # Automated mode - read from config.ini
    Write-Host "[INFO] Reading configuration from config.ini..." -ForegroundColor Cyan
    Write-Host ""

    $config = Get-Config
    $storageAccountName = Get-ConfigValue -Config $config -Section "Quorum" -Key "CloudWitnessAccountName"

    if (-not $storageAccountName) {
        Write-Host "[ERROR] CloudWitnessAccountName not specified in config.ini!" -ForegroundColor Red
        Write-Host "[INFO] Please set CloudWitnessAccountName in [Quorum] section" -ForegroundColor Yellow
        exit 1
    }

    $location = "westeurope"  # Default for Hungary/EU
    $resourceGroup = "your-resource-group"
}

Write-Host "[INFO] Configuration:" -ForegroundColor Cyan
Write-Host "  Storage Account: $storageAccountName" -ForegroundColor White
Write-Host "  Region: $location" -ForegroundColor White
Write-Host "  Resource Group: $resourceGroup" -ForegroundColor White
Write-Host ""

# Create resource group if it doesn't exist
try {
    $rg = Get-AzResourceGroup -Name $resourceGroup -ErrorAction SilentlyContinue
    if (-not $rg) {
        Write-Host "[INFO] Creating resource group: $resourceGroup" -ForegroundColor Yellow
        New-AzResourceGroup -Name $resourceGroup -Location $location | Out-Null
        Write-Host "[OK] Resource group created" -ForegroundColor Green
    } else {
        Write-Host "[OK] Resource group already exists" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] Failed to create resource group: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# Create storage account
try {
    $sa = Get-AzStorageAccount -ResourceGroupName $resourceGroup -Name $storageAccountName -ErrorAction SilentlyContinue

    if ($sa) {
        Write-Host "[INFO] Storage account already exists: $storageAccountName" -ForegroundColor Yellow
        Write-Host ""

        $recreate = Read-Host "Use existing account? (Y/N)"
        if ($recreate -ne 'Y') {
            Write-Host "[INFO] Skipping creation" -ForegroundColor Yellow
            exit 0
        }
    } else {
        Write-Host "[INFO] Creating storage account: $storageAccountName" -ForegroundColor Yellow
        Write-Host "[INFO] This may take 1-2 minutes..." -ForegroundColor Cyan
        Write-Host ""

        $sa = New-AzStorageAccount `
            -ResourceGroupName $resourceGroup `
            -Name $storageAccountName `
            -Location $location `
            -SkuName "Standard_LRS" `
            -Kind "StorageV2" `
            -AccessTier "Hot" `
            -ErrorAction Stop

        Write-Host "[OK] Storage account created successfully!" -ForegroundColor Green
    }
} catch {
    Write-Host "[ERROR] Failed to create storage account: $($_.Exception.Message)" -ForegroundColor Red

    if ($_.Exception.Message -like "*already taken*") {
        Write-Host "[INFO] Storage account name is already taken globally" -ForegroundColor Yellow
        Write-Host "[INFO] Try a different name (e.g., add company name or random numbers)" -ForegroundColor Cyan
    }

    exit 1
}

# ============================================================================
# STEP 3: Get Access Key
# ============================================================================
Write-Host "`n[STEP 3] Get Storage Account Access Key" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

try {
    $keys = Get-AzStorageAccountKey -ResourceGroupName $resourceGroup -Name $storageAccountName -ErrorAction Stop
    $accessKey = $keys[0].Value

    Write-Host "[OK] Access key retrieved" -ForegroundColor Green
    Write-Host ""

} catch {
    Write-Host "[ERROR] Failed to get access key: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# STEP 4: Update config.ini
# ============================================================================
Write-Host "`n[STEP 4] Update config.ini" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$configPath = Join-Path $RootDir "config.ini"

Write-Host "[INFO] Configuration to add to $configPath:" -ForegroundColor Cyan
Write-Host ""
Write-Host "[Quorum]" -ForegroundColor Yellow
Write-Host "QuorumType=CloudWitness" -ForegroundColor Yellow
Write-Host "CloudWitnessAccountName=$storageAccountName" -ForegroundColor Yellow
Write-Host "CloudWitnessKey=$accessKey" -ForegroundColor Yellow
Write-Host ""

Write-Host "[INFO] IMPORTANT: Copy these values to config.ini manually" -ForegroundColor Yellow
Write-Host "[INFO] The script does NOT auto-edit config.ini to avoid accidental overwrites" -ForegroundColor Cyan
Write-Host ""

# Copy to clipboard if available
if (Get-Command Set-Clipboard -ErrorAction SilentlyContinue) {
    $clipboardContent = @"
[Quorum]
QuorumType=CloudWitness
CloudWitnessAccountName=$storageAccountName
CloudWitnessKey=$accessKey
"@

    Set-Clipboard -Value $clipboardContent
    Write-Host "[OK] Configuration copied to clipboard!" -ForegroundColor Green
    Write-Host "[INFO] Paste into config.ini [Quorum] section" -ForegroundColor Cyan
    Write-Host ""
}

# ============================================================================
# STEP 5: Test Connectivity
# ============================================================================
Write-Host "`n[STEP 5] Test Connectivity to Azure Storage" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""

$storageEndpoint = "$storageAccountName.blob.core.windows.net"

try {
    $testConnection = Test-NetConnection -ComputerName $storageEndpoint -Port 443 -WarningAction SilentlyContinue

    if ($testConnection.TcpTestSucceeded) {
        Write-Host "[OK] Connectivity to Azure storage successful!" -ForegroundColor Green
        Write-Host "  Endpoint: $storageEndpoint" -ForegroundColor White
        Write-Host "  Port: 443 (HTTPS)" -ForegroundColor White
        Write-Host "  Latency: $($testConnection.PingReplyDetails.RoundtripTime) ms" -ForegroundColor White
    } else {
        Write-Host "[WARNING] Cannot connect to Azure storage endpoint" -ForegroundColor Yellow
        Write-Host "[INFO] This may be due to firewall restrictions" -ForegroundColor Cyan
        Write-Host "[INFO] Ensure outbound HTTPS (port 443) is allowed" -ForegroundColor Cyan
    }
} catch {
    Write-Host "[WARNING] Connectivity test failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host ""

# ============================================================================
# Summary and Next Steps
# ============================================================================
Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  Azure Cloud Witness Setup Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "[AZURE RESOURCES CREATED]:" -ForegroundColor Green
Write-Host "  Resource Group: $resourceGroup" -ForegroundColor White
Write-Host "  Storage Account: $storageAccountName" -ForegroundColor White
Write-Host "  Region: $location" -ForegroundColor White
Write-Host "  SKU: Standard_LRS (Locally Redundant)" -ForegroundColor White
Write-Host "  Estimated Cost: < $1/month" -ForegroundColor White
Write-Host ""

Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
Write-Host "  1. Update config.ini with the values above" -ForegroundColor White
Write-Host "     File: $configPath" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Configure cluster quorum:" -ForegroundColor White
Write-Host "     .\ConfigureQuorum.ps1" -ForegroundColor Cyan
Write-Host ""
Write-Host "  3. Verify quorum configuration:" -ForegroundColor White
Write-Host "     Get-ClusterQuorum" -ForegroundColor Cyan
Write-Host ""

Write-Host "[CLEANUP (if testing only)]:" -ForegroundColor Yellow
Write-Host "  Remove-AzStorageAccount -ResourceGroupName '$resourceGroup' -Name '$storageAccountName' -Force" -ForegroundColor Gray
Write-Host "  Remove-AzResourceGroup -Name '$resourceGroup' -Force" -ForegroundColor Gray
Write-Host ""

Write-Host "[DOCUMENTATION]:" -ForegroundColor Cyan
Write-Host "  See: docs\AZURE-CLOUD-WITNESS-GUIDE.md" -ForegroundColor White
Write-Host ""
