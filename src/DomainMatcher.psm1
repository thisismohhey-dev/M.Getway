# M.Getway Domain Intelligence, Suffix/Wildcard Matcher & Shared-IP/CDN Risk Classifier

# Known major global shared-IP / Anycast CDN IPv4 CIDR ranges
# Routing these /32s directly through an Iranian ISP frequently breaks TLS or leaks foreign sites out of VPN.
$script:SharedCdnCidrs = @(
    @{ Provider = "Cloudflare"; Cidr = "104.16.0.0/12" }
    @{ Provider = "Cloudflare"; Cidr = "172.64.0.0/13" }
    @{ Provider = "Cloudflare"; Cidr = "173.245.48.0/20" }
    @{ Provider = "Cloudflare"; Cidr = "103.21.244.0/22" }
    @{ Provider = "Cloudflare"; Cidr = "103.22.200.0/22" }
    @{ Provider = "Cloudflare"; Cidr = "103.31.4.0/22" }
    @{ Provider = "Cloudflare"; Cidr = "141.101.64.0/18" }
    @{ Provider = "Cloudflare"; Cidr = "108.162.192.0/18" }
    @{ Provider = "Cloudflare"; Cidr = "190.93.240.0/20" }
    @{ Provider = "Cloudflare"; Cidr = "188.114.96.0/20" }
    @{ Provider = "Cloudflare"; Cidr = "197.234.240.0/22" }
    @{ Provider = "Cloudflare"; Cidr = "198.41.128.0/17" }
    @{ Provider = "Cloudflare"; Cidr = "162.158.0.0/15" }
    @{ Provider = "Cloudflare"; Cidr = "131.0.72.0/22" }
    @{ Provider = "Fastly";     Cidr = "151.101.0.0/16" }
    @{ Provider = "Fastly";     Cidr = "199.232.0.0/16" }
    @{ Provider = "CloudFront"; Cidr = "13.32.0.0/15" }
    @{ Provider = "CloudFront"; Cidr = "13.224.0.0/14" }
    @{ Provider = "CloudFront"; Cidr = "18.64.0.0/14" }
    @{ Provider = "CloudFront"; Cidr = "52.84.0.0/15" }
    @{ Provider = "CloudFront"; Cidr = "54.182.0.0/16" }
    @{ Provider = "CloudFront"; Cidr = "54.192.0.0/16" }
    @{ Provider = "CloudFront"; Cidr = "99.84.0.0/16" }
    @{ Provider = "CloudFront"; Cidr = "143.204.0.0/16" }
    @{ Provider = "Akamai";     Cidr = "23.32.0.0/11" }
    @{ Provider = "Akamai";     Cidr = "104.64.0.0/10" }
    @{ Provider = "Google";     Cidr = "142.250.0.0/15" }
    @{ Provider = "Google";     Cidr = "172.217.0.0/16" }
    @{ Provider = "Google";     Cidr = "216.58.192.0/19" }
    @{ Provider = "Microsoft";  Cidr = "13.107.0.0/16" }
)

$script:ForeignCdnCnameSuffixes = @(
    "cloudflare.net",
    "cloudflare.com",
    "cdn.cloudflare.net",
    "cloudfront.net",
    "fastly.net",
    "fastlylb.net",
    "akamaiedge.net",
    "akamaized.net",
    "edgesuite.net",
    "edgekey.net",
    "azureedge.net",
    "azurefd.net",
    "googleusercontent.com",
    "ghs.googlehosted.com",
    "herokudns.com",
    "netlify.app",
    "vercel-dns.com",
    "github.io"
)

function Format-CleanDomain {
    param([string]$InputDomain)

    if ([string]::IsNullOrWhiteSpace($InputDomain)) { return $null }
    $d = $InputDomain.Trim().ToLower()
    $d = $d -replace '^https?://', ''
    $d = $d -replace '/.*$', ''
    $d = $d -replace ':\d+$', ''

    # Support explicit wildcard like *.example.ir
    $isWildcard = $false
    if ($d.StartsWith("*.")) {
        $isWildcard = $true
        $d = $d.Substring(2)
    }

    $d = $d.Trim('.')
    if (-not $d) { return $null }
    if ($d -eq 'localhost') { return $null }
    if ($d -match '^\d{1,3}(\.\d{1,3}){3}$') { return $null }
    if ($d -match '^[0-9.*]+$') { return $null }
    if ($d -notmatch '^[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)+$') { return $null }

    if ($isWildcard) { return "*.$d" }
    return $d
}

function Convert-IPv4ToUInt32 {
    param([string]$IP)
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($IP, [ref]$addr)) { return $null }
    if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $null }
    $b = $addr.GetAddressBytes()
    return ([uint32]$b[0] -shl 24) -bor ([uint32]$b[1] -shl 16) -bor ([uint32]$b[2] -shl 8) -bor [uint32]$b[3]
}

function Test-IPv4InCidr {
    param(
        [Parameter(Mandatory = $true)][string]$IP,
        [Parameter(Mandatory = $true)][string]$Cidr
    )
    $parts = $Cidr -split '/'
    if ($parts.Count -ne 2) { return $false }
    $prefixLen = 0
    if (-not [int]::TryParse($parts[1], [ref]$prefixLen)) { return $false }
    if ($prefixLen -lt 0 -or $prefixLen -gt 32) { return $false }

    $ipVal = Convert-IPv4ToUInt32 $IP
    $netVal = Convert-IPv4ToUInt32 $parts[0]
    if ($null -eq $ipVal -or $null -eq $netVal) { return $false }

    if ($prefixLen -eq 0) { return $true }
    $mask = ([uint32]::MaxValue) -shl (32 - $prefixLen)
    return (($ipVal -band $mask) -eq ($netVal -band $mask))
}

function Test-IsPrivateOrReservedIPv4 {
    param([string]$IP)
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($IP, [ref]$addr)) { return $true }
    if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $true }
    $b = $addr.GetAddressBytes()
    return (
        $b[0] -eq 0 -or
        $b[0] -eq 10 -or
        $b[0] -eq 127 -or
        ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) -or
        ($b[0] -eq 169 -and $b[1] -eq 254) -or
        ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or
        ($b[0] -eq 192 -and $b[1] -eq 168) -or
        ($b[0] -eq 192 -and $b[1] -eq 0 -and $b[2] -eq 2) -or
        ($b[0] -eq 198 -and ($b[1] -eq 18 -or $b[1] -eq 19)) -or
        $b[0] -ge 224
    )
}

function Test-DomainMatchesRule {
    param(
        [Parameter(Mandatory = $true)][string]$Hostname,
        [Parameter(Mandatory = $true)][string]$Rule
    )

    $h = Format-CleanDomain $Hostname
    $r = Format-CleanDomain $Rule
    if (-not $h -or -not $r) { return $false }
    if ($h.StartsWith("*.")) { $h = $h.Substring(2) }

    if ($r.StartsWith("*.")) {
        $base = $r.Substring(2)
        # *.example.ir matches sub.example.ir and a.b.example.ir, NOT example.ir itself and NOT notexample.ir
        return $h.EndsWith(".$base", [System.StringComparison]::OrdinalIgnoreCase)
    }

    # Exact domain rule example.ir matches example.ir AND any subdomain *.example.ir
    # Does NOT match notexample.ir or example.ir.evil.com
    if ($h.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $h.EndsWith(".$r", [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-DomainMatchesAny {
    param(
        [Parameter(Mandatory = $true)][string]$Hostname,
        [string[]]$Rules
    )
    if (-not $Rules) { return $false }
    foreach ($rule in $Rules) {
        if (Test-DomainMatchesRule -Hostname $Hostname -Rule $rule) {
            return $true
        }
    }
    return $false
}

function Get-SharedCdnRisk {
    param(
        [string]$IP = "",
        [string[]]$CnameChain = @()
    )

    # Check IP against known shared CDN/Anycast ranges
    if ($IP) {
        foreach ($entry in $script:SharedCdnCidrs) {
            if (Test-IPv4InCidr -IP $IP -Cidr $entry.Cidr) {
                return [PSCustomObject]@{
                    IsSharedCdn = $true
                    Provider    = $entry.Provider
                    Reason      = "IP $IP belongs to global shared/anycast CDN range $($entry.Cidr) ($($entry.Provider))"
                }
            }
        }
    }

    # Check CNAME chain against foreign CDN suffixes
    if ($CnameChain) {
        foreach ($cname in $CnameChain) {
            $cleanCname = Format-CleanDomain $cname
            if (-not $cleanCname) { continue }
            foreach ($suffix in $script:ForeignCdnCnameSuffixes) {
                if (Test-DomainMatchesRule -Hostname $cleanCname -Rule $suffix) {
                    return [PSCustomObject]@{
                        IsSharedCdn = $true
                        Provider    = $suffix
                        Reason      = "CNAME '$cleanCname' points to foreign CDN/shared host ($suffix)"
                    }
                }
            }
        }
    }

    return [PSCustomObject]@{
        IsSharedCdn = $false
        Provider    = ""
        Reason      = ""
    }
}

function Get-ConfigActiveDomains {
    param($Config)

    $excludedDomains = @()
    if ($Config.exclusions -and $Config.exclusions.domains) {
        $excludedDomains = @($Config.exclusions.domains | ForEach-Object { Format-CleanDomain $_ } | Where-Object { $_ })
    }

    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($cat in $Config.categories) {
        if ($cat.enabled -ne $false) {
            foreach ($d in $cat.domains) {
                $clean = Format-CleanDomain $d
                if (-not $clean) { continue }
                # Wildcard entries like *.example.ir resolve apex example.ir for DNS, while matcher covers subdomains
                $resolvable = if ($clean.StartsWith("*.")) { $clean.Substring(2) } else { $clean }
                if (-not (Test-DomainMatchesAny -Hostname $resolvable -Rules $excludedDomains)) {
                    [void]$set.Add($resolvable)
                }
            }
        }
    }

    foreach ($d in $Config.customDomains) {
        $clean = Format-CleanDomain $d
        if (-not $clean) { continue }
        $resolvable = if ($clean.StartsWith("*.")) { $clean.Substring(2) } else { $clean }
        if (-not (Test-DomainMatchesAny -Hostname $resolvable -Rules $excludedDomains)) {
            [void]$set.Add($resolvable)
        }
    }

    return @($set | Sort-Object)
}

function Test-IsExcludedIP {
    param(
        [string]$IP,
        $Config
    )
    if (-not $Config -or -not $Config.exclusions) { return $false }
    if ($Config.exclusions.ips -and ($Config.exclusions.ips -contains $IP)) { return $true }
    if ($Config.exclusions.cidrs) {
        foreach ($cidr in $Config.exclusions.cidrs) {
            if (Test-IPv4InCidr -IP $IP -Cidr $cidr) { return $true }
        }
    }
    return $false
}

Export-ModuleMember -Function `
    Format-CleanDomain, `
    Convert-IPv4ToUInt32, `
    Test-IPv4InCidr, `
    Test-IsPrivateOrReservedIPv4, `
    Test-DomainMatchesRule, `
    Test-DomainMatchesAny, `
    Get-SharedCdnRisk, `
    Get-ConfigActiveDomains, `
    Test-IsExcludedIP
