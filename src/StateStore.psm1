# M.Getway Atomic State Store, Global Concurrency Lock & Schema Migration (v2 -> v3)

$script:StateSchemaVersion = "3.0.0"
$script:ConfigSchemaVersion = "3.0.0"

function Write-AtomicUtf8File {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $tmpPath = "$Path.tmp.$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    try {
        [System.IO.File]::WriteAllText($tmpPath, $Content, $utf8NoBom)
        if (Test-Path $Path) {
            try {
                [System.IO.File]::Replace($tmpPath, $Path, $null)
            } catch {
                Move-Item -Path $tmpPath -Destination $Path -Force
            }
        } else {
            Move-Item -Path $tmpPath -Destination $Path -Force
        }
    } catch {
        if (Test-Path $tmpPath) {
            Remove-Item -Path $tmpPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Enter-MGetwayGlobalLock {
    param(
        [string]$LockName = "Local\M.Getway.RouteLifecycle.Lock",
        [int]$TimeoutMs = 15000
    )

    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($false, $LockName, [ref]$createdNew)
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne($TimeoutMs)
    } catch [System.Threading.AbandonedMutexException] {
        # Previous process crashed holding the lock; we now own it safely
        $acquired = $true
    }

    if (-not $acquired) {
        $mutex.Dispose()
        throw "Another M.Getway operation is currently in progress (lock timeout after ${TimeoutMs}ms)."
    }

    return $mutex
}

function Exit-MGetwayGlobalLock {
    param($Mutex)
    if ($null -eq $Mutex) { return }
    try { $Mutex.ReleaseMutex() } catch {}
    try { $Mutex.Dispose() } catch {}
}

function Convert-ConfigToV3 {
    param($Config)

    if ($null -eq $Config) {
        return [PSCustomObject]@{
            meta = [PSCustomObject]@{
                appName       = "M.Getway"
                schemaVersion = $script:ConfigSchemaVersion
                version       = "3.0.0"
                description   = "Iranian Split-Tunnel Domain & Policy Registry for M.Getway"
                lastUpdated   = (Get-Date).ToUniversalTime().ToString("o")
            }
            settings = [PSCustomObject]@{
                updateUrl         = "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/domains.json"
                appUpdateUrl      = "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/version.json"
                preferredAdapter  = "Auto"
                fallbackDns       = @("178.22.122.100", "185.51.200.2", "1.1.1.1", "8.8.8.8")
                parallelThreads   = 16
                dnsTimeoutSec     = 3
                dnsRetries        = 1
                routeMetric       = 1
                enableAnimations  = $true
            }
            policy = [PSCustomObject]@{
                sharedIpPolicy              = "warn-skip"
                dnsSelectionPolicy          = "primary-first"
                includeIranPrefixes         = $false
                maxPrefixRoutes             = 1500
                ipv6Mode                    = "unsupported"
                removeRoutesOnVpnDisconnect = $false
                autoFlushDns                = $false
            }
            prefixSources = [PSCustomObject]@{
                ipv4Urls    = @(
                    "https://www.ipdeny.com/ipblocks/data/aggregated/ir-aggregated.zone",
                    "https://raw.githubusercontent.com/herrbischoff/country-ip-blocks/master/ipv4/ir.cidr"
                )
                ipv6Urls    = @(
                    "https://www.ipdeny.com/ipv6/ipaddresses/aggregated/ir-aggregated.zone"
                )
                minExpectedIpv4Prefixes = 100
                maxAllowedIpv4Prefixes  = 15000
            }
            exclusions = [PSCustomObject]@{
                domains = @()
                ips     = @()
                cidrs   = @()
            }
            customDomains = @()
            categories    = @()
        }
    }

    # Ensure meta
    if ($null -eq $Config.meta) {
        $Config | Add-Member -NotePropertyName meta -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    if (-not $Config.meta.PSObject.Properties['schemaVersion']) {
        $Config.meta | Add-Member -NotePropertyName schemaVersion -NotePropertyValue $script:ConfigSchemaVersion -Force
    } else {
        $Config.meta.schemaVersion = $script:ConfigSchemaVersion
    }

    # Ensure settings defaults
    if ($null -eq $Config.settings) {
        $Config | Add-Member -NotePropertyName settings -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    $settingDefaults = @{
        updateUrl        = "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/domains.json"
        appUpdateUrl     = "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/version.json"
        preferredAdapter = "Auto"
        fallbackDns      = @("178.22.122.100", "185.51.200.2", "1.1.1.1", "8.8.8.8")
        parallelThreads  = 16
        dnsTimeoutSec    = 3
        dnsRetries       = 1
        routeMetric      = 1
        enableAnimations = $true
    }
    foreach ($k in $settingDefaults.Keys) {
        if (-not $Config.settings.PSObject.Properties[$k]) {
            $Config.settings | Add-Member -NotePropertyName $k -NotePropertyValue $settingDefaults[$k] -Force
        }
    }
    # Cap parallelThreads sensibly (1..32)
    if ($Config.settings.parallelThreads -lt 1) { $Config.settings.parallelThreads = 1 }
    if ($Config.settings.parallelThreads -gt 32) { $Config.settings.parallelThreads = 32 }

    # Ensure policy
    if (-not $Config.PSObject.Properties['policy'] -or $null -eq $Config.policy) {
        $Config | Add-Member -NotePropertyName policy -NotePropertyValue ([PSCustomObject]@{
            sharedIpPolicy              = "warn-skip"
            dnsSelectionPolicy          = "primary-first"
            includeIranPrefixes         = $false
            maxPrefixRoutes             = 1500
            ipv6Mode                    = "unsupported"
            removeRoutesOnVpnDisconnect = $false
            autoFlushDns                = $false
        }) -Force
    }

    # Ensure prefixSources
    if (-not $Config.PSObject.Properties['prefixSources'] -or $null -eq $Config.prefixSources) {
        $Config | Add-Member -NotePropertyName prefixSources -NotePropertyValue ([PSCustomObject]@{
            ipv4Urls                = @(
                "https://www.ipdeny.com/ipblocks/data/aggregated/ir-aggregated.zone",
                "https://raw.githubusercontent.com/herrbischoff/country-ip-blocks/master/ipv4/ir.cidr"
            )
            ipv6Urls                = @(
                "https://www.ipdeny.com/ipv6/ipaddresses/aggregated/ir-aggregated.zone"
            )
            minExpectedIpv4Prefixes = 100
            maxAllowedIpv4Prefixes  = 15000
        }) -Force
    }

    # Ensure exclusions
    if (-not $Config.PSObject.Properties['exclusions'] -or $null -eq $Config.exclusions) {
        $Config | Add-Member -NotePropertyName exclusions -NotePropertyValue ([PSCustomObject]@{
            domains = @()
            ips     = @()
            cidrs   = @()
        }) -Force
    }

    if (-not $Config.PSObject.Properties['customDomains'] -or $null -eq $Config.customDomains) {
        $Config | Add-Member -NotePropertyName customDomains -NotePropertyValue @() -Force
    }
    if (-not $Config.PSObject.Properties['categories'] -or $null -eq $Config.categories) {
        $Config | Add-Member -NotePropertyName categories -NotePropertyValue @() -Force
    }

    return $Config
}

function Read-MGetwayConfig {
    param([Parameter(Mandatory = $true)][string]$ConfigPath)

    if (-not (Test-Path $ConfigPath)) {
        $cfg = Convert-ConfigToV3 -Config $null
        Save-MGetwayConfig -ConfigPath $ConfigPath -Config $cfg
        return $cfg
    }

    $raw = Get-Content -Path $ConfigPath -Raw -Encoding UTF8
    $parsed = $raw | ConvertFrom-Json
    $migrated = Convert-ConfigToV3 -Config $parsed
    return $migrated
}

function Save-MGetwayConfig {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)]$Config
    )
    if ($Config.meta) {
        $Config.meta.lastUpdated = (Get-Date).ToUniversalTime().ToString("o")
        $Config.meta.version = "3.0.0"
        $Config.meta.schemaVersion = $script:ConfigSchemaVersion
    }
    $json = $Config | ConvertTo-Json -Depth 12
    Write-AtomicUtf8File -Path $ConfigPath -Content $json
}

function Convert-StateToV3 {
    param($State)

    if ($null -eq $State) { return $null }

    # Already v3
    if ($State.PSObject.Properties['SchemaVersion'] -and $State.SchemaVersion -eq $script:StateSchemaVersion) {
        return $State
    }

    # Migrate v2.x state (AddedRoutes with IP/Prefix/Domains) -> v3.0.0
    $nowIso = (Get-Date).ToUniversalTime().ToString("o")
    $migratedRoutes = @()
    if ($State.PSObject.Properties['AddedRoutes'] -and $State.AddedRoutes) {
        foreach ($r in $State.AddedRoutes) {
            $pfx = if ($r.Prefix) { $r.Prefix } elseif ($r.IP) { "$($r.IP)/32" } else { continue }
            $ipVal = if ($r.IP) { $r.IP } else { ($pfx -split '/')[0] }
            $migratedRoutes += [PSCustomObject]@{
                Prefix         = $pfx
                IP             = $ipVal
                InterfaceIndex = $State.InterfaceIndex
                NextHop        = $State.Gateway
                RouteMetric    = 1
                OwnedByMGetway = $true
                Source         = "migrated-v2"
                Domains        = if ($r.Domains) { $r.Domains } else { "" }
                AddedAt        = if ($State.Updated) { $State.Updated } else { $nowIso }
                ExpiresAt      = $null
            }
        }
    }

    return [PSCustomObject]@{
        App            = "M.Getway"
        SchemaVersion  = $script:StateSchemaVersion
        Version        = "3.0.0"
        InterfaceIndex = $State.InterfaceIndex
        InterfaceAlias = if ($State.InterfaceAlias) { $State.InterfaceAlias } else { "Unknown" }
        Gateway        = $State.Gateway
        Ipv6Mode       = "unsupported"
        ManagedRoutes  = $migratedRoutes
        AddedRoutes    = $migratedRoutes
        SnapshotBefore = @()
        Updated        = if ($State.Updated) { $State.Updated } else { $nowIso }
        MigratedFrom   = if ($State.Version) { $State.Version } else { "2.x" }
    }
}

function Read-MGetwayState {
    param([Parameter(Mandatory = $true)][string]$StatePath)

    if (-not (Test-Path $StatePath)) { return $null }
    try {
        $raw = Get-Content -Path $StatePath -Raw -Encoding UTF8
        $parsed = $raw | ConvertFrom-Json
        $v3 = Convert-StateToV3 -State $parsed
        if ($parsed.SchemaVersion -ne $script:StateSchemaVersion -and $v3) {
            Save-MGetwayState -StatePath $StatePath -State $v3
        }
        return $v3
    } catch {
        Write-MGetwayLog -Level "ERROR" -Component "StateStore" -Message "Failed to parse state file" -Detail $_.Exception.Message
        return $null
    }
}

function Save-MGetwayState {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)]$State
    )
    $json = $State | ConvertTo-Json -Depth 10
    Write-AtomicUtf8File -Path $StatePath -Content $json
}

function Remove-MGetwayState {
    param([Parameter(Mandatory = $true)][string]$StatePath)
    if (Test-Path $StatePath) {
        Remove-Item -Path $StatePath -Force -ErrorAction SilentlyContinue
    }
}

Export-ModuleMember -Function `
    Write-AtomicUtf8File, `
    Enter-MGetwayGlobalLock, `
    Exit-MGetwayGlobalLock, `
    Convert-ConfigToV3, `
    Read-MGetwayConfig, `
    Save-MGetwayConfig, `
    Convert-StateToV3, `
    Read-MGetwayState, `
    Save-MGetwayState, `
    Remove-MGetwayState
