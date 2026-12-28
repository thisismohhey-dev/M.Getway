# M.Getway Iranian IPv4 / IPv6 Prefix Provider (Validated BGP/RIR CIDR Cache)

function Test-ValidIPv4Cidr {
    param([string]$Cidr)
    if ([string]::IsNullOrWhiteSpace($Cidr)) { return $false }
    $parts = $Cidr.Trim() -split '/'
    if ($parts.Count -ne 2) { return $false }

    $prefixLen = 0
    if (-not [int]::TryParse($parts[1], [ref]$prefixLen)) { return $false }
    # Never allow /0../7 (too broad / default route risk) or > /32
    if ($prefixLen -lt 8 -or $prefixLen -gt 32) { return $false }

    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($parts[0], [ref]$addr)) { return $false }
    if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }

    if (Test-IsPrivateOrReservedIPv4 -IP $parts[0]) { return $false }
    return $true
}

function Test-ValidIPv6Cidr {
    param([string]$Cidr)
    if ([string]::IsNullOrWhiteSpace($Cidr)) { return $false }
    $parts = $Cidr.Trim() -split '/'
    if ($parts.Count -ne 2) { return $false }

    $prefixLen = 0
    if (-not [int]::TryParse($parts[1], [ref]$prefixLen)) { return $false }
    if ($prefixLen -lt 16 -or $prefixLen -gt 128) { return $false }

    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($parts[0], [ref]$addr)) { return $false }
    if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetworkV6) { return $false }
    return $true
}

function ConvertFrom-PrefixFeedText {
    param(
        [string]$RawText,
        [ValidateSet("IPv4", "IPv6")][string]$Family = "IPv4"
    )

    $valid = [System.Collections.Generic.HashSet[string]]::new()
    $invalidCount = 0

    if ([string]::IsNullOrWhiteSpace($RawText)) {
        return [PSCustomObject]@{ Prefixes = @(); InvalidCount = 0 }
    }

    foreach ($line in ($RawText -split '[\r\n]+')) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith("#") -or $t.StartsWith(";")) { continue }
        # Strip inline comments if any
        $token = ($t -split '[\s#;]+')[0].Trim()
        if (-not $token) { continue }

        $ok = if ($Family -eq "IPv4") { Test-ValidIPv4Cidr $token } else { Test-ValidIPv6Cidr $token }
        if ($ok) {
            [void]$valid.Add($token)
        } else {
            $invalidCount++
        }
    }

    return [PSCustomObject]@{
        Prefixes     = @($valid | Sort-Object)
        InvalidCount = $invalidCount
    }
}

function Get-PrefixCachePath {
    param([string]$StateDir)
    return (Join-Path $StateDir "iran-prefixes.json")
}

function Read-PrefixCache {
    param([string]$CachePath)
    if (-not (Test-Path $CachePath)) { return $null }
    try {
        $raw = Get-Content -Path $CachePath -Raw -Encoding UTF8
        return ($raw | ConvertFrom-Json)
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "PrefixProvider" -Message "Failed to read prefix cache" -Detail $_.Exception.Message
        return $null
    }
}

function Update-IranPrefixCache {
    param(
        $Config,
        [Parameter(Mandatory = $true)][string]$CachePath,
        [string]$CustomIpv4Url = "",
        [int]$TimeoutSec = 15
    )

    $ipv4Urls = @()
    if ($CustomIpv4Url) {
        $ipv4Urls += $CustomIpv4Url
    } elseif ($Config.prefixSources -and $Config.prefixSources.ipv4Urls) {
        $ipv4Urls += $Config.prefixSources.ipv4Urls
    }

    $ipv6Urls = @()
    if ($Config.prefixSources -and $Config.prefixSources.ipv6Urls) {
        $ipv6Urls += $Config.prefixSources.ipv6Urls
    }

    $minExpected = if ($Config.prefixSources -and $Config.prefixSources.minExpectedIpv4Prefixes) { [int]$Config.prefixSources.minExpectedIpv4Prefixes } else { 100 }
    $maxAllowed  = if ($Config.prefixSources -and $Config.prefixSources.maxAllowedIpv4Prefixes) { [int]$Config.prefixSources.maxAllowedIpv4Prefixes } else { 15000 }

    $ipv4Result = $null
    $usedIpv4Url = ""
    $errors = @()

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    foreach ($url in $ipv4Urls) {
        if (-not $url) { continue }
        try {
            $raw = if ($url -match '^https?://') {
                (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop).Content
            } elseif (Test-Path $url) {
                Get-Content -Path $url -Raw -Encoding UTF8
            } else {
                throw "Source not found: $url"
            }

            $parsed = ConvertFrom-PrefixFeedText -RawText $raw -Family "IPv4"
            if ($parsed.Prefixes.Count -lt $minExpected) {
                throw "Validation failed: got $($parsed.Prefixes.Count) IPv4 prefixes (minimum required: $minExpected)"
            }
            if ($parsed.Prefixes.Count -gt $maxAllowed) {
                throw "Validation failed: got $($parsed.Prefixes.Count) IPv4 prefixes (maximum allowed: $maxAllowed)"
            }

            $ipv4Result = $parsed
            $usedIpv4Url = $url
            break
        } catch {
            $msg = "IPv4 feed failed ($url): $($_.Exception.Message)"
            $errors += $msg
            Write-MGetwayLog -Level "WARN" -Component "PrefixProvider" -Message $msg
        }
    }

    if (-not $ipv4Result) {
        # Preserve existing healthy cache!
        $existing = Read-PrefixCache -CachePath $CachePath
        return [PSCustomObject]@{
            Success        = $false
            PreservedCache = ($null -ne $existing)
            Ipv4Count      = if ($existing -and $existing.ipv4) { @($existing.ipv4).Count } else { 0 }
            Ipv6Count      = if ($existing -and $existing.ipv6) { @($existing.ipv6).Count } else { 0 }
            SourceUrl      = if ($existing) { $existing.ipv4SourceUrl } else { "" }
            Errors         = $errors
        }
    }

    # Optional IPv6 feed (stored separately, never mixed with IPv4)
    $ipv6Prefixes = @()
    $usedIpv6Url = ""
    foreach ($url6 in $ipv6Urls) {
        if (-not $url6) { continue }
        try {
            $raw6 = if ($url6 -match '^https?://') {
                (Invoke-WebRequest -Uri $url6 -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop).Content
            } elseif (Test-Path $url6) {
                Get-Content -Path $url6 -Raw -Encoding UTF8
            } else { continue }

            $parsed6 = ConvertFrom-PrefixFeedText -RawText $raw6 -Family "IPv6"
            if ($parsed6.Prefixes.Count -gt 0) {
                $ipv6Prefixes = $parsed6.Prefixes
                $usedIpv6Url = $url6
                break
            }
        } catch {
            Write-MGetwayLog -Level "WARN" -Component "PrefixProvider" -Message "IPv6 feed failed ($url6)" -Detail $_.Exception.Message
        }
    }

    $nowIso = (Get-Date).ToUniversalTime().ToString("o")
    $cacheObj = [PSCustomObject]@{
        schemaVersion = "3.0.0"
        updatedAt     = $nowIso
        ipv4SourceUrl = $usedIpv4Url
        ipv6SourceUrl = $usedIpv6Url
        ipv4Count     = $ipv4Result.Prefixes.Count
        ipv6Count     = $ipv6Prefixes.Count
        invalidSkipped= $ipv4Result.InvalidCount
        ipv4          = $ipv4Result.Prefixes
        ipv6          = $ipv6Prefixes
    }

    Write-AtomicUtf8File -Path $CachePath -Content ($cacheObj | ConvertTo-Json -Depth 6)
    Write-MGetwayLog -Level "INFO" -Component "PrefixProvider" -Message "Updated Iran prefix cache: $($ipv4Result.Prefixes.Count) IPv4, $($ipv6Prefixes.Count) IPv6 from $usedIpv4Url"

    return [PSCustomObject]@{
        Success        = $true
        PreservedCache = $false
        Ipv4Count      = $ipv4Result.Prefixes.Count
        Ipv6Count      = $ipv6Prefixes.Count
        SourceUrl      = $usedIpv4Url
        UpdatedAt      = $nowIso
        Errors         = $errors
    }
}

function Test-IPv4InPrefixList {
    param(
        [Parameter(Mandatory = $true)][string]$IP,
        [string[]]$Prefixes
    )
    if (-not $Prefixes -or $Prefixes.Count -eq 0) { return $null }
    foreach ($p in $Prefixes) {
        if (Test-IPv4InCidr -IP $IP -Cidr $p) {
            return $p
        }
    }
    return $null
}

Export-ModuleMember -Function `
    Test-ValidIPv4Cidr, `
    Test-ValidIPv6Cidr, `
    ConvertFrom-PrefixFeedText, `
    Get-PrefixCachePath, `
    Read-PrefixCache, `
    Update-IranPrefixCache, `
    Test-IPv4InPrefixList
