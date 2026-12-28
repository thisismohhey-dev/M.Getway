# M.Getway Route-Table + .NET Hybrid Network & VPN Discovery (L2TP / RAS / TUN / Physical)

$script:VpnNamePattern = '(?i)(\b(vpn|tap|tun|wintun|wireguard|openvpn|cisco|anyconnect|fortinet|l2tp|pptp|sstp|ikev2|ppp|ras|nordvpn|expressvpn|protonvpn|clash|v2ray|nekoray|tailscale|zerotier|outline|warp|cloudflare|kerio|softether)\b|sing-box|singbox|sing-tun|sing_tun)'
$script:VirtualNonVpnPattern = '(?i)(hyper-v|vethernet|vmware|virtualbox|loopback|wsl|docker|teredo|isatap|6to4|radmin|hamachi)'

function Get-DotNetInterfaceMap {
    $map = @{}
    try {
        foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            try {
                $props = $ni.GetIPProperties()
                $v4Props = $null
                try { $v4Props = $props.GetIPv4Properties() } catch {}
                if (-not $v4Props) { continue }

                $idx = [int]$v4Props.Index
                $ipv4 = ($props.UnicastAddresses |
                    Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                    ForEach-Object { $_.Address.IPAddressToString } |
                    Select-Object -First 1)

                $gw4 = ($props.GatewayAddresses |
                    Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                    ForEach-Object { $_.Address.IPAddressToString } |
                    Where-Object { $_ -and $_ -ne "0.0.0.0" } |
                    Select-Object -First 1)

                $dns4 = @($props.DnsAddresses |
                    Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                    ForEach-Object { $_.IPAddressToString } |
                    Where-Object { $_ -and $_ -notmatch '^127\.' })

                $map[$idx] = [PSCustomObject]@{
                    InterfaceIndex = $idx
                    Alias          = $ni.Name
                    Description    = $ni.Description
                    Status         = "$($ni.OperationalStatus)"
                    IsUp           = ($ni.OperationalStatus -eq [System.Net.NetworkInformation.OperationalStatus]::Up)
                    Type           = "$($ni.NetworkInterfaceType)"
                    IPv4           = $ipv4
                    Gateway        = $gw4
                    DNS            = $dns4
                }
            } catch {}
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message ".NET NetworkInterface enumeration failed" -Detail $_.Exception.Message
    }
    return $map
}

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
    $dotNetMap = Get-DotNetInterfaceMap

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

    $ipConfigsMap = @{}
    try {
        foreach ($c in (Get-NetIPConfiguration -ErrorAction Stop)) {
            $ipConfigsMap[[int]$c.InterfaceIndex] = $c
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Get-NetIPConfiguration unavailable; using .NET NetworkInterface fallback" -Detail $_.Exception.Message
    }

    $adaptersMap = @{}
    try {
        foreach ($a in (Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
            $adaptersMap[[int]$a.ifIndex] = $a
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Get-NetAdapter failed" -Detail $_.Exception.Message
    }

    $ipIfMap = @{}
    try {
        foreach ($iif in (Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
            $ipIfMap[[int]$iif.ifIndex] = $iif
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Get-NetIPInterface failed" -Detail $_.Exception.Message
    }

    $vpnNameSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($vc in $vpnConnections) { [void]$vpnNameSet.Add($vc.Name) }

    # Union of all interface indices from NetTCPIP and .NET NetworkInterface
    $allIndices = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($k in $ipConfigsMap.Keys) { [void]$allIndices.Add([int]$k) }
    foreach ($k in $dotNetMap.Keys)    { [void]$allIndices.Add([int]$k) }

    $physicalList = @()
    $vpnList = @()

    foreach ($idx in ($allIndices | Sort-Object)) {
        $cfg = $ipConfigsMap[$idx]
        $dni = $dotNetMap[$idx]
        $nic = $adaptersMap[$idx]
        $iif = $ipIfMap[$idx]

        $alias = if ($cfg -and $cfg.InterfaceAlias) { $cfg.InterfaceAlias } elseif ($dni) { $dni.Alias } elseif ($nic) { $nic.Name } else { "If-$idx" }
        $desc  = if ($nic -and $nic.InterfaceDescription) { "$($nic.InterfaceDescription)" } elseif ($dni -and $dni.Description) { "$($dni.Description)" } else { "$alias" }

        $status = if ($dni) { $dni.Status } elseif ($nic) { "$($nic.Status)" } elseif ($cfg -and $cfg.NetAdapter) { "$($cfg.NetAdapter.Status)" } elseif ($iif) { "$($iif.ConnectionState)" } else { "Unknown" }
        $isUp = ($status -eq "Up" -or $status -eq "Connected")

        # IPv4 address (NetTCPIP -> .NET fallback)
        $ipv4 = $null
        if ($cfg -and $cfg.IPv4Address) {
            $ipv4 = ($cfg.IPv4Address | Select-Object -First 1).IPAddress
        }
        if (-not $ipv4 -and $dni) { $ipv4 = $dni.IPv4 }

        # IPv4 Gateway (NetTCPIP -> defaultRoutes -> .NET IPv4 GatewayAddresses fallback)
        $gw = $null
        if ($cfg -and $cfg.IPv4DefaultGateway) {
            $gw = ($cfg.IPv4DefaultGateway | Where-Object { $_.NextHop -and $_.NextHop -ne "0.0.0.0" } | Select-Object -First 1).NextHop
        }
        if (-not $gw) {
            $drGw = $defaultRoutes | Where-Object { $_.InterfaceIndex -eq $idx -and $_.NextHop -and $_.NextHop -ne "0.0.0.0" } | Select-Object -First 1
            if ($drGw) { $gw = $drGw.NextHop }
        }
        if (-not $gw -and $dni -and $dni.Gateway) {
            $gw = $dni.Gateway
        }

        $ifMetric = if ($iif) { [int]$iif.InterfaceMetric } else { 50 }
        $isHardware = if ($nic) { [bool]$nic.HardwareInterface } elseif ($dni) { ($dni.Type -in @("Ethernet", "Wireless80211", "GigabitEthernet")) } else { $false }

        $dnsServers = @()
        try {
            $dnsObj = Get-DnsClientServerAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue
            if ($dnsObj -and $dnsObj.ServerAddresses) {
                $dnsServers = @($dnsObj.ServerAddresses | Where-Object { $_ -and $_ -notmatch '^127\.' })
            }
        } catch {}
        if ($dnsServers.Count -eq 0 -and $dni -and $dni.DNS) {
            $dnsServers = @($dni.DNS)
        }

        $defRoute = $defaultRoutes | Where-Object { $_.InterfaceIndex -eq $idx } | Select-Object -First 1
        $hasDefaultRoute = ($null -ne $defRoute)
        $effMetric = if ($defRoute) { [int]($defRoute.RouteMetric + $defRoute.InterfaceMetric) } else { 9999 }

        $isRasVpn = $vpnNameSet.Contains($alias) -or ($desc -match '(?i)(WAN Miniport|\b(L2TP|PPTP|SSTP|IKEv2|PPP)\b)')
        $isOtherVirtual = ($desc -match $script:VirtualNonVpnPattern) -or ($alias -match $script:VirtualNonVpnPattern)
        $isTunVpn = (-not $isHardware) -and (($desc -match $script:VpnNamePattern) -or ($alias -match $script:VpnNamePattern))
        if (-not $isTunVpn -and $dni -and $dni.Type -eq "53" -and (($desc -match $script:VpnNamePattern) -or ($alias -match $script:VpnNamePattern))) {
            $isTunVpn = $true
        }

        $role = "Other"
        $vpnType = ""
        if ($isRasVpn) {
            $role = "VPN"
            $vcMatch = $vpnConnections | Where-Object { $_.Name -eq $alias } | Select-Object -First 1
            $vpnType = if ($vcMatch) { "$($vcMatch.TunnelType) (RAS)" } else { "L2TP/RAS" }
        } elseif ($isTunVpn) {
            $role = "VPN"
            $vpnType = "TUN/TAP"
        } elseif ($isOtherVirtual) {
            $role = "Virtual"
        } elseif ($isHardware -and $gw -and $gw -ne "0.0.0.0") {
            $role = "Physical"
        } elseif ($gw -and $gw -ne "0.0.0.0") {
            $role = "Physical"
        }

        $obj = [PSCustomObject]@{
            InterfaceIndex   = $idx
            Index            = $idx
            Alias            = $alias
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

    $physicalList = @($physicalList | Sort-Object InterfaceMetric, InterfaceIndex)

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
        $route = Find-NetRoute -RemoteIPAddress $PhysicalAdapter.Gateway -ErrorAction Stop | Select-Object -Last 1
        if ($route -and $route.InterfaceIndex -eq $PhysicalAdapter.InterfaceIndex) {
            return [PSCustomObject]@{ Reachable = $true; Reason = "Verified on-link via IfIndex $($PhysicalAdapter.InterfaceIndex)" }
        }
        return [PSCustomObject]@{ Reachable = $false; Reason = "Gateway $($PhysicalAdapter.Gateway) routes via IfIndex $($route.InterfaceIndex) instead of $($PhysicalAdapter.InterfaceIndex)" }
    } catch {
        # Fallback: verify adapter is Up and has IPv4 + Gateway in .NET NetworkInterface
        $dn = Get-DotNetInterfaceMap
        $ni = $dn[[int]$PhysicalAdapter.InterfaceIndex]
        if ($ni -and $ni.IsUp -and $ni.Gateway -eq $PhysicalAdapter.Gateway) {
            return [PSCustomObject]@{ Reachable = $true; Reason = "Verified via .NET NetworkInterface (IfIndex $($PhysicalAdapter.InterfaceIndex))" }
        }
        Write-MGetwayLog -Level "WARN" -Component "NetworkDiscovery" -Message "Gateway reachability check failed" -Detail $_.Exception.Message
        return [PSCustomObject]@{ Reachable = $false; Reason = $_.Exception.Message }
    }
}

Export-ModuleMember -Function Get-DotNetInterfaceMap, Get-NetworkTopology, Test-PhysicalGatewayReachable
