# M.Getway Diagnostics, Timed Probes (DNS / TCP / TLS / HTTP) & Statistical Benchmark (Median / p95)

function Get-Percentile {
    param(
        [double[]]$Values,
        [double]$Percentile = 50
    )
    if (-not $Values -or $Values.Count -eq 0) { return $null }
    $sorted = @($Values | Sort-Object)
    if ($sorted.Count -eq 1) { return [Math]::Round($sorted[0], 1) }
    $rank = ($Percentile / 100.0) * ($sorted.Count - 1)
    $low = [int][Math]::Floor($rank)
    $high = [int][Math]::Ceiling($rank)
    $frac = $rank - $low
    $val = $sorted[$low] + ($sorted[$high] - $sorted[$low]) * $frac
    return [Math]::Round($val, 1)
}

function Invoke-TimedEndpointProbe {
    param(
        [Parameter(Mandatory = $true)][string]$Hostname,
        [int]$Port = 443,
        [string]$Path = "/",
        [int]$TimeoutMs = 4000,
        [string[]]$DnsServers = @(),
        $Topology = $null,
        $State = $null
    )

    # 1. DNS Probe
    $dnsRes = Resolve-DomainDetailed -Domain $Hostname -DnsServers $DnsServers -Policy "primary-first" -Retries 0
    $ip = if ($dnsRes.Success -and $dnsRes.IPs.Count -gt 0) { $dnsRes.IPs[0] } else { $null }

    # 2. Effective Route & Managed Status
    $route = $null
    $actualPath = "UNKNOWN"
    $managedStatus = "Unmanaged"
    $sharedRisk = [PSCustomObject]@{ IsSharedCdn = $false; Provider = ""; Reason = "" }

    if ($ip) {
        $sharedRisk = Get-SharedCdnRisk -IP $ip -CnameChain $dnsRes.CnameChain
        try {
            $route = Find-NetRoute -RemoteIPAddress $ip -ErrorAction Stop | Select-Object -Last 1
        } catch {
            Write-MGetwayLog -Level "DEBUG" -Component "Diagnostics" -Message "Find-NetRoute failed for $ip" -Detail $_.Exception.Message
        }

        if ($route -and $Topology -and $Topology.Physical) {
            if ($route.InterfaceIndex -eq $Topology.Physical.InterfaceIndex) {
                $actualPath = "DIRECT"
            } elseif ($Topology.VpnActive) {
                $actualPath = "VPN"
            } else {
                $actualPath = "OTHER (If $($route.InterfaceIndex))"
            }
        }

        # Check Managed Route Status (Active / Missing / Stale / Conflict / Unmanaged)
        if ($State) {
            $sRoutes = if ($State.ManagedRoutes) { @($State.ManagedRoutes) } elseif ($State.AddedRoutes) { @($State.AddedRoutes) } else { @() }
            $match = $sRoutes | Where-Object { $_.IP -eq $ip -or ($_.Prefix -and (Test-IPv4InCidr -IP $ip -Cidr $_.Prefix)) } | Select-Object -First 1
            if ($match) {
                $isExpired = $false
                if ($match.ExpiresAt) {
                    try { $isExpired = ([DateTime]::Parse($match.ExpiresAt).ToUniversalTime() -lt (Get-Date).ToUniversalTime()) } catch {}
                }
                if (-not $route) {
                    $managedStatus = "Missing"
                } elseif ($route.InterfaceIndex -ne $match.InterfaceIndex -or $route.NextHop -ne $match.NextHop) {
                    $managedStatus = "Conflict"
                } elseif ($isExpired) {
                    $managedStatus = "Stale"
                } else {
                    $managedStatus = "Active"
                }
            }
        }
    }

    # 3. Timed TCP + TLS Handshake Probe
    $tcpMs = $null
    $tlsMs = $null
    $httpMs = $null
    $httpCode = 0
    $probeErr = ""

    if ($ip) {
        $tcp = New-Object System.Net.Sockets.TcpClient
        try {
            $swTcp = [System.Diagnostics.Stopwatch]::StartNew()
            $ar = $tcp.BeginConnect($ip, $Port, $null, $null)
            $connected = $ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
            if (-not $connected) { throw "TCP connect timeout (${TimeoutMs}ms)" }
            $tcp.EndConnect($ar)
            $swTcp.Stop()
            $tcpMs = [Math]::Round($swTcp.Elapsed.TotalMilliseconds, 1)

            if ($Port -eq 443) {
                $swTls = [System.Diagnostics.Stopwatch]::StartNew()
                $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, ({ $true }))
                $ssl.ReadTimeout = $TimeoutMs
                $ssl.WriteTimeout = $TimeoutMs
                $ssl.AuthenticateAsClient($Hostname)
                $swTls.Stop()
                $tlsMs = [Math]::Round($swTls.Elapsed.TotalMilliseconds, 1)

                # Lightweight HTTP HEAD over existing TLS stream
                $swHttp = [System.Diagnostics.Stopwatch]::StartNew()
                $reqBytes = [System.Text.Encoding]::ASCII.GetBytes("HEAD $Path HTTP/1.1`r`nHost: $Hostname`r`nConnection: close`r`nUser-Agent: M.Getway/3.0`r`n`r`n")
                $ssl.Write($reqBytes, 0, $reqBytes.Length)
                $ssl.Flush()
                $buf = New-Object byte[] 256
                $read = $ssl.Read($buf, 0, $buf.Length)
                $swHttp.Stop()
                if ($read -gt 0) {
                    $httpMs = [Math]::Round($swHttp.Elapsed.TotalMilliseconds, 1)
                    $headLine = ([System.Text.Encoding]::ASCII.GetString($buf, 0, $read) -split "`r`n")[0]
                    if ($headLine -match 'HTTP/\d\.\d\s+(\d{3})') {
                        $httpCode = [int]$Matches[1]
                    }
                }
                $ssl.Dispose()
            }
        } catch {
            $probeErr = $_.Exception.Message
        } finally {
            $tcp.Close()
        }
    } else {
        $probeErr = "DNS resolution failed"
    }

    return [PSCustomObject]@{
        Hostname        = $Hostname
        IP              = $ip
        IPv6Count       = @($dnsRes.IPv6).Count
        CnameChain      = @($dnsRes.CnameChain)
        ResolverUsed    = $dnsRes.ResolverUsed
        TTL             = $dnsRes.TTL
        DnsMs           = $dnsRes.LatencyMs
        TcpMs           = $tcpMs
        TlsMs           = $tlsMs
        HttpMs          = $httpMs
        HttpStatus      = $httpCode
        ActualPath      = $actualPath
        RoutePrefix     = if ($route) { $route.DestinationPrefix } else { "" }
        RouteNextHop    = if ($route) { $route.NextHop } else { "" }
        RouteIfIndex    = if ($route) { $route.InterfaceIndex } else { $null }
        ManagedStatus   = $managedStatus
        IsSharedCdn     = $sharedRisk.IsSharedCdn
        CdnProvider     = $sharedRisk.Provider
        Error           = $probeErr
    }
}

function Invoke-MGetwayBenchmark {
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)][string]$StatePath,
        [array]$Targets = $null,
        [int]$Iterations = 3,
        [scriptblock]$OnProgress = $null
    )

    if (-not $Targets -or $Targets.Count -eq 0) {
        $Targets = @(
            @{ Hostname = "digikala.com"; Expected = "DIRECT" }
            @{ Hostname = "bmi.ir";       Expected = "DIRECT" }
            @{ Hostname = "shaparak.ir";  Expected = "DIRECT" }
            @{ Hostname = "aparat.com";   Expected = "DIRECT" }
            @{ Hostname = "snapp.ir";     Expected = "DIRECT" }
            @{ Hostname = "google.com";   Expected = "VPN" }
            @{ Hostname = "github.com";   Expected = "VPN" }
        )
    }

    $topology = Get-NetworkTopology -Config $Config
    $state = Read-MGetwayState -StatePath $StatePath
    $dnsServers = @()
    if ($topology.Physical -and $topology.Physical.DNS) { $dnsServers += $topology.Physical.DNS }
    if ($Config.settings.fallbackDns) { $dnsServers += $Config.settings.fallbackDns }
    $dnsServers = @($dnsServers | Where-Object { $_ } | Select-Object -Unique)

    $modeLabel = if (-not $topology.VpnActive) {
        "No-VPN"
    } elseif ($state -and $state.ManagedRoutes -and $state.ManagedRoutes.Count -gt 0) {
        "VPN + M.Getway Active"
    } else {
        "VPN Only (No M.Getway)"
    }

    $summaryRows = @()
    $totalSteps = $Targets.Count * $Iterations
    $step = 0

    foreach ($t in $Targets) {
        $dnsVals = @(); $tcpVals = @(); $tlsVals = @(); $httpVals = @()
        $lastProbe = $null
        $failures = 0

        for ($iter = 1; $iter -le $Iterations; $iter++) {
            $step++
            if ($OnProgress) { & $OnProgress $step $totalSteps "$($t.Hostname) ($iter/$Iterations)" }
            $p = Invoke-TimedEndpointProbe -Hostname $t.Hostname -DnsServers $dnsServers -Topology $topology -State $state
            $lastProbe = $p
            if ($p.DnsMs -ne $null)  { $dnsVals  += [double]$p.DnsMs }
            if ($p.TcpMs -ne $null)  { $tcpVals  += [double]$p.TcpMs }
            if ($p.TlsMs -ne $null)  { $tlsVals  += [double]$p.TlsMs }
            if ($p.HttpMs -ne $null) { $httpVals += [double]$p.HttpMs }
            if ($p.Error) { $failures++ }
        }

        $matchedExpected = ($lastProbe.ActualPath -eq $t.Expected) -or (-not $topology.VpnActive -and $t.Expected -eq "VPN" -and $lastProbe.ActualPath -eq "DIRECT")

        $summaryRows += [PSCustomObject]@{
            Hostname        = $t.Hostname
            ExpectedPath    = $t.Expected
            ActualPath      = $lastProbe.ActualPath
            PathMatch       = $matchedExpected
            IP              = $lastProbe.IP
            ManagedStatus   = $lastProbe.ManagedStatus
            IsSharedCdn     = $lastProbe.IsSharedCdn
            CdnProvider     = $lastProbe.CdnProvider
            DnsMedianMs     = Get-Percentile $dnsVals 50
            DnsP95Ms        = Get-Percentile $dnsVals 95
            TcpMedianMs     = Get-Percentile $tcpVals 50
            TcpP95Ms        = Get-Percentile $tcpVals 95
            TlsMedianMs     = Get-Percentile $tlsVals 50
            TlsP95Ms        = Get-Percentile $tlsVals 95
            HttpMedianMs    = Get-Percentile $httpVals 50
            HttpP95Ms       = Get-Percentile $httpVals 95
            Failures        = $failures
            Iterations      = $Iterations
            LastError       = $lastProbe.Error
        }
    }

    return [PSCustomObject]@{
        Timestamp     = (Get-Date).ToUniversalTime().ToString("o")
        Mode          = $modeLabel
        VpnActive     = $topology.VpnActive
        VpnName       = $topology.VpnName
        VpnType       = $topology.VpnType
        VpnMode       = $topology.VpnMode
        PhysicalAlias = if ($topology.Physical) { $topology.Physical.Alias } else { "None" }
        PhysicalGw    = if ($topology.Physical) { $topology.Physical.Gateway } else { "None" }
        ManagedRoutes = if ($state -and $state.ManagedRoutes) { @($state.ManagedRoutes).Count } else { 0 }
        Iterations    = $Iterations
        Results       = $summaryRows
    }
}

function Export-DiagnosticsReport {
    param(
        [Parameter(Mandatory = $true)]$ReportObj,
        [Parameter(Mandatory = $true)][string]$OutputDir,
        [string]$Prefix = "mgetway-diag"
    )

    if (-not (Test-Path $OutputDir)) {
        New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    }

    $stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
    $jsonPath = Join-Path $OutputDir "$Prefix-$stamp.json"
    $txtPath  = Join-Path $OutputDir "$Prefix-$stamp.txt"

    Write-AtomicUtf8File -Path $jsonPath -Content ($ReportObj | ConvertTo-Json -Depth 10)

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("======================================================================")
    [void]$sb.AppendLine("  M.Getway Diagnostics & Benchmark Report")
    [void]$sb.AppendLine("  Timestamp : $($ReportObj.Timestamp)")
    [void]$sb.AppendLine("  Mode      : $($ReportObj.Mode)")
    [void]$sb.AppendLine("  VPN       : $($ReportObj.VpnName) ($($ReportObj.VpnType) / $($ReportObj.VpnMode))")
    [void]$sb.AppendLine("  Physical  : $($ReportObj.PhysicalAlias) ($($ReportObj.PhysicalGw))")
    [void]$sb.AppendLine("  Routes    : $($ReportObj.ManagedRoutes) managed")
    [void]$sb.AppendLine("======================================================================")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine(("{0,-18} {1,-16} {2,-10} {3,-10} {4,-10} {5,-10} {6,-10} {7}" -f "HOST", "IP", "PATH", "STATUS", "DNS(med)", "TCP(med)", "TLS(med)", "HTTP(med)"))
    [void]$sb.AppendLine(("-" * 100))

    foreach ($r in $ReportObj.Results) {
        [void]$sb.AppendLine(("{0,-18} {1,-16} {2,-10} {3,-10} {4,-10} {5,-10} {6,-10} {7}" -f `
            $r.Hostname, ($r.IP -as [string]), $r.ActualPath, $r.ManagedStatus, `
            "$($r.DnsMedianMs)ms", "$($r.TcpMedianMs)ms", "$($r.TlsMedianMs)ms", "$($r.HttpMedianMs)ms"))
    }

    Write-AtomicUtf8File -Path $txtPath -Content $sb.ToString()

    return [PSCustomObject]@{
        JsonPath = $jsonPath
        TxtPath  = $txtPath
    }
}

Export-ModuleMember -Function `
    Get-Percentile, `
    Invoke-TimedEndpointProbe, `
    Invoke-MGetwayBenchmark, `
    Export-DiagnosticsReport
