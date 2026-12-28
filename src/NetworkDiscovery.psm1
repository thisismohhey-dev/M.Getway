# M.Getway Route-Table-Driven Network & VPN Discovery (L2TP / RAS / TUN / Physical)

$script:VpnNamePattern = '(?i)(vpn|tap|tun|wintun|wireguard|openvpn|cisco|anyconnect|fortinet|l2tp|pptp|sstp|ikev2|ppp|ras|nord|express|proton|clash|sing-box|v2ray|nekoray|tailscale|zerotier|outline|warp|cloudflare|kerio|softether)'
$script:VirtualNonVpnPattern = '(?i)(hyper-v|vethernet|vmware|virtualbox|loopback|wsl|docker|teredo|isatap|6to4|radmin|hamachi)'

function Get-NetworkTopology {
    param(
        $Config = $null,
        [scriptblock]$MockDataProvider = $null
    )

    if ($MockDataProvider) {
        return (& $MockDataProvider)
    }

    $interfaces = @()
    $defaultRoutes = @()
    $vpnConnections = @()

    try {
        $defaultRoutes = @(Get-NetRoute -DestinationPrefix "0.0.0.0/0" -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop |
            Sort-Object { $_.RouteMetric + $_.InterfaceMetric })
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Failed to query 0.0.0.0/0 default routes" -Detail $_.Exception.Message
    }

    try {
        $vpnConnections = @(Get-VpnConnection -ErrorAction SilentlyContinue | Where-Object { $_.ConnectionStatus -eq "Connected" })
    } catch {
        Write-MGetwayLog -Level "DEBUG" -Component "NetworkDiscovery" -Message "Get-VpnConnection unavailable" -Detail $_.Exception.Message
    }

    $ipConfigs = @()
    try {
        $ipConfigs = @(Get-NetIPConfiguration -ErrorAction Stop)
    } catch {
        Write-MGetwayLog -Level "ERROR" -Component "NetworkDiscovery" -Message "Get-NetIPConfiguration failed" -Detail $_.Exception.Message
    }

    $adaptersMap = @{}
    try {
        foreach ($a in (Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
            $adaptersMap[$a.ifIndex] = $a
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Get-NetAdapter failed" -Detail $_.Exception.Message
    }

    $ipIfMap = @{}
    try {
        foreach ($iif in (Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
            $ipIfMap[$iif.ifIndex] = $iif
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Get-NetIPInterface failed" -Detail $_.Exception.Message
    }

    $vpnNameSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($vc in $vpnConnections) { [void]$vpnNameSet.Add($vc.Name) }

    $physicalList = @()
    $vpnList = @()

    foreach ($cfg in $ipConfigs) {
        $idx = $cfg.InterfaceIndex
        $nic = $adaptersMap[$idx]
        $iif = $ipIfMap[$idx]

        $status = if ($nic) { "$($nic.Status)" } elseif ($iif) { "$($iif.ConnectionState)" } else { "Unknown" }
        $isUp = ($status -eq "Up" -or $status -eq "Connected")
        $gw = if ($cfg.IPv4DefaultGateway) { ($cfg.IPv4DefaultGateway | Select-Object -First 1).NextHop } else { $null }
        $ipv4 = if ($cfg.IPv4Address) { ($cfg.IPv4Address | Select-Object -First 1).IPAddress } else { $null }
        $ifMetric = if ($iif) { [int]$iif.InterfaceMetric } else { 999 }
        $desc = if ($nic) { "$($nic.InterfaceDescription)" } else { "$($cfg.InterfaceAlias)" }
        $isHardware = if ($nic) { [bool]$nic.HardwareInterface } else { $false }

        $dnsServers = @()
        try {
            $dnsObj = Get-DnsClientServerAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue
            if ($dnsObj -and $dnsObj.ServerAddresses) {
                $dnsServers = @($dnsObj.ServerAddresses | Where-Object { $_ -and $_ -notmatch '^127\.' })
            }
        } catch {}

        # Route-table-driven default route check
        $defRoute = $defaultRoutes | Where-Object { $_.InterfaceIndex -eq $idx } | Select-Object -First 1
        $hasDefaultRoute = ($null -ne $defRoute)
        $effMetric = if ($defRoute) { [int]($defRoute.RouteMetric + $defRoute.InterfaceMetric) } else { 9999 }

        # Classify Role accurately (RAS/L2TP often has NextHop 0.0.0.0 on PPP interface + matches Get-VpnConnection name)
        $isRasVpn = $vpnNameSet.Contains($cfg.InterfaceAlias) -or ($desc -match '(?i)(WAN Miniport|L2TP|PPTP|SSTP|IKEv2|PPP)')
        $isTunVpn = ($desc -match $script:VpnNamePattern) -or ($cfg.InterfaceAlias -match $script:VpnNamePattern)
        $isOtherVirtual = ($desc -match $script:VirtualNonVpnPattern) -or ($cfg.InterfaceAlias -match $script:VirtualNonVpnPattern)

        $role = "Other"
        $vpnType = ""
        if ($isRasVpn) {
            $role = "VPN"
            $vcMatch = $vpnConnections | Where-Object { $_.Name -eq $cfg.InterfaceAlias } | Select-Object -First 1
            $vpnType = if ($vcMatch) { "$($vcMatch.TunnelType) (RAS)" } else { "L2TP/RAS" }
        } elseif ($isTunVpn) {
            $role = "VPN"
            $vpnType = "TUN/TAP"
        } elseif ($isOtherVirtual) {
            $role = "Virtual"
        } elseif ($isHardware -and $gw) {
            $role = "Physical"
        } elseif ($gw -and $gw -ne "0.0.0.0") {
            $role = "Physical"
        }

        $obj = [PSCustomObject]@{
            InterfaceIndex   = $idx
            Index            = $idx
            Alias            = $cfg.InterfaceAlias
            Description      = $desc
            Status           = $status
            IsUp             = $isUp
            IPv4             = $ipv4
            Gateway          = $gw
            InterfaceMetric  = $ifMetric
            EffectiveMetric  = $effMetric
            HasDefaultRoute  = $hasDefaultRoute
            DNS              = $dnsServers
            IsHardware       = $isHardware
            Role             = $role
            VpnType          = $vpnType
        }

        $interfaces += $obj
        if ($isUp -and $role -eq "Physical" -and $gw -and $gw -ne "0.0.0.0") {
            $physicalList += $obj
        } elseif (($isUp -or $isRasVpn) -and $role -eq "VPN") {
            $vpnList += $obj
        }
    }

    # Sort physical candidates by InterfaceMetric ascending
    $physicalList = @($physicalList | Sort-Object InterfaceMetric, InterfaceIndex)

    # Determine primary active default route owner
    $primaryDefault = $defaultRoutes | Select-Object -First 1
    $vpnOwnsDefault = $false
    $activeVpn = $null

    if ($primaryDefault) {
        $vpnOnDefault = $vpnList | Where-Object { $_.InterfaceIndex -eq $primaryDefault.InterfaceIndex } | Select-Object -First 1
        if ($vpnOnDefault) {
            $vpnOwnsDefault = $true
            $activeVpn = $vpnOnDefault
        }
    }

    if (-not $activeVpn -and $vpnList.Count -gt 0) {
        $activeVpn = $vpnList | Select-Object -First 1
    }

    $vpnActive = ($null -ne $activeVpn) -or ($vpnConnections.Count -gt 0)
    $vpnName = if ($activeVpn) {
        $activeVpn.Alias
    } elseif ($vpnConnections.Count -gt 0) {
        $vpnConnections[0].Name
    } else {
        "None"
    }
    $vpnTypeLabel = if ($activeVpn -and $activeVpn.VpnType) {
        $activeVpn.VpnType
    } elseif ($vpnConnections.Count -gt 0) {
        "$($vpnConnections[0].TunnelType) (RAS)"
    } else {
        "None"
    }

    # Select physical adapter respecting preferredAdapter
    $selected = $null
    $pref = if ($Config -and $Config.settings -and $Config.settings.preferredAdapter) { $Config.settings.preferredAdapter } else { "Auto" }
    if ($pref -ne "Auto") {
        $selected = $physicalList | Where-Object { $_.Alias -eq $pref } | Select-Object -First 1
    }
    if (-not $selected -and $physicalList.Count -gt 0) {
        $selected = $physicalList | Select-Object -First 1
    }

    return [PSCustomObject]@{
        Physical            = $selected
        AllPhysical         = $physicalList
        AllInterfaces       = $interfaces
        DefaultRoutes       = $defaultRoutes
        VpnActive           = $vpnActive
        VpnName             = $vpnName
        VpnType             = $vpnTypeLabel
        VpnOwnsDefaultRoute = $vpnOwnsDefault
        VpnMode             = if (-not $vpnActive) { "Disconnected" } elseif ($vpnOwnsDefault) { "Full-Tunnel (Default Route)" } else { "Split-Tunnel (Specific Routes)" }
        VpnAdapters         = $vpnList
        VpnConnections      = $vpnConnections
        DiscoveredAt        = (Get-Date).ToUniversalTime().ToString("o")
    }
}

function Test-PhysicalGatewayReachable {
    param(
        [Parameter(Mandatory = $true)]$PhysicalAdapter
    )

    if (-not $PhysicalAdapter -or -not $PhysicalAdapter.Gateway) {
        return [PSCustomObject]@{ Reachable = $false; Reason = "No gateway configured" }
    }

    try {
        # Check neighbor table / on-link route on the exact InterfaceIndex
        $route = Find-NetRoute -RemoteIPAddress $PhysicalAdapter.Gateway -ErrorAction Stop | Select-Object -Last 1
        if ($route -and $route.InterfaceIndex -eq $PhysicalAdapter.InterfaceIndex) {
            return [PSCustomObject]@{ Reachable = $true; Reason = "Verified on-link via IfIndex $($PhysicalAdapter.InterfaceIndex)" }
        }
        return [PSCustomObject]@{ Reachable = $false; Reason = "Gateway $($PhysicalAdapter.Gateway) routes via IfIndex $($route.InterfaceIndex) instead of $($PhysicalAdapter.InterfaceIndex)" }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Gateway reachability check failed" -Detail $_.Exception.Message
        return [PSCustomObject]@{ Reachable = $false; Reason = $_.Exception.Message }
    }
}

Export-ModuleMember -Function Get-NetworkTopology, Test-PhysicalGatewayReachable
