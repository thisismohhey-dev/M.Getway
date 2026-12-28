# M.Getway Controlled Parallel DNS Resolver with CNAME Chain, TTL Tracking, Multi-Resolver Diffing & Cache

function Get-DnsCachePath {
    param([string]$StateDir)
    return (Join-Path $StateDir "dns-cache.json")
}

function Read-DnsCache {
    param([string]$CachePath)
    $map = @{}
    if (-not (Test-Path $CachePath)) { return $map }
    try {
        $raw = Get-Content -Path $CachePath -Raw -Encoding UTF8
        $arr = $raw | ConvertFrom-Json
        $now = (Get-Date).ToUniversalTime()
        foreach ($entry in $arr) {
            if (-not $entry.Domain -or -not $entry.ExpiresAt) { continue }
            $exp = [DateTime]::Parse($entry.ExpiresAt).ToUniversalTime()
            if ($exp -gt $now) {
                $map[$entry.Domain.ToLower()] = $entry
            }
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "DnsResolver" -Message "Failed to load DNS cache" -Detail $_.Exception.Message
    }
    return $map
}

function Save-DnsCache {
    param(
        [string]$CachePath,
        [hashtable]$CacheMap
    )
    try {
        $now = (Get-Date).ToUniversalTime()
        $validEntries = @()
        foreach ($v in $CacheMap.Values) {
            if ($v.ExpiresAt) {
                $exp = [DateTime]::Parse($v.ExpiresAt).ToUniversalTime()
                if ($exp -gt $now) { $validEntries += $v }
            }
        }
        Write-AtomicUtf8File -Path $CachePath -Content ($validEntries | ConvertTo-Json -Depth 6)
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "DnsResolver" -Message "Failed to save DNS cache" -Detail $_.Exception.Message
    }
}

function Resolve-DomainDetailed {
    param(
        [Parameter(Mandatory = $true)][string]$Domain,
        [string[]]$DnsServers = @(),
        [ValidateSet("primary-first", "consensus")][string]$Policy = "primary-first",
        [int]$Retries = 1
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $serversToTry = @($DnsServers | Where-Object { $_ } | Select-Object -Unique)
    if ($serversToTry.Count -eq 0) { $serversToTry = @("SYSTEM") }

    $responses = @()
    $maxCompare = if ($Policy -eq "consensus") { [Math]::Min($serversToTry.Count, 2) } else { 1 }
    $errors = @()

    foreach ($srv in $serversToTry) {
        $attempt = 0
        $gotAnswer = $false
        while ($attempt -le $Retries -and -not $gotAnswer) {
            $attempt++
            try {
                $params = @{
                    Name         = $Domain
                    Type         = "A"
                    DnsOnly      = $true
                    QuickTimeout = $true
                    ErrorAction  = "Stop"
                }
                if ($srv -ne "SYSTEM") { $params["Server"] = $srv }

                $records = @(Resolve-DnsName @params)
                $aRecs = @($records | Where-Object { $_.Type -eq "A" -and $_.IPAddress })
                $cnames = @($records | Where-Object { $_.Type -eq "CNAME" -and $_.NameHost } | ForEach-Object { $_.NameHost.TrimEnd('.').ToLower() } | Select-Object -Unique)

                $pubIPs = @($aRecs | ForEach-Object { $_.IPAddress } | Where-Object { -not (Test-IsPrivateOrReservedIPv4 $_) } | Select-Object -Unique)
                if ($pubIPs.Count -gt 0) {
                    $ttls = @($aRecs | Where-Object { $_.TTL -gt 0 } | ForEach-Object { [int]$_.TTL })
                    $minTtl = if ($ttls.Count -gt 0) { ($ttls | Measure-Object -Minimum).Minimum } else { 300 }
                    # Clamp TTL to sensible bounds (60s .. 86400s)
                    $minTtl = [Math]::Max(60, [Math]::Min(86400, $minTtl))

                    $responses += [PSCustomObject]@{
                        Resolver = $srv
                        IPs      = $pubIPs
                        Cnames   = $cnames
                        TTL      = $minTtl
                    }
                    $gotAnswer = $true
                }
            } catch {
                $errors += "$srv (try $attempt): $($_.Exception.Message)"
            }
        }
        if ($responses.Count -ge $maxCompare) { break }
    }

    # Check AAAA (IPv6) strictly for diagnostic visibility (never mixed into IPv4 routing!)
    $ipv6List = @()
    try {
        $p6 = @{ Name = $Domain; Type = "AAAA"; DnsOnly = $true; QuickTimeout = $true; ErrorAction = "Stop" }
        if ($serversToTry[0] -ne "SYSTEM") { $p6["Server"] = $serversToTry[0] }
        $r6 = @(Resolve-DnsName @p6)
        $ipv6List = @($r6 | Where-Object { $_.Type -eq "AAAA" -and $_.IPAddress } | ForEach-Object { $_.IPAddress } | Select-Object -Unique)
    } catch {}

    $sw.Stop()

    if ($responses.Count -eq 0) {
        return [PSCustomObject]@{
            Domain        = $Domain
            Success       = $false
            IPs           = @()
            IPv6          = $ipv6List
            CnameChain    = @()
            TTL           = 0
            ResolvedAt    = (Get-Date).ToUniversalTime().ToString("o")
            ExpiresAt     = $null
            ResolverUsed  = ""
            ResolverDiff  = $false
            DiffNote      = ""
            LatencyMs     = [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            Errors        = $errors
            FromCache     = $false
        }
    }

    $chosen = $responses[0]
    $hasDiff = $false
    $diffNote = ""

    if ($responses.Count -ge 2) {
        $set1 = ($responses[0].IPs | Sort-Object) -join ","
        $set2 = ($responses[1].IPs | Sort-Object) -join ","
        if ($set1 -ne $set2) {
            $hasDiff = $true
            $diffNote = "$($responses[0].Resolver)=[$set1] vs $($responses[1].Resolver)=[$set2]"
            if ($Policy -eq "consensus") {
                # Intersection if non-empty, otherwise prefer primary resolver (never blindly union!)
                $common = @($responses[0].IPs | Where-Object { $responses[1].IPs -contains $_ })
                if ($common.Count -gt 0) {
                    $chosen = [PSCustomObject]@{
                        Resolver = "$($responses[0].Resolver)+$($responses[1].Resolver)"
                        IPs      = $common
                        Cnames   = $responses[0].Cnames
                        TTL      = [Math]::Min($responses[0].TTL, $responses[1].TTL)
                    }
                }
            }
        }
    }

    $now = (Get-Date).ToUniversalTime()
    return [PSCustomObject]@{
        Domain        = $Domain
        Success       = $true
        IPs           = @($chosen.IPs)
        IPv6          = $ipv6List
        CnameChain    = @($chosen.Cnames)
        TTL           = [int]$chosen.TTL
        ResolvedAt    = $now.ToString("o")
        ExpiresAt     = $now.AddSeconds([int]$chosen.TTL).ToString("o")
        ResolverUsed  = $chosen.Resolver
        ResolverDiff  = $hasDiff
        DiffNote      = $diffNote
        LatencyMs     = [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
        Errors        = $errors
        FromCache     = $false
    }
}

function Resolve-DomainBatch {
    param(
        [string[]]$Domains,
        [string[]]$DnsServers,
        [string]$CachePath = "",
        [ValidateSet("primary-first", "consensus")][string]$Policy = "primary-first",
        [int]$MaxThreads = 16,
        [int]$Retries = 1,
        [switch]$ForceRefresh,
        [scriptblock]$OnProgress = $null
    )

    $threads = [Math]::Max(1, [Math]::Min(32, $MaxThreads))
    $cacheMap = if ($CachePath -and -not $ForceRefresh) { Read-DnsCache -CachePath $CachePath } else { @{} }

    $results = [System.Collections.ArrayList]::new()
    $toResolve = [System.Collections.ArrayList]::new()

    foreach ($d in $Domains) {
        $key = $d.ToLower()
        if ($cacheMap.ContainsKey($key)) {
            $cached = $cacheMap[$key]
            $cached | Add-Member -NotePropertyName FromCache -NotePropertyValue $true -Force
            [void]$results.Add($cached)
        } else {
            [void]$toResolve.Add($d)
        }
    }

    $total = $Domains.Count
    $completed = $results.Count
    if ($OnProgress -and $completed -gt 0) {
        & $OnProgress $completed $total "Loaded $completed from TTL cache" $completed
    }

    if ($toResolve.Count -gt 0) {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, $threads)
        $pool.Open()

        $workerScript = {
            param($DomainName, $DnsList, $SelPolicy, $MaxRetry)

            function Test-Priv([string]$ipStr) {
                $addr = $null
                if (-not [System.Net.IPAddress]::TryParse($ipStr, [ref]$addr)) { return $true }
                if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $true }
                $b = $addr.GetAddressBytes()
                return (
                    $b[0] -eq 0 -or $b[0] -eq 10 -or $b[0] -eq 127 -or
                    ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) -or
                    ($b[0] -eq 169 -and $b[1] -eq 254) -or
                    ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or
                    ($b[0] -eq 192 -and $b[1] -eq 168) -or
                    $b[0] -ge 224
                )
            }

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $servers = @($DnsList | Where-Object { $_ } | Select-Object -Unique)
            if ($servers.Count -eq 0) { $servers = @("SYSTEM") }

            $responses = @()
            $maxCompare = if ($SelPolicy -eq "consensus") { [Math]::Min($servers.Count, 2) } else { 1 }
            $errs = @()

            foreach ($srv in $servers) {
                $tryNum = 0
                $ok = $false
                while ($tryNum -le $MaxRetry -and -not $ok) {
                    $tryNum++
                    try {
                        $p = @{ Name = $DomainName; Type = "A"; DnsOnly = $true; QuickTimeout = $true; ErrorAction = "Stop" }
                        if ($srv -ne "SYSTEM") { $p["Server"] = $srv }
                        $recs = @(Resolve-DnsName @p)
                        $aRecs = @($recs | Where-Object { $_.Type -eq "A" -and $_.IPAddress })
                        $cnames = @($recs | Where-Object { $_.Type -eq "CNAME" -and $_.NameHost } | ForEach-Object { $_.NameHost.TrimEnd('.').ToLower() } | Select-Object -Unique)
                        $pub = @($aRecs | ForEach-Object { $_.IPAddress } | Where-Object { -not (Test-Priv $_) } | Select-Object -Unique)
                        if ($pub.Count -gt 0) {
                            $ttls = @($aRecs | Where-Object { $_.TTL -gt 0 } | ForEach-Object { [int]$_.TTL })
                            $minTtl = if ($ttls.Count -gt 0) { ($ttls | Measure-Object -Minimum).Minimum } else { 300 }
                            $minTtl = [Math]::Max(60, [Math]::Min(86400, $minTtl))
                            $responses += [PSCustomObject]@{ Resolver = $srv; IPs = $pub; Cnames = $cnames; TTL = $minTtl }
                            $ok = $true
                        }
                    } catch {
                        $errs += "$srv`: $($_.Exception.Message)"
                    }
                }
                if ($responses.Count -ge $maxCompare) { break }
            }

            $sw.Stop()
            $now = (Get-Date).ToUniversalTime()

            if ($responses.Count -eq 0) {
                return [PSCustomObject]@{
                    Domain       = $DomainName
                    Success      = $false
                    IPs          = @()
                    CnameChain   = @()
                    TTL          = 0
                    ResolvedAt   = $now.ToString("o")
                    ExpiresAt    = $null
                    ResolverUsed = ""
                    ResolverDiff = $false
                    DiffNote     = ""
                    LatencyMs    = [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                    Errors       = $errs
                    FromCache    = $false
                }
            }

            $chosen = $responses[0]
            $hasDiff = $false
            $diffNote = ""
            if ($responses.Count -ge 2) {
                $s1 = ($responses[0].IPs | Sort-Object) -join ","
                $s2 = ($responses[1].IPs | Sort-Object) -join ","
                if ($s1 -ne $s2) {
                    $hasDiff = $true
                    $diffNote = "$($responses[0].Resolver)=[$s1] vs $($responses[1].Resolver)=[$s2]"
                    if ($SelPolicy -eq "consensus") {
                        $common = @($responses[0].IPs | Where-Object { $responses[1].IPs -contains $_ })
                        if ($common.Count -gt 0) {
                            $chosen = [PSCustomObject]@{
                                Resolver = "$($responses[0].Resolver)+$($responses[1].Resolver)"
                                IPs      = $common
                                Cnames   = $responses[0].Cnames
                                TTL      = [Math]::Min($responses[0].TTL, $responses[1].TTL)
                            }
                        }
                    }
                }
            }

            return [PSCustomObject]@{
                Domain       = $DomainName
                Success      = $true
                IPs          = @($chosen.IPs)
                CnameChain   = @($chosen.Cnames)
                TTL          = [int]$chosen.TTL
                ResolvedAt   = $now.ToString("o")
                ExpiresAt    = $now.AddSeconds([int]$chosen.TTL).ToString("o")
                ResolverUsed = $chosen.Resolver
                ResolverDiff = $hasDiff
                DiffNote     = $diffNote
                LatencyMs    = [Math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                Errors       = $errs
                FromCache    = $false
            }
        }

        $jobs = [System.Collections.ArrayList]::new()
        foreach ($d in $toResolve) {
            $ps = [PowerShell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript($workerScript).AddArgument($d).AddArgument($DnsServers).AddArgument($Policy).AddArgument($Retries)
            $h = $ps.BeginInvoke()
            [void]$jobs.Add([PSCustomObject]@{ Domain = $d; PS = $ps; Handle = $h; Done = $false })
        }

        $doneJobs = 0
        $lastDom = "Resolving..."
        while ($doneJobs -lt $jobs.Count) {
            $any = $false
            foreach ($j in $jobs) {
                if (-not $j.Done -and $j.Handle.IsCompleted) {
                    $j.Done = $true
                    $doneJobs++
                    $completed++
                    $any = $true
                    $lastDom = $j.Domain
                    try {
                        $res = $j.PS.EndInvoke($j.Handle)
                        if ($res) {
                            [void]$results.Add($res)
                            if ($res.Success) {
                                $cacheMap[$res.Domain.ToLower()] = $res
                            }
                        }
                    } catch {
                        Write-MGetwayLog -Level "WARN" -Component "DnsResolver" -Message "Worker error for $($j.Domain)" -Detail $_.Exception.Message
                    } finally {
                        $j.PS.Dispose()
                    }
                }
            }
            if ($OnProgress) {
                & $OnProgress $completed $total $lastDom $results.Count
            }
            if (-not $any) { Start-Sleep -Milliseconds 30 }
        }

        $pool.Close()
        $pool.Dispose()
    }

    if ($CachePath) {
        Save-DnsCache -CachePath $CachePath -CacheMap $cacheMap
    }

    return @($results)
}

Export-ModuleMember -Function `
    Get-DnsCachePath, `
    Read-DnsCache, `
    Save-DnsCache, `
    Resolve-DomainDetailed, `
    Resolve-DomainBatch
