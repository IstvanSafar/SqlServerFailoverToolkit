# 1️⃣ Check if NAT already exists
$nat = Get-NetNat -Name "LabNAT" -ErrorAction SilentlyContinue
if ($nat) {
    Write-Output "LabNAT already exists, nothing to do."
} else {
    Write-Output "LabNAT not found, creating..."
    
    # 2️⃣ Set the host vEthernet (Default Switch) IP for the lab network
    $vSwitch = "vEthernet (Default Switch)"
    $ip = "172.18.160.1"
    $prefixLength = 20

    # Check if the vSwitch already has an IP
    $existingIP = Get-NetIPAddress -InterfaceAlias $vSwitch -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($existingIP) {
        Write-Output "Interface already has an IP: $($existingIP.IPAddress), no changes made."
    } else {
        New-NetIPAddress -IPAddress $ip -PrefixLength $prefixLength -InterfaceAlias $vSwitch
        Write-Output "IP configured on vSwitch: $ip/$prefixLength"
    }

    # 3️⃣ Create NAT for the VMs
    New-NetNat -Name "LabNAT" -InternalIPInterfaceAddressPrefix "172.18.160.0/20"
    Write-Output "LabNAT created for the 172.18.160.0/20 range."
}

# 4️⃣ Check NAT status
Get-NetNat
