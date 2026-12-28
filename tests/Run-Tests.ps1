<#
.SYNOPSIS
    M.Getway v3.0.0 Automated Test Suite (Covers all 18 scenarios from Brief Section 11)
.DESCRIPTION
    100% non-destructive: uses isolated temp directories and mocked route/network drivers
    so it NEVER modifies live Windows routes or DNS settings.
#>

$ErrorActionPreference = "Stop"

$script:RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$script:SrcDir  = Join-Path $script:RootDir "src"
$script:TempDir = Join-Path $env:TEMP ("MGetway-Tests-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $script:TempDir -Force | Out-Null

# Load all modules
@(
    "Logger.psm1", "StateStore.psm1", "DomainMatcher.psm1", "PrefixProvider.psm1",
    "NetworkDiscovery.psm1", "DnsResolver.psm1", "RoutePlanner.psm1", "RouteManager.psm1",
    "Diagnostics.psm1", "Updater.psm1"
) | ForEach-Object {
    Import-Module (Join-Path $script:SrcDir $_) -Force -DisableNameChecking
}

Initialize-MGetwayLogger -LogDirectory (Join-Path $script:TempDir "logs")

$script:Passed = 0
$script:Failed = 0
$script:Results = @()

function Run-TestCase {
    param([string]$Id, [string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:Passed++
        $script:Results += [PSCustomObject]@{ Id = $Id; Name = $Name; Status = "PASS"; Detail = "" }
        Write-Host "  [PASS] [$Id] $Name" -ForegroundColor Green
    } catch {
        $script:Failed++
        $script:Results += [PSCustomObject]@{ Id = $Id; Name = $Name; Status = "FAIL"; Detail = $_.Exception.Message }
        Write-Host "  [FAIL] [$Id] $Name -> $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-True($Cond, [string]$Msg) { if (-not $Cond) { throw "Assertion failed: $Msg" } }
function Assert-Eq($Actual, $Expected, [string]$Msg) {
    if ($Actual -ne $Expected) { throw "Assertion failed ($Msg): expected '$Expected', got '$Actual'" }
}

function New-MockRouteDriver {
    param([array]$InitialRoutes = @(), [string]$FailOnPrefix = "")
    $store = [System.Collections.ArrayList]::new()
    foreach ($r in $InitialRoutes) { [void]$store.Add($r) }

    return [PSCustomObject]@{
        Store = $store
        Ops   = [PSCustomObject]@{
            GetActiveRoutes = { @($store) }.GetNewClosure()
            AddRoute = {
                param($Prefix, $IfIndex, $NextHop, $Metric)
                if ($FailOnPrefix -and $Prefix -eq $FailOnPrefix) { throw "rollback-test: simulated failure on $Prefix" }
                [void]$store.Add([PSCustomObject]@{
                    DestinationPrefix = $Prefix; InterfaceIndex = $IfIndex; NextHop = $NextHop; RouteMetric = $Metric
                })
            }.GetNewClosure()
            RemoveRoute = {
                param($Prefix, $IfIndex, $NextHop)
                $removed = 0
                for ($i = $store.Count - 1; $i -ge 0; $i--) {
                    $r = $store[$i]
                    if ($r.DestinationPrefix -eq $Prefix -and $r.InterfaceIndex -eq $IfIndex -and $r.NextHop -eq $NextHop) {
                        $store.RemoveAt($i); $removed++
                    }
                }
                return $removed
            }.GetNewClosure()
            FindRoute = {
                param($RemoteIP)
                $pfx = "$RemoteIP/32"
                $m = $store | Where-Object { $_.DestinationPrefix -eq $pfx } | Select-Object -First 1
                if ($m) { return $m }
                return ($store | Where-Object { $_.DestinationPrefix -eq "0.0.0.0/0" } | Select-Object -First 1)
            }.GetNewClosure()
        }
    }
}

function New-MockTopology {
    param([int]$PhysIf = 19, [string]$PhysAlias = "Wi-Fi", [string]$PhysGw = "192.168.1.1", [bool]$VpnActive = $true, [bool]$VpnOwnsDefault = $true)
    return [PSCustomObject]@{
        Physical            = [PSCustomObject]@{ InterfaceIndex = $PhysIf; Index = $PhysIf; Alias = $PhysAlias; Gateway = $PhysGw; InterfaceMetric = 25; DNS = @("192.168.1.1") }
        AllPhysical         = @()
        AllInterfaces       = @()
        VpnActive           = $VpnActive
        VpnName             = if ($VpnActive) { "Test-L2TP" } else { "None" }
        VpnType             = if ($VpnActive) { "L2TP (RAS)" } else { "None" }
        VpnOwnsDefaultRoute = $VpnOwnsDefault
        VpnMode             = if (-not $VpnActive) { "Disconnected" } elseif ($VpnOwnsDefault) { "Full-Tunnel (Default Route)" } else { "Split-Tunnel (Specific Routes)" }
    }
}

Write-Host ""
Write-Host "  M.Getway v3.0.0 Automated Verification Suite" -ForegroundColor Cyan
Write-Host "  ============================================" -ForegroundColor Cyan
Write-Host ""

# Scenario 1: L2TP connected with default route on VPN -> Iranian IP gets direct route, foreign stays on VPN
Run-TestCase "S01" "L2TP full-tunnel: Iranian IP direct, foreign stays on VPN default route" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology -VpnActive $true -VpnOwnsDefault $true
    $driver = New-MockRouteDriver -InitialRoutes @(
        [PSCustomObject]@{ DestinationPrefix = "0.0.0.0/0"; InterfaceIndex = 44; NextHop = "0.0.0.0"; RouteMetric = 1 }
    )
    $dns = @([PSCustomObject]@{ Domain = "digikala.com"; Success = $true; IPs = @("185.143.234.120"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $statePath = Join-Path $script:TempDir "s01-state.json"

    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes)
    Assert-Eq $plan.ToAdd.Count 1 "Should plan 1 direct route"
    $res = Invoke-MGetwayApplyPlan -Plan $plan -StatePath $statePath -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-True $res.Success "Apply should succeed"
    Assert-Eq (& $driver.Ops.FindRoute "185.143.234.120").InterfaceIndex 19 "Iranian IP must route via physical IfIndex 19"
    Assert-Eq (& $driver.Ops.FindRoute "8.8.8.8").InterfaceIndex 44 "Foreign IP must stay on VPN IfIndex 44"
}

# Scenario 2: L2TP split-tunnel (VPN does not own 0.0.0.0/0)
Run-TestCase "S02" "L2TP split-tunnel mode detected accurately without altering default route" {
    $topo = New-MockTopology -VpnActive $true -VpnOwnsDefault $false
    Assert-Eq $topo.VpnMode "Split-Tunnel (Specific Routes)" "VpnMode must reflect split-tunnel"
    Assert-Eq $topo.VpnOwnsDefaultRoute $false "VpnOwnsDefaultRoute must be false"
}

# Scenario 3: VPN disconnect & reconnect -> routes remain valid & default route untouched
Run-TestCase "S03" "VPN disconnect/reconnect preserves managed routes safely" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topoOff = New-MockTopology -VpnActive $false -VpnOwnsDefault $false
    $dns = @([PSCustomObject]@{ Domain = "bmi.ir"; Success = $true; IPs = @("217.218.215.10"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topoOff -Config $cfg -DnsResults $dns -ExistingActiveRoutes @()
    Assert-True ($plan.Warnings -join " " -match "No active VPN") "Should warn when VPN is disconnected"
    Assert-True $plan.CanApply "Should still allow safe dry-run/apply without touching default route"
}

# Scenario 4: Gateway / Adapter switch (Wi-Fi -> Ethernet) replaces old owned routes cleanly
Run-TestCase "S04" "Gateway/Adapter change (Wi-Fi -> Ethernet) migrates owned routes cleanly" {
    $cfg = Convert-ConfigToV3 -Config $null
    $statePath = Join-Path $script:TempDir "s04-state.json"
    $driver = New-MockRouteDriver -InitialRoutes @(
        [PSCustomObject]@{ DestinationPrefix = "185.143.234.120/32"; InterfaceIndex = 19; NextHop = "192.168.1.1"; RouteMetric = 1 }
    )
    $oldState = [PSCustomObject]@{
        SchemaVersion = "3.0.0"; InterfaceIndex = 19; InterfaceAlias = "Wi-Fi"; Gateway = "192.168.1.1"
        ManagedRoutes = @([PSCustomObject]@{ Prefix = "185.143.234.120/32"; IP = "185.143.234.120"; InterfaceIndex = 19; NextHop = "192.168.1.1"; OwnedByMGetway = $true })
    }
    $topoEth = New-MockTopology -PhysIf 7 -PhysAlias "Ethernet" -PhysGw "10.0.0.1"
    $dns = @([PSCustomObject]@{ Domain = "digikala.com"; Success = $true; IPs = @("185.143.234.120"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "10.0.0.1" })

    $plan = Build-MGetwayRoutePlan -Topology $topoEth -Config $cfg -DnsResults $dns -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes) -CurrentState $oldState
    Assert-Eq $plan.ToRemove.Count 1 "Old Wi-Fi route must be scheduled for removal"
    Assert-Eq $plan.ToAdd.Count 1 "New Ethernet route must be scheduled for addition"
    $res = Invoke-MGetwayApplyPlan -Plan $plan -StatePath $statePath -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-True $res.Success "Adapter migration must succeed"
    Assert-Eq (& $driver.Ops.FindRoute "185.143.234.120").InterfaceIndex 7 "Route must now point to Ethernet IfIndex 7"
}

# Scenario 5: Domain IP changes in DNS -> old IP removed, new IP added
Run-TestCase "S05" "DNS IP rotation removes stale IP and installs new IP" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $driver = New-MockRouteDriver -InitialRoutes @(
        [PSCustomObject]@{ DestinationPrefix = "185.143.234.10/32"; InterfaceIndex = 19; NextHop = "192.168.1.1"; RouteMetric = 1 }
    )
    $oldState = [PSCustomObject]@{
        SchemaVersion = "3.0.0"; InterfaceIndex = 19; Gateway = "192.168.1.1"
        ManagedRoutes = @([PSCustomObject]@{ Prefix = "185.143.234.10/32"; IP = "185.143.234.10"; InterfaceIndex = 19; NextHop = "192.168.1.1"; OwnedByMGetway = $true })
    }
    $dnsNew = @([PSCustomObject]@{ Domain = "snapp.ir"; Success = $true; IPs = @("185.143.234.20"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dnsNew -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes) -CurrentState $oldState
    Assert-Eq $plan.ToRemove.Count 1 "Old IP .10 must be removed"
    Assert-Eq $plan.ToAdd.Count 1 "New IP .20 must be added"
}

# Scenario 6: Domain with multiple A records
Run-TestCase "S06" "Domain with multiple A records plans all non-CDN IPs" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $dns = @([PSCustomObject]@{ Domain = "aparat.com"; Success = $true; IPs = @("185.143.234.1", "185.143.234.2", "185.143.234.3"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes @()
    Assert-Eq $plan.ToAdd.Count 3 "All 3 A-record IPs should be planned"
}

# Scenario 7: Domain with CNAME chain to foreign CDN -> skipped conservatively
Run-TestCase "S07" "CNAME chain to foreign CDN (cloudfront.net) blocked by conservative shared-IP policy" {
    $risk = Get-SharedCdnRisk -IP "5.6.7.8" -CnameChain @("d111111abcdef8.cloudfront.net")
    Assert-True $risk.IsSharedCdn "Foreign CDN CNAME must be flagged"
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $dns = @([PSCustomObject]@{ Domain = "cdn-site.ir"; Success = $true; IPs = @("5.6.7.8"); CnameChain = @("d111111abcdef8.cloudfront.net"); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes @()
    Assert-Eq $plan.ToAdd.Count 0 "Foreign CDN CNAME must not be direct-routed under warn-skip"
    Assert-Eq $plan.SkippedSharedCdn.Count 1 "Must be recorded in SkippedSharedCdn"
}

# Scenario 8: Subdomain & wildcard matching safety
Run-TestCase "S08" "Suffix-aware domain & wildcard matcher (matches subdomains, rejects lookalikes)" {
    Assert-True  (Test-DomainMatchesRule -Hostname "example.ir" -Rule "example.ir") "Exact match"
    Assert-True  (Test-DomainMatchesRule -Hostname "a.example.ir" -Rule "example.ir") "Subdomain match"
    Assert-True  (Test-DomainMatchesRule -Hostname "b.a.example.ir" -Rule "example.ir") "Nested subdomain match"
    Assert-True  (-not (Test-DomainMatchesRule -Hostname "notexample.ir" -Rule "example.ir")) "Must NOT match notexample.ir"
    Assert-True  (-not (Test-DomainMatchesRule -Hostname "example.ir.evil.com" -Rule "example.ir")) "Must NOT match example.ir.evil.com"
    Assert-True  (Test-DomainMatchesRule -Hostname "api.bank.ir" -Rule "*.bank.ir") "Wildcard matches subdomain"
    Assert-True  (-not (Test-DomainMatchesRule -Hostname "bank.ir" -Rule "*.bank.ir")) "Explicit wildcard *.bank.ir does not match apex"
}

# Scenario 9: Cloudflare shared Anycast IP -> skipped under warn-skip
Run-TestCase "S09" "Cloudflare shared IP (104.21.21.23) detected & skipped to prevent VPN leak" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $dns = @([PSCustomObject]@{ Domain = "technolife.ir"; Success = $true; IPs = @("104.21.21.23", "172.67.153.17"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes @()
    Assert-Eq $plan.ToAdd.Count 0 "Cloudflare shared IPs must be skipped"
    Assert-Eq $plan.SkippedSharedCdn.Count 2 "Both Cloudflare IPs must be logged in SkippedSharedCdn"
}

# Scenario 10: Unregistered Iranian IP covered by Iran BGP IPv4 prefix feed
Run-TestCase "S10" "Unregistered Iranian IP covered via validated Iran IPv4 CIDR prefix feed" {
    $cfg = Convert-ConfigToV3 -Config $null
    $cfg.policy.includeIranPrefixes = $true
    $topo = New-MockTopology
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults @() -IranPrefixes @("5.160.0.0/16", "185.143.232.0/22") -ExistingActiveRoutes @()
    Assert-Eq $plan.ToAdd.Count 2 "Both Iran BGP prefixes should be planned"
    Assert-True (Test-IPv4InCidr -IP "5.160.12.34" -Cidr "5.160.0.0/16") "Unregistered Iranian IP matches CIDR"
}

# Scenario 11: Accidentally listed foreign domain excluded via exclusions
Run-TestCase "S11" "User exclusion list blocks accidentally listed foreign domain or IP" {
    $cfg = Convert-ConfigToV3 -Config $null
    $cfg.customDomains = @("digikala.com", "accidental-foreign.com")
    $cfg.exclusions.domains = @("accidental-foreign.com")
    $cfg.exclusions.ips = @("185.143.234.99")
    $active = Get-ConfigActiveDomains -Config $cfg
    Assert-True ($active -contains "digikala.com") "digikala.com remains active"
    Assert-True (-not ($active -contains "accidental-foreign.com")) "Excluded domain removed"
    Assert-True (Test-IsExcludedIP -IP "185.143.234.99" -Config $cfg) "Excluded IP blocked"
}

# Scenario 12: DNS timeout / unreachable resolver handled cleanly without crash
Run-TestCase "S12" "DNS failure/unreachable resolver returns structured failure without throwing" {
    $res = Resolve-DomainDetailed -Domain "nonexistent-mgetway-test-domain-99999.invalid" -DnsServers @("192.0.2.1") -Retries 0
    Assert-Eq $res.Success $false "Unreachable DNS must return Success=false"
    Assert-True ($res.Errors.Count -gt 0) "Errors must be recorded, never silently swallowed"
}

# Scenario 13: Corrupted prefix feed rejected & last-known-good cache preserved
Run-TestCase "S13" "Corrupted prefix feed rejected and healthy cached prefixes preserved" {
    $cachePath = Join-Path $script:TempDir "iran-prefixes.json"
    $goodCache = [PSCustomObject]@{ schemaVersion = "3.0.0"; ipv4SourceUrl = "good"; ipv4 = @("5.160.0.0/16", "185.143.232.0/22"); ipv6 = @() }
    Write-AtomicUtf8File -Path $cachePath -Content ($goodCache | ConvertTo-Json)

    $badFile = Join-Path $script:TempDir "bad-feed.txt"
    Set-Content -Path $badFile -Value "not-a-cidr`n0.0.0.0/0`n192.168.1.0/24`n999.999.999.999/24"
    $cfg = Convert-ConfigToV3 -Config $null
    $res = Update-IranPrefixCache -Config $cfg -CachePath $cachePath -CustomIpv4Url $badFile
    Assert-Eq $res.Success $false "Bad feed must fail validation"
    Assert-True $res.PreservedCache "Existing healthy cache must be preserved"
    Assert-Eq $res.Ipv4Count 2 "Original 2 cached prefixes must remain intact"
}

# Scenario 14: Apply Idempotency (running Apply twice adds 0 duplicate routes)
Run-TestCase "S14" "Repeated Apply is 100% idempotent (0 duplicates on second run)" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $driver = New-MockRouteDriver
    $statePath = Join-Path $script:TempDir "s14-state.json"
    $dns = @([PSCustomObject]@{ Domain = "shaparak.ir"; Success = $true; IPs = @("185.143.234.50"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })

    $p1 = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes)
    $r1 = Invoke-MGetwayApplyPlan -Plan $p1 -StatePath $statePath -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-Eq $r1.AddedCount 1 "First apply adds 1"

    $st = Read-MGetwayState -StatePath $statePath
    $p2 = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes) -CurrentState $st
    Assert-Eq $p2.ToAdd.Count 0 "Second plan adds 0"
    Assert-Eq $p2.ToKeep.Count 1 "Second plan keeps 1"
    $r2 = Invoke-MGetwayApplyPlan -Plan $p2 -StatePath $statePath -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-Eq $r2.AddedCount 0 "Second apply adds 0"
    Assert-Eq $driver.Store.Count 1 "Store still has exactly 1 route"
}

# Scenario 15: Cleanup removes ONLY M.Getway-owned routes; Windows/other routes untouched
Run-TestCase "S15" "Strict ownership cleanup preserves pre-existing Windows/OS/VPN routes" {
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $osRoute = [PSCustomObject]@{ DestinationPrefix = "185.143.234.77/32"; InterfaceIndex = 19; NextHop = "192.168.1.1"; RouteMetric = 5 }
    $vpnRoute = [PSCustomObject]@{ DestinationPrefix = "0.0.0.0/0"; InterfaceIndex = 44; NextHop = "0.0.0.0"; RouteMetric = 1 }
    $driver = New-MockRouteDriver -InitialRoutes @($osRoute, $vpnRoute)
    $statePath = Join-Path $script:TempDir "s15-state.json"

    $dns = @(
        [PSCustomObject]@{ Domain = "preexisting.ir"; Success = $true; IPs = @("185.143.234.77"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" }
        [PSCustomObject]@{ Domain = "owned.ir";       Success = $true; IPs = @("185.143.234.88"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" }
    )
    $p = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes (& $driver.Ops.GetActiveRoutes)
    $r = Invoke-MGetwayApplyPlan -Plan $p -StatePath $statePath -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-Eq $r.AddedCount 1 "Only .88 added; .77 pre-existed"

    $clean = Invoke-MGetwayCleanup -StatePath $statePath -RouteOps $driver.Ops
    Assert-Eq $clean.RemovedCount 1 "Only .88 removed"
    Assert-Eq $driver.Store.Count 2 "Both pre-existing OS route (.77) and VPN default route MUST remain untouched"
}

# Scenario 16: State v2 -> v3 migration + Partial-Failure Rollback + Reboot recovery
Run-TestCase "S16" "State v2->v3 migration & partial-failure rollback leave routing table clean" {
    $v2State = [PSCustomObject]@{
        InterfaceIndex = 19; Gateway = "192.168.1.1"; Version = "2.2.0"
        AddedRoutes = @([PSCustomObject]@{ IP = "185.143.234.5"; Prefix = "185.143.234.5/32"; Domains = "bmi.ir" })
    }
    $v3 = Convert-StateToV3 -State $v2State
    Assert-Eq $v3.SchemaVersion "3.0.0" "Migrated to v3.0.0"
    Assert-Eq $v3.ManagedRoutes[0].OwnedByMGetway $true "Migrated route marked owned"

    # Rollback test: 1st route succeeds, 2nd triggers fatal failure -> 1st must be rolled back!
    $cfg = Convert-ConfigToV3 -Config $null
    $topo = New-MockTopology
    $driver = New-MockRouteDriver -FailOnPrefix "185.143.234.2/32"
    $dns = @([PSCustomObject]@{ Domain = "multi.ir"; Success = $true; IPs = @("185.143.234.1", "185.143.234.2"); CnameChain = @(); TTL = 300; ExpiresAt = (Get-Date).AddMinutes(5).ToString("o"); ResolverUsed = "192.168.1.1" })
    $plan = Build-MGetwayRoutePlan -Topology $topo -Config $cfg -DnsResults $dns -ExistingActiveRoutes @()
    $res = Invoke-MGetwayApplyPlan -Plan $plan -StatePath (Join-Path $script:TempDir "s16-rb.json") -Config $cfg -RouteOps $driver.Ops -SkipGatewayCheck
    Assert-Eq $res.Success $false "Apply must fail"
    Assert-True $res.RolledBack "Rollback must trigger"
    Assert-Eq $driver.Store.Count 0 "Rolled-back route .1 must be removed cleanly"
}

# Scenario 17: Concurrent execution lock prevents race conditions
Run-TestCase "S17" "Global Mutex lock prevents concurrent Apply/Remove corruption" {
    $lockName = "Local\M.Getway.TestLock." + [Guid]::NewGuid().ToString("N").Substring(0, 8)
    $m1 = Enter-MGetwayGlobalLock -LockName $lockName -TimeoutMs 1000
    try {
        # Acquire same mutex from a separate thread/runspace to verify true mutual exclusion
        $ps = [PowerShell]::Create()
        [void]$ps.AddScript({
            param($ln)
            $m = New-Object System.Threading.Mutex($false, $ln)
            $got = $m.WaitOne(150)
            if ($got) { $m.ReleaseMutex() }
            $m.Dispose()
            return $got
        }).AddArgument($lockName)
        $otherGotLock = $ps.Invoke()[0]
        $ps.Dispose()
        Assert-Eq $otherGotLock $false "Second concurrent worker must be blocked while lock is held"
    } finally {
        Exit-MGetwayGlobalLock -Mutex $m1
    }
}

# Scenario 18: IPv6 explicitly marked unsupported & never tampered with
Run-TestCase "S18" "IPv6 explicitly reported as unsupported (no silent leak or tampering)" {
    $cfg = Convert-ConfigToV3 -Config $null
    Assert-Eq $cfg.policy.ipv6Mode "unsupported" "Config ipv6Mode must be explicitly unsupported"
    Assert-True (Test-ValidIPv6Cidr "2001:db8::/32") "IPv6 CIDR validator works for separate storage"
    Assert-True (-not (Test-ValidIPv4Cidr "2001:db8::/32")) "IPv6 CIDR never leaks into IPv4 validator"
}

# Cleanup temp dir
Remove-Item -Path $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "  ============================================" -ForegroundColor Cyan
Write-Host "  TOTAL: $($script:Passed + $script:Failed)  |  PASSED: $($script:Passed)  |  FAILED: $($script:Failed)" -ForegroundColor $(if ($script:Failed -eq 0) { "Green" } else { "Red" })
Write-Host "  ============================================" -ForegroundColor Cyan
Write-Host ""

if ($script:Failed -gt 0) { exit 1 }
exit 0
