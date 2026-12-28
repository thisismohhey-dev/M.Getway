# M.Getway Dry-Run Route Planner & Conflict/CDN Policy Engine

function Build-MGetwayRoutePlan {
    param(
        [Parameter(Mandatory = $true)]$Topology,
        [Parameter(Mandatory = $true)]$Config,
        [array]$DnsResults = @(),
        [string[]]$IranPrefixes = @(),
        [array]$ExistingActiveRoutes = @(),
        $CurrentState = $null
    )

    $warnings = [System.Collections.ArrayList]::new()
    $toAdd = [System.Collections.ArrayList]::new()
    $toKeep = [System.Collections.ArrayList]::new()
    $toRemove = [System.Collections.ArrayList]::new()
    $skippedSharedCdn = [System.Collections.ArrayList]::new()
    $skippedExcluded = [System.Collections.ArrayList]::new()
    $conflicts = [System.Collections.ArrayList]::new()

    if (-not $Topology -or -not $Topology.Physical) {
        [void]$warnings.Add("No active physical network adapter with IPv4 gateway detected.")
        return [PSCustomObject]@{
            CanApply         = $false
            Topology         = $Topology
            ToAdd            = @()
            ToKeep           = @()
            ToRemove         = @()
            SkippedSharedCdn = @()
            SkippedExcluded  = @()
            Conflicts        = @()
            Warnings         = @($warnings)
            DesiredCount     = 0
            Ipv6Mode         = "unsupported"
        }
    }

    $phys = $Topology.Physical
    $sharedPolicy = if ($Config.policy -and $Config.policy.sharedIpPolicy) { $Config.policy.sharedIpPolicy } else { "warn-skip" }
    $includePrefixes = if ($Config.policy -and $Config.policy.includeIranPrefixes) { [bool]$Config.policy.includeIranPrefixes } else { $false }
    $maxPrefixRoutes = if ($Config.policy -and $Config.policy.maxPrefixRoutes) { [int]$Config.policy.maxPrefixRoutes } else { 1500 }
    $metric = if ($Config.settings -and $Config.settings.routeMetric -gt 0) { [int]$Config.settings.routeMetric } else { 1 }

    # 1. Build desired prefix map: prefix -> metadata
    $desiredMap = @{}

    # 1a. From DNS resolutions
    foreach ($res in $DnsResults) {
        if (-not $res.Success -or -not $res.IPs) { continue }
        foreach ($ip in $res.IPs) {
            if (Test-IsPrivateOrReservedIPv4 -IP $ip) { continue }

            # User exclusions take highest precedence
            if (Test-IsExcludedIP -IP $ip -Config $Config) {
                [void]$skippedExcluded.Add([PSCustomObject]@{
                    Domain = $res.Domain
                    IP     = $ip
                    Reason = "Matched user exclusion list"
                })
                continue
            }

            # Shared-IP / Global CDN guard
            $risk = Get-SharedCdnRisk -IP $ip -CnameChain $res.CnameChain
            if ($risk.IsSharedCdn) {
                if ($sharedPolicy -in @("warn-skip", "strict")) {
                    [void]$skippedSharedCdn.Add([PSCustomObject]@{
                        Domain   = $res.Domain
                        IP       = $ip
                        Provider = $risk.Provider
                        Reason   = $risk.Reason
                    })
                    continue
                } else {
                    [void]$warnings.Add("Policy=allow permitted shared/CDN IP $ip ($($risk.Provider)) for $($res.Domain)")
                }
            }

            $prefix = "$ip/32"
            if (-not $desiredMap.ContainsKey($prefix)) {
                $desiredMap[$prefix] = [PSCustomObject]@{
                    Prefix         = $prefix
                    IP             = $ip
                    InterfaceIndex = $phys.InterfaceIndex
                    NextHop        = $phys.Gateway
                    RouteMetric    = $metric
                    Source         = "dns"
                    Domains        = [System.Collections.ArrayList]@($res.Domain)
                    ExpiresAt      = $res.ExpiresAt
                    ResolverUsed   = $res.ResolverUsed
                }
            } else {
                if (-not $desiredMap[$prefix].Domains.Contains($res.Domain)) {
                    [void]$desiredMap[$prefix].Domains.Add($res.Domain)
                }
                # Keep earliest non-null expiration
                if ($res.ExpiresAt -and $desiredMap[$prefix].ExpiresAt) {
                    if ([DateTime]::Parse($res.ExpiresAt) -lt [DateTime]::Parse($desiredMap[$prefix].ExpiresAt)) {
                        $desiredMap[$prefix].ExpiresAt = $res.ExpiresAt
                    }
                }
            }
        }
    }

    # 1b. Optional Iranian IPv4 BGP/RIR prefixes (for unregistered Iranian servers!)
    if ($includePrefixes -and $IranPrefixes -and $IranPrefixes.Count -gt 0) {
        $addedPfx = 0
        foreach ($cidr in $IranPrefixes) {
            if ($addedPfx -ge $maxPrefixRoutes) {
                [void]$warnings.Add("Iran prefix route cap ($maxPrefixRoutes) reached; remaining prefixes skipped.")
                break
            }
            if (-not (Test-ValidIPv4Cidr $cidr)) { continue }
            $netIp = ($cidr -split '/')[0]
            if (Test-IsExcludedIP -IP $netIp -Config $Config) { continue }

            if (-not $desiredMap.ContainsKey($cidr)) {
                $desiredMap[$cidr] = [PSCustomObject]@{
                    Prefix         = $cidr
                    IP             = $netIp
                    InterfaceIndex = $phys.InterfaceIndex
                    NextHop        = $phys.Gateway
                    RouteMetric    = $metric
                    Source         = "iran-prefix"
                    Domains        = [System.Collections.ArrayList]@("Iran-BGP-Prefix")
                    ExpiresAt      = $null
                    ResolverUsed   = "prefix-feed"
                }
                $addedPfx++
            }
        }
    }

    # 2. Index existing Windows ActiveStore routes by DestinationPrefix
    $activeByPrefix = @{}
    foreach ($ar in $ExistingActiveRoutes) {
        if (-not $ar.DestinationPrefix) { continue }
        if ($ar.DestinationPrefix -eq "0.0.0.0/0") { continue } # Never touch default route!
        if (-not $activeByPrefix.ContainsKey($ar.DestinationPrefix)) {
            $activeByPrefix[$ar.DestinationPrefix] = [System.Collections.ArrayList]::new()
        }
        [void]$activeByPrefix[$ar.DestinationPrefix].Add($ar)
    }

    # 3. Index previously M.Getway-owned routes from state
    $ownedPrevMap = @{}
    if ($CurrentState) {
        $stateRoutes = if ($CurrentState.ManagedRoutes) { $CurrentState.ManagedRoutes } elseif ($CurrentState.AddedRoutes) { $CurrentState.AddedRoutes } else { @() }
        foreach ($sr in $stateRoutes) {
            if (-not $sr.Prefix) { continue }
            $isOwned = if ($sr.PSObject.Properties['OwnedByMGetway']) { [bool]$sr.OwnedByMGetway } else { $true }
            if ($isOwned) {
                $ownedPrevMap[$sr.Prefix] = $sr
            }
        }
    }

    # 4. Classify desired prefixes into ToAdd / ToKeep / Conflicts
    foreach ($prefix in ($desiredMap.Keys | Sort-Object)) {
        $des = $desiredMap[$prefix]
        $domStr = ($des.Domains -join ", ")
        $plannedItem = [PSCustomObject]@{
            Prefix         = $des.Prefix
            IP             = $des.IP
            InterfaceIndex = $des.InterfaceIndex
            NextHop        = $des.NextHop
            RouteMetric    = $des.RouteMetric
            Source         = $des.Source
            Domains        = $domStr
            ExpiresAt      = $des.ExpiresAt
            OwnedByMGetway = $true
        }

        $existingMatches = if ($activeByPrefix.ContainsKey($prefix)) { @($activeByPrefix[$prefix]) } else { @() }
        $exactMatch = $existingMatches | Where-Object {
            $_.InterfaceIndex -eq $phys.InterfaceIndex -and $_.NextHop -eq $phys.Gateway
        } | Select-Object -First 1

        if ($exactMatch) {
            # Route already exists on the exact target physical gateway!
            # Preserve OwnedByMGetway = $true ONLY if M.Getway already owned it; otherwise mark $false so Cleanup never deletes pre-existing OS/user routes!
            $wasOwned = $ownedPrevMap.ContainsKey($prefix)
            $plannedItem.OwnedByMGetway = $wasOwned
            [void]$toKeep.Add($plannedItem)
        } elseif ($existingMatches.Count -gt 0) {
            # A route for this prefix exists on a DIFFERENT interface or gateway!
            # If it was owned by M.Getway (e.g. user switched from Wi-Fi to Ethernet or gateway changed), replace it safely; otherwise report Conflict and do NOT touch!
            if ($ownedPrevMap.ContainsKey($prefix)) {
                [void]$toRemove.Add($ownedPrevMap[$prefix])
                [void]$toAdd.Add($plannedItem)
            } else {
                $c0 = $existingMatches[0]
                [void]$conflicts.Add([PSCustomObject]@{
                    Prefix              = $prefix
                    Domains             = $domStr
                    ExistingIfIndex     = $c0.InterfaceIndex
                    ExistingNextHop     = $c0.NextHop
                    DesiredIfIndex      = $phys.InterfaceIndex
                    DesiredNextHop      = $phys.Gateway
                    Reason              = "Pre-existing route owned by OS/another app; skipped to avoid overwrite"
                })
            }
        } else {
            [void]$toAdd.Add($plannedItem)
        }
    }

    # 5. Any previously M.Getway-owned route no longer in desiredMap (or expired / gateway changed) -> ToRemove
    $now = (Get-Date).ToUniversalTime()
    foreach ($prevPfx in ($ownedPrevMap.Keys | Sort-Object)) {
        $prev = $ownedPrevMap[$prevPfx]
        if (-not $desiredMap.ContainsKey($prevPfx)) {
            [void]$toRemove.Add($prev)
        } elseif ($prev.InterfaceIndex -ne $phys.InterfaceIndex -or $prev.NextHop -ne $phys.Gateway) {
            # Already queued above if conflict existed, avoid duplicate
            $alreadyQueued = $toRemove | Where-Object { $_.Prefix -eq $prevPfx } | Select-Object -First 1
            if (-not $alreadyQueued) {
                [void]$toRemove.Add($prev)
            }
        }
    }

    if ($skippedSharedCdn.Count -gt 0) {
        [void]$warnings.Add("Skipped $($skippedSharedCdn.Count) shared/CDN IP(s) under policy '$sharedPolicy' to prevent foreign VPN leaks & TLS drops.")
    }
    if (-not $Topology.VpnActive) {
        [void]$warnings.Add("No active VPN detected. Applying direct routes is safe, but VPN traffic split only takes effect once VPN connects.")
    }

    return [PSCustomObject]@{
        CanApply         = $true
        Topology         = $Topology
        ToAdd            = @($toAdd)
        ToKeep           = @($toKeep)
        ToRemove         = @($toRemove)
        SkippedSharedCdn = @($skippedSharedCdn)
        SkippedExcluded  = @($skippedExcluded)
        Conflicts        = @($conflicts)
        Warnings         = @($warnings)
        DesiredCount     = $desiredMap.Count
        Ipv6Mode         = "unsupported"
    }
}

Export-ModuleMember -Function Build-MGetwayRoutePlan
