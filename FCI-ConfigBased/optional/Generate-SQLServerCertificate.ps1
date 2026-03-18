<#
.SYNOPSIS
    Generate SQL Server certificate for FCI (LAB or PRODUCTION)

.DESCRIPTION
    Generates SSL/TLS certificate for SQL Server FCI with proper Subject Alternative Names (SAN).

    Two modes:
    - SelfSigned: Generate self-signed certificate (LAB)
    - CertificateRequest: Generate certificate request for CA signing (PRODUCTION)

    Configuration is read from config.ini (hierarchical):
    - optional\config.ini (if exists)
    - root config.ini (fallback)

.PARAMETER Mode
    - SelfSigned: Generate self-signed certificate (LAB)
    - CertificateRequest: Generate certificate request for CA (PRODUCTION)

.PARAMETER DNSAlias
    Optional DNS alias for DNS cutover scenario (e.g., OLDSQLFCI)
    If not specified, uses FCIName from config.ini

.PARAMETER ValidityYears
    Certificate validity in years (default: 5)
    Only for SelfSigned mode

.EXAMPLE
    # LAB: Generate self-signed certificate
    .\Generate-SQLServerCertificate.ps1 -Mode SelfSigned

.EXAMPLE
    # LAB: Self-signed with DNS alias (for cutover testing)
    .\Generate-SQLServerCertificate.ps1 -Mode SelfSigned -DNSAlias "OLDSQLFCI"

.EXAMPLE
    # PRODUCTION: Generate certificate request
    .\Generate-SQLServerCertificate.ps1 -Mode CertificateRequest -DNSAlias "OLDSQLFCI"

.NOTES
    Author: István Sáfár
    Date: 2025-02-03

    Certificate Structure:
    - Subject (CN): Primary DNS name (DNSAlias or FCIName)
    - SAN: All DNS names (FCI VNN, Node names, Alias)

    LAB: Self-signed certificate installed to Local Computer\Personal
    PRODUCTION: .req file generated, send to CA for signing
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('SelfSigned', 'CertificateRequest')]
    [string]$Mode,

    [string]$DNSAlias,

    [int]$ValidityYears = 5
)

$ErrorActionPreference = "Stop"

# ============================================================================
# Import Config Helper
# ============================================================================
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir

# Check for optional\config.ini first (hierarchical)
$ConfigPath = Join-Path $ScriptDir "config.ini"
if (Test-Path $ConfigPath) {
    Write-Host "[INFO] Using optional\config.ini" -ForegroundColor Cyan
} else {
    Write-Host "[INFO] Using root config.ini" -ForegroundColor Cyan
}

Import-Module "$RootDir\ConfigHelper.psm1" -Force

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  SQL Server Certificate Generator" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ============================================================================
# Read Configuration
# ============================================================================
Write-Host "[STEP 1] Reading configuration..." -ForegroundColor Yellow
Write-Host ""

$Config = Get-Config

$FCIName = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIName"
$FCIIP = Get-ConfigValue -Config $Config -Section "FCI" -Key "FCIIP"
$Node1 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node1"
$Node2 = Get-ConfigValue -Config $Config -Section "Nodes" -Key "Node2"
$Domain = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"

Write-Host "  FCI Name: $FCIName" -ForegroundColor White
Write-Host "  FCI IP: $FCIIP" -ForegroundColor White
Write-Host "  Node1: $Node1" -ForegroundColor White
Write-Host "  Node2: $Node2" -ForegroundColor White
Write-Host "  Domain: $Domain" -ForegroundColor White

if ($DNSAlias) {
    Write-Host "  DNS Alias: $DNSAlias (for DNS cutover)" -ForegroundColor Cyan
}

Write-Host ""

# ============================================================================
# Build SAN List
# ============================================================================
Write-Host "[STEP 2] Building Subject Alternative Names (SAN)..." -ForegroundColor Yellow
Write-Host ""

$SANs = @()

# Primary name (Subject CN)
if ($DNSAlias) {
    $SubjectName = "$DNSAlias.$Domain"
    $SANs += "$DNSAlias.$Domain"
    $SANs += "$DNSAlias"
} else {
    $SubjectName = "$FCIName.$Domain"
}

# FCI VNN (always include)
$SANs += "$FCIName.$Domain"
$SANs += "$FCIName"

# Node names (always include)
$SANs += "$Node1.$Domain"
$SANs += "$Node1"
$SANs += "$Node2.$Domain"
$SANs += "$Node2"

# Remove duplicates
$SANs = $SANs | Select-Object -Unique

Write-Host "  Subject Name (CN): $SubjectName" -ForegroundColor Green
Write-Host ""
Write-Host "  Subject Alternative Names (SAN):" -ForegroundColor Cyan
foreach ($san in $SANs) {
    Write-Host "    - $san" -ForegroundColor White
}
Write-Host ""

# ============================================================================
# MODE: Self-Signed Certificate (LAB)
# ============================================================================
if ($Mode -eq 'SelfSigned') {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  MODE: Self-Signed Certificate (LAB)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Generating self-signed certificate..." -ForegroundColor Cyan
    Write-Host "  Validity: $ValidityYears years" -ForegroundColor White
    Write-Host "  Store: Local Computer\Personal" -ForegroundColor White
    Write-Host ""

    try {
        # Build DnsName parameter for SAN
        $DnsNameParam = $SANs

        # Generate certificate
        $cert = New-SelfSignedCertificate `
            -Subject "CN=$SubjectName" `
            -DnsName $DnsNameParam `
            -CertStoreLocation "Cert:\LocalMachine\My" `
            -KeyExportPolicy Exportable `
            -KeySpec KeyExchange `
            -KeyLength 2048 `
            -KeyAlgorithm RSA `
            -HashAlgorithm SHA256 `
            -NotAfter (Get-Date).AddYears($ValidityYears) `
            -FriendlyName "SQL Server FCI - $SubjectName" `
            -TextExtension @("2.5.29.37={text}1.3.6.1.5.5.7.3.1")  # Server Authentication

        Write-Host "[OK] Certificate generated successfully!" -ForegroundColor Green
        Write-Host ""

        # Display certificate info
        Write-Host "[CERTIFICATE INFO]:" -ForegroundColor Cyan
        Write-Host "  Thumbprint: $($cert.Thumbprint)" -ForegroundColor White
        Write-Host "  Subject: $($cert.Subject)" -ForegroundColor White
        Write-Host "  Issuer: $($cert.Issuer)" -ForegroundColor White
        Write-Host "  Valid From: $($cert.NotBefore)" -ForegroundColor White
        Write-Host "  Valid To: $($cert.NotAfter)" -ForegroundColor White
        Write-Host "  Store: Cert:\LocalMachine\My\$($cert.Thumbprint)" -ForegroundColor White
        Write-Host ""

        # Export certificate (for copying to other nodes)
        $exportPath = Join-Path $ScriptDir "SQLServer_Certificate_$($cert.Thumbprint).pfx"
        $exportPassword = ConvertTo-SecureString -String "P@ssw0rd123!" -Force -AsPlainText

        Export-PfxCertificate -Cert $cert -FilePath $exportPath -Password $exportPassword | Out-Null

        Write-Host "[EXPORT] Certificate exported (for Node2 import):" -ForegroundColor Cyan
        Write-Host "  File: $exportPath" -ForegroundColor White
        Write-Host "  Password: P@ssw0rd123!" -ForegroundColor Yellow
        Write-Host ""

        # SQL Service Account permission (will be set manually later)
        Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "1. Grant SQL Service Account READ permission to private key:" -ForegroundColor White
        Write-Host "   certlm.msc → Personal → Certificates → $SubjectName → Right-click → All Tasks → Manage Private Keys" -ForegroundColor Gray
        Write-Host "   Add: vinco\sqlsvc (or your SQL service account) → Read permission" -ForegroundColor Gray
        Write-Host ""
        Write-Host "2. Copy certificate to Node2:" -ForegroundColor White
        Write-Host "   Copy-Item '$exportPath' \\$Node2\C$\Temp\" -ForegroundColor Gray
        Write-Host ""
        Write-Host "3. Import certificate on Node2:" -ForegroundColor White
        Write-Host "   `$pwd = ConvertTo-SecureString -String 'P@ssw0rd123!' -Force -AsPlainText" -ForegroundColor Gray
        Write-Host "   Import-PfxCertificate -FilePath 'C:\Temp\SQLServer_Certificate_$($cert.Thumbprint).pfx' -CertStoreLocation Cert:\LocalMachine\My -Password `$pwd" -ForegroundColor Gray
        Write-Host "   (Then grant permission on Node2 too)" -ForegroundColor Gray
        Write-Host ""
        Write-Host "4. Configure SQL Server to use certificate:" -ForegroundColor White
        Write-Host "   SQL Server Configuration Manager → Protocols for MSSQLSERVER → Properties → Certificate tab" -ForegroundColor Gray
        Write-Host "   Select: $SubjectName" -ForegroundColor Gray
        Write-Host ""
        Write-Host "5. Restart SQL Server:" -ForegroundColor White
        Write-Host "   Restart-Service MSSQLSERVER" -ForegroundColor Gray
        Write-Host ""
        Write-Host "6. Test connection (clients should NOT need TrustServerCertificate if they trust this cert):" -ForegroundColor White
        Write-Host "   sqlcmd -S $FCIName -E -Q `"SELECT @@SERVERNAME`"" -ForegroundColor Gray
        Write-Host ""

        Write-Host "[NOTE] Self-signed certificates require client trust:" -ForegroundColor Yellow
        Write-Host "  Option 1: Export .cer (without private key) and distribute to clients' Trusted Root" -ForegroundColor White
        Write-Host "  Option 2: Use TrustServerCertificate=True in connection strings" -ForegroundColor White
        Write-Host ""

    } catch {
        Write-Host "[ERROR] Certificate generation failed: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

# ============================================================================
# MODE: Certificate Request (PRODUCTION)
# ============================================================================
elseif ($Mode -eq 'CertificateRequest') {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host "  MODE: Certificate Request (PRODUCTION)" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host ""

    Write-Host "[INFO] Generating certificate request for CA signing..." -ForegroundColor Cyan
    Write-Host ""

    # Build SAN string for Extensions section
    $sanLines = @()
    $sanLines += '2.5.29.17 = "{text}"'
    foreach ($san in $SANs) {
        $sanLines += "_continue_ = `"dns=$san&`""
    }
    $sanSection = $sanLines -join "`r`n"

    # Build INF file for certificate request
    $infContent = @"
[Version]
Signature = "`$Windows NT$"

[NewRequest]
Subject = "CN=$SubjectName"
KeySpec = 1
KeyLength = 2048
Exportable = TRUE
MachineKeySet = TRUE
SMIME = FALSE
PrivateKeyArchive = FALSE
UserProtected = FALSE
UseExistingKeySet = FALSE
ProviderName = "Microsoft RSA SChannel Cryptographic Provider"
ProviderType = 12
RequestType = PKCS10
KeyUsage = 0xa0
HashAlgorithm = SHA256

[EnhancedKeyUsageExtension]
OID=1.3.6.1.5.5.7.3.1 ; Server Authentication

[Extensions]
$sanSection

[RequestAttributes]
CertificateTemplate = WebServer
"@

    $infPath = Join-Path $ScriptDir "SQLServer_CertRequest.inf"
    $reqPath = Join-Path $ScriptDir "SQLServer_CertRequest.req"

    try {
        # Write INF file
        $infContent | Out-File -FilePath $infPath -Encoding ASCII -Force
        Write-Host "[OK] INF file created: $infPath" -ForegroundColor Green

        # Generate certificate request
        $result = & certreq -new $infPath $reqPath 2>&1

        if (Test-Path $reqPath) {
            Write-Host "[OK] Certificate request generated: $reqPath" -ForegroundColor Green
            Write-Host ""

            # Display request content
            Write-Host "[CERTIFICATE REQUEST CONTENT]:" -ForegroundColor Cyan
            Write-Host ""
            Get-Content $reqPath | Write-Host -ForegroundColor White
            Write-Host ""

            Write-Host "[NEXT STEPS]:" -ForegroundColor Yellow
            Write-Host ""
            Write-Host "1. Submit certificate request to CA:" -ForegroundColor White
            Write-Host "   - Open Certificate Authority MMC (certsrv.msc)" -ForegroundColor Gray
            Write-Host "   - Right-click → All Tasks → Submit New Request" -ForegroundColor Gray
            Write-Host "   - Select: $reqPath" -ForegroundColor Gray
            Write-Host "   - OR use web enrollment: https://CA-SERVER/certsrv" -ForegroundColor Gray
            Write-Host ""
            Write-Host "2. After CA approves, download certificate (.cer file)" -ForegroundColor White
            Write-Host ""
            Write-Host "3. Install certificate:" -ForegroundColor White
            Write-Host "   certreq -accept SQLServer_Certificate.cer" -ForegroundColor Gray
            Write-Host ""
            Write-Host "4. Grant SQL Service Account permission to private key (same as self-signed)" -ForegroundColor White
            Write-Host ""
            Write-Host "5. Export certificate (with private key) for Node2:" -ForegroundColor White
            Write-Host "   certlm.msc → Export as .pfx → Copy to Node2 → Import on Node2" -ForegroundColor Gray
            Write-Host ""
            Write-Host "6. Configure SQL Server and restart (same as self-signed)" -ForegroundColor White
            Write-Host ""

        } else {
            Write-Host "[ERROR] Certificate request generation failed!" -ForegroundColor Red
            Write-Host $result -ForegroundColor Red
            exit 1
        }

    } catch {
        Write-Host "[ERROR] Certificate request failed: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Certificate Generation Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
