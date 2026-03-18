<#
.SYNOPSIS
    Switches DNS A record to point to new FCI IP address.

.DESCRIPTION
    EGYSZERŰ MEGOLDÁS - Nincs új név, nincs alias!

    Az eredeti connection string változatlan marad.
    A DNS háttérben átirányítja a régi nevet az új IP-re.

    SCENARIO:
    - Régi FCI: OLDSQLFCI (172.18.171.100)
    - Új FCI: NEWSQLFCI (172.18.171.58)
    - Connection String: Server=OLDSQLFCI;Database=... (VÁLTOZATLAN!)

    PARALLEL RUNNING:
    - OLDSQLFCI (DNS) → 172.18.171.100 (régi FCI IP - production)
    - NEWSQLFCI (DNS) → 172.18.171.58 (új FCI, teszteléshez)

    CUTOVER:
    - OLDSQLFCI (DNS) → 172.18.171.58 (ÚJ FCI IP!)
    - NEWSQLFCI (DNS) → 172.18.171.58 (ugyanaz)

    Eredmény:
    - Application ugyanazt a connection string-et használja
    - Nincs változás client oldalon (100-200 gép)
    - Csak DNS rekord módosul Domain Controller-en

.PARAMETER DNSName
    The DNS name to modify (e.g., OLDSQLFCI)

.PARAMETER NewIPAddress
    The new IP address to point to (e.g., 172.18.171.58 - new FCI IP)

.PARAMETER DomainName
    Domain name (default: from config.ini)

.PARAMETER ShowCurrent
    Just display current DNS records without making changes

.EXAMPLE
    .\04-SwitchDNSRecord.ps1 -DNSName "OLDSQLFCI" -NewIPAddress "172.18.171.58"
    # Switches OLDSQLFCI to point to new FCI IP (cutover)

.EXAMPLE
    .\04-SwitchDNSRecord.ps1 -DNSName "OLDSQLFCI" -ShowCurrent
    # Shows current DNS A record for OLDSQLFCI

.NOTES
    Author: István Sáfár
    Date: 2025-10-31
    Prerequisites:
    - Run on Domain Controller
    - Domain Admin rights
    - DNS Server role installed

    ELŐNYÖK:
    - Nincs SQL Client Alias szükség (100-200 gépen)
    - Connection string NEM változik (egyáltalán!)
    - Központi kezelés (csak DC-n)
    - Gyors cutover (< 1 perc)
    - Automatic propagation minden client-nek
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$DNSName,

    [Parameter(Mandatory=$false)]
    [string]$NewIPAddress,

    [Parameter(Mandatory=$false)]
    [string]$DomainName = $null,

    [switch]$ShowCurrent
)

Write-Host "`n============================================================" -ForegroundColor Cyan
Write-Host "  DNS A Record Switch - FCI IP Migration" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# Import config if domain name not specified
if (-not $DomainName) {
    $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $RootDir = Split-Path -Parent $ScriptDir

    Import-Module "$RootDir\ConfigHelper.psm1" -Force

    # Read config - uses ROOT config.ini (DC scripts should use common settings)
    $Config = Get-Config
    $DomainName = Get-ConfigValue -Config $Config -Section "General" -Key "DomainName"
}

# Check admin rights
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "[ERROR] This script requires Administrator rights!" -ForegroundColor Red
    exit 1
}

# Check DNS module
try {
    Import-Module DnsServer -ErrorAction Stop
} catch {
    Write-Host "[ERROR] DNS Server module not available!" -ForegroundColor Red
    Write-Host "[INFO] This script must run on a Domain Controller with DNS role" -ForegroundColor Yellow
    exit 1
}

# ============================================================================
# Function: Show Current DNS Record
# ============================================================================
function Show-CurrentDNSRecord {
    param(
        [string]$Name,
        [string]$Zone
    )

    Write-Host "[INFO] Current DNS configuration for: $Name.$Zone" -ForegroundColor Cyan
    Write-Host ""

    try {
        # Get A record
        $aRecord = Get-DnsServerResourceRecord -ZoneName $Zone -Name $Name -RRType A -ErrorAction Stop

        Write-Host "  DNS Name:    $Name.$Zone" -ForegroundColor White
        Write-Host "  Record Type: A (IPv4 Address)" -ForegroundColor White
        Write-Host "  IP Address:  $($aRecord.RecordData.IPv4Address)" -ForegroundColor Green
        Write-Host "  TTL:         $($aRecord.TimeToLive)" -ForegroundColor White

    } catch {
        Write-Host "[WARNING] No A record found for: $Name.$Zone" -ForegroundColor Yellow
        Write-Host "[INFO] Error: $($_.Exception.Message)" -ForegroundColor Gray
    }

    Write-Host ""

    # Check for CNAME (shouldn't exist if using A record)
    $cnameRecord = Get-DnsServerResourceRecord -ZoneName $Zone -Name $Name -RRType CNAME -ErrorAction SilentlyContinue

    if ($cnameRecord) {
        Write-Host "[WARNING] CNAME record also exists!" -ForegroundColor Yellow
        Write-Host "  CNAME: $Name.$Zone → $($cnameRecord.RecordData.HostNameAlias)" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "[INFO] For FCI, you should use A record, not CNAME" -ForegroundColor Cyan
        Write-Host "[INFO] Consider removing CNAME and using A record only" -ForegroundColor Cyan
    }
}

# ============================================================================
# Main Logic
# ============================================================================

$fullDNSName = "$DNSName.$DomainName"

if ($ShowCurrent) {
    # Show current configuration
    Show-CurrentDNSRecord -Name $DNSName -Zone $DomainName
    exit 0
}

if (-not $NewIPAddress) {
    Write-Host "[ERROR] -NewIPAddress is required!" -ForegroundColor Red
    Write-Host "[INFO] Usage: .\04-SwitchDNSRecord.ps1 -DNSName 'OLDSQLFCI' -NewIPAddress '172.18.171.58'" -ForegroundColor Yellow
    exit 1
}

Write-Host "[MODE] Switch DNS A Record" -ForegroundColor Green
Write-Host "[INFO] DNS Name:      $fullDNSName" -ForegroundColor Cyan
Write-Host "[INFO] New IP:        $NewIPAddress" -ForegroundColor Cyan
Write-Host ""

# Show current configuration
Write-Host "[CURRENT CONFIGURATION]:" -ForegroundColor Yellow
Show-CurrentDNSRecord -Name $DNSName -Zone $DomainName

# Confirmation
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host "  CONFIRMATION - This will affect ALL clients!" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Yellow
Write-Host ""
Write-Host "[WHAT WILL HAPPEN]:" -ForegroundColor Cyan
Write-Host "  DNS Record: $fullDNSName" -ForegroundColor White
Write-Host "  Will point to NEW IP: $NewIPAddress" -ForegroundColor White
Write-Host ""
Write-Host "  ALL applications connecting to '$fullDNSName'" -ForegroundColor White
Write-Host "  will be redirected to the new IP address!" -ForegroundColor White
Write-Host ""
Write-Host "[IMPACT]:" -ForegroundColor Red
Write-Host "  - 100-200 client machines affected" -ForegroundColor White
Write-Host "  - DNS cache propagation may take a few minutes" -ForegroundColor White
Write-Host "  - Applications may need reconnection" -ForegroundColor White
Write-Host ""

$confirm = Read-Host "Proceed with DNS switch? (Type 'YES' to continue)"
if ($confirm -ne 'YES') {
    Write-Host "[INFO] Operation cancelled" -ForegroundColor Yellow
    exit 0
}

Write-Host ""

# ============================================================================
# Get existing record
# ============================================================================
try {
    $oldRecord = Get-DnsServerResourceRecord -ZoneName $DomainName -Name $DNSName -RRType A -ErrorAction Stop
    Write-Host "[INFO] Found existing A record" -ForegroundColor Cyan
    Write-Host "  Old IP: $($oldRecord.RecordData.IPv4Address)" -ForegroundColor Gray

} catch {
    Write-Host "[WARNING] No existing A record found for: $DNSName" -ForegroundColor Yellow
    Write-Host "[INFO] Will create new A record" -ForegroundColor Cyan
    $oldRecord = $null
}

# ============================================================================
# Update or Create DNS A Record
# ============================================================================
try {
    if ($oldRecord) {
        # Update existing record
        Write-Host "[INFO] Updating DNS A record..." -ForegroundColor Cyan

        # Create new record with same properties but new IP
        $newRecord = $oldRecord.Clone()
        $newRecord.RecordData.IPv4Address = [System.Net.IPAddress]::Parse($NewIPAddress)

        # Replace old record with new
        Set-DnsServerResourceRecord -ZoneName $DomainName -OldInputObject $oldRecord -NewInputObject $newRecord -ErrorAction Stop

        Write-Host "[OK] DNS A record updated!" -ForegroundColor Green
        Write-Host "  $fullDNSName: $($oldRecord.RecordData.IPv4Address) → $NewIPAddress" -ForegroundColor Green

    } else {
        # Create new record
        Write-Host "[INFO] Creating new DNS A record..." -ForegroundColor Cyan

        Add-DnsServerResourceRecordA -ZoneName $DomainName -Name $DNSName -IPv4Address $NewIPAddress -ErrorAction Stop

        Write-Host "[OK] DNS A record created!" -ForegroundColor Green
        Write-Host "  $fullDNSName → $NewIPAddress" -ForegroundColor Green
    }

} catch {
    Write-Host "[ERROR] Failed to update DNS record: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ============================================================================
# Verify Change
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Verification" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

Show-CurrentDNSRecord -Name $DNSName -Zone $DomainName

# Test DNS resolution
Write-Host "[INFO] Testing DNS resolution..." -ForegroundColor Cyan
try {
    $resolution = Resolve-DnsName -Name $fullDNSName -Type A -ErrorAction Stop

    if ($resolution.IPAddress -eq $NewIPAddress) {
        Write-Host "[OK] DNS resolution successful!" -ForegroundColor Green
        Write-Host "  $fullDNSName → $($resolution.IPAddress)" -ForegroundColor Green
    } else {
        Write-Host "[WARNING] DNS resolves to: $($resolution.IPAddress)" -ForegroundColor Yellow
        Write-Host "[INFO] Expected: $NewIPAddress" -ForegroundColor Cyan
        Write-Host "[INFO] DNS cache may need time to propagate" -ForegroundColor Cyan
    }

} catch {
    Write-Host "[WARNING] DNS resolution test failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ============================================================================
# Summary and Next Steps
# ============================================================================
Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  DNS Switch Complete!" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[SUMMARY]:" -ForegroundColor Green
Write-Host "  DNS Name: $fullDNSName" -ForegroundColor White
Write-Host "  New IP:   $NewIPAddress" -ForegroundColor White
Write-Host ""
Write-Host "[CLIENT IMPACT]:" -ForegroundColor Yellow
Write-Host "  - Connection String: UNCHANGED!" -ForegroundColor Green
Write-Host "    Server=$DNSName;Database=... (még mindig ez!)" -ForegroundColor White
Write-Host ""
Write-Host "  - DNS cache flush (optional, gyorsítja):" -ForegroundColor Cyan
Write-Host "    Client gépeken: ipconfig /flushdns" -ForegroundColor Gray
Write-Host ""
Write-Host "  - Application reconnection may be needed" -ForegroundColor Cyan
Write-Host ""
Write-Host "[ROLLBACK]:" -ForegroundColor Yellow
Write-Host "  If needed, run this script again with old IP:" -ForegroundColor White

if ($oldRecord) {
    Write-Host "  .\04-SwitchDNSRecord.ps1 -DNSName '$DNSName' -NewIPAddress '$($oldRecord.RecordData.IPv4Address)'" -ForegroundColor Gray
}

Write-Host ""
Write-Host "[VERIFICATION]:" -ForegroundColor Cyan
Write-Host "  1. Test connection from client:" -ForegroundColor White
Write-Host "     sqlcmd -S $DNSName -Q `"SELECT @@SERVERNAME`"" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Check which server it connects to:" -ForegroundColor White
Write-Host "     Should return: (new FCI server name)" -ForegroundColor Gray
Write-Host ""
Write-Host "[DNS PROPAGATION]:" -ForegroundColor Cyan
Write-Host "  - Internal DNS: 1-5 minutes (TTL dependent)" -ForegroundColor White
Write-Host "  - Client cache: Flush with 'ipconfig /flushdns'" -ForegroundColor White
Write-Host "  - Application pool: May need app restart" -ForegroundColor White
Write-Host ""
