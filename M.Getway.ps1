<#
.SYNOPSIS
    M.Getway - Smart Iranian Split-Tunnel Router for Windows
.DESCRIPTION
    Routes Iranian domains directly through your physical network gateway,
    bypassing active VPN connections with blazing-fast parallel DNS resolution,
    JSON-based domain management, remote updates, and a zero-flicker continuously
    animated TrueColor TUI.
#>

param(
    [ValidateSet("Menu", "Apply", "Status", "Remove", "Add", "Update", "Test")]
    [string]$Action = "Menu",
    [string]$Domain = "",
    [string]$Url = ""
)

$ErrorActionPreference = "Stop"

# ============================================================================
# REGION: CONSOLE & ZERO-FLICKER ANSI TRUECOLOR ENGINE
# ============================================================================
$script:ESC = [char]27
$script:AppVersion = "2.2.0"
$script:BoxWidth = 84
$script:TaskName = "M.Getway Auto-Sync"
$script:BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:ConfigFile = Join-Path $script:BaseDir "domains.json"
$script:StateDir = Join-Path $env:ProgramData "M.Getway"
$script:StateFile = Join-Path $script:StateDir "state.json"

$script:LogoLines = @(
    "  ███╗   ███╗     ██████╗ ███████╗████████╗██╗    ██╗ █████╗ ██╗   ██╗"
    "  ████╗ ████║    ██╔════╝ ██╔════╝╚══██╔══╝██║    ██║██╔══██╗╚██╗ ██╔╝"
    "  ██╔████╔██║    ██║  ███╗█████╗     ██║   ██║ █╗ ██║███████║ ╚████╔╝ "
    "  ██║╚██╔╝██║    ██║   ██║██╔══╝     ██║   ██║███╗██║██╔══██║  ╚██╔╝  "
    "  ██║ ╚═╝ ██║██╗ ╚██████╔╝███████╗   ██║   ╚███╔███╔╝██║  ██║   ██║   "
    "  ╚═╝     ╚═╝╚═╝  ╚═════╝ ╚══════╝   ╚═╝    ╚══╝╚══╝ ╚═╝  ╚═╝   ╚═╝   "
)

function Initialize-Console {
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        [Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
        $Host.UI.RawUI.WindowTitle = "M.Getway v$($script:AppVersion)  //  Smart Split-Tunnel Router"
    } catch {}

    # Enable Windows Virtual Terminal Processing (24-bit ANSI TrueColor)
    if (-not ([System.Management.Automation.PSTypeName]'MGetway.NativeConsole').Type) {
        $cs = @"
using System;
using System.Runtime.InteropServices;
namespace MGetway {
    public static class NativeConsole {
        private const int STD_OUTPUT_HANDLE = -11;
        private const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int nStdHandle);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
        public static void EnableVT() {
            IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
            uint mode;
            if (GetConsoleMode(hOut, out mode)) {
                SetConsoleMode(hOut, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
            }
        }
    }
}
"@
        try { Add-Type -TypeDefinition $cs -ErrorAction SilentlyContinue } catch {}
    }
    try { [MGetway.NativeConsole]::EnableVT() } catch {}
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Request-Elevation {
    if (Test-IsAdmin) { return $true }
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.ScriptName)`" -Action $Action"
    if ($Domain) { $argList += " -Domain `"$Domain`"" }
    if ($Url) { $argList += " -Url `"$Url`"" }
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
        exit 0
    } catch {
        Write-Host "Administrator privileges are required to modify Windows routes." -ForegroundColor Red
        exit 1
    }
}

# 24-bit RGB Color Helpers
function fg([int]$r, [int]$g, [int]$b) { return "$($script:ESC)[38;2;$r;$g;${b}m" }
function bg([int]$r, [int]$g, [int]$b) { return "$($script:ESC)[48;2;$r;$g;${b}m" }

$script:C = @{
    Reset   = "$($script:ESC)[0m"
    Bold    = "$($script:ESC)[1m"
    Cyan    = (fg 0 229 255)
    Teal    = (fg 20 241 185)
    Emerald = (fg 16 225 135)
    Electric= (fg 99 179 255)
    Purple  = (fg 189 147 249)
    Magenta = (fg 255 105 190)
    Amber   = (fg 255 198 70)
    Coral   = (fg 255 95 109)
    White   = (fg 244 247 252)
    Silver  = (fg 176 190 210)
    Muted   = (fg 112 128 152)
    Border  = (fg 48 155 205)
    SelBg   = (bg 16 58 88)
}

# Precomputed smooth neon color palette (60 steps: Cyan -> Emerald -> Blue -> Violet -> Magenta -> Cyan)
$script:NeonPalette = @()
for ($p = 0; $p -lt 60; $p++) {
    $rad = ($p / 60.0) * 2.0 * [Math]::PI
    $r = [int](125 + 115 * [Math]::Sin($rad + 4.1))
    $g = [int](175 + 75  * [Math]::Sin($rad + 0.5))
    $b = [int](205 + 50  * [Math]::Sin($rad + 2.2))
    $r = [Math]::Max(0, [Math]::Min(255, $r))
    $g = [Math]::Max(80, [Math]::Min(255, $g))
    $b = [Math]::Max(130, [Math]::Min(255, $b))
    $script:NeonPalette += (fg $r $g $b)
}

function Get-VisibleLength([string]$s) {
    return ([regex]::Replace($s, "$([char]27)\[[0-9;]*m", "")).Length
}

function Pad-Ansi([string]$s, [int]$Width) {
    $vlen = Get-VisibleLength $s
    if ($vlen -ge $Width) { return $s }
    return $s + (" " * ($Width - $vlen))
}

# ============================================================================
# REGION: BUFFERED FRAME RENDERING HELPERS (ZERO FLICKER)
# ============================================================================
function Append-AnimatedBanner {
    param(
        [System.Text.StringBuilder]$SB,
        [int]$Phase = 0
    )

    $pal = $script:NeonPalette
    $palLen = $pal.Count
    $eol = "$($script:ESC)[K`r`n"

    [void]$SB.Append($eol)
    for ($row = 0; $row -lt $script:LogoLines.Count; $row++) {
        $line = $script:LogoLines[$row]
        [void]$SB.Append("    $($script:C.Bold)")
        for ($col = 0; $col -lt $line.Length; $col++) {
            $ch = $line[$col]
            if ($ch -eq ' ') {
                [void]$SB.Append(' ')
            } else {
                $idx = ($col + ($row * 3) - $Phase) % $palLen
                if ($idx -lt 0) { $idx += $palLen }
                [void]$SB.Append($pal[$idx])
                [void]$SB.Append($ch)
            }
        }
        [void]$SB.Append("$($script:C.Reset)$eol")
    }

    # Animated neon pulse bar + tagline
    $waveWidth = 70
    $wavePos = ($Phase * 2) % $waveWidth
    [void]$SB.Append("      ")
    for ($x = 0; $x -lt $waveWidth; $x++) {
        $dist = [Math]::Abs($x - $wavePos)
        if ($dist -gt ($waveWidth / 2)) { $dist = $waveWidth - $dist }
        if ($dist -le 2) {
            [void]$SB.Append("$($script:C.Cyan)═")
        } elseif ($dist -le 6) {
            [void]$SB.Append("$($script:C.Teal)─")
        } elseif ($dist -le 12) {
            [void]$SB.Append("$($script:C.Border)─")
        } else {
            [void]$SB.Append("$($script:C.Muted)─")
        }
    }
    [void]$SB.Append("$($script:C.Reset)$eol")

    $sparkIdx = ($Phase * 2) % $palLen
    $spark = $pal[$sparkIdx]
    $tagline = "      $spark■$($script:C.Reset)  $($script:C.White)Smart Iranian Split-Tunnel Router$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Teal)Direct Gateway Engine v$($script:AppVersion)$($script:C.Reset)  $spark■$($script:C.Reset)"
    [void]$SB.Append("$tagline$eol")
    [void]$SB.Append($eol)
}

function Append-BoxTop {
    param([System.Text.StringBuilder]$SB, [string]$Title = "", [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    if ($Title) {
        $tLen = Get-VisibleLength $Title
        $rem = [Math]::Max($Width - 6 - $tLen, 1)
        [void]$SB.Append("  $($script:C.Border)╔══ $($script:C.Reset)$Title$($script:C.Border) $('═' * $rem)╗$($script:C.Reset)$eol")
    } else {
        [void]$SB.Append("  $($script:C.Border)╔$('═' * ($Width - 2))╗$($script:C.Reset)$eol")
    }
}

function Append-BoxLine {
    param([System.Text.StringBuilder]$SB, [string]$Content = "", [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    $inner = Pad-Ansi $Content ($Width - 6)
    [void]$SB.Append("  $($script:C.Border)║  $($script:C.Reset)$inner$($script:C.Border)  ║$($script:C.Reset)$eol")
}

function Append-BoxDivider {
    param([System.Text.StringBuilder]$SB, [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    [void]$SB.Append("  $($script:C.Border)╠$('═' * ($Width - 2))╣$($script:C.Reset)$eol")
}

function Append-BoxBottom {
    param([System.Text.StringBuilder]$SB, [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    [void]$SB.Append("  $($script:C.Border)╚$('═' * ($Width - 2))╝$($script:C.Reset)$eol")
}

# Direct console box helpers for non-loop screens
function Show-Banner([int]$Phase = 0) {
    $sb = [System.Text.StringBuilder]::new(4096)
    Append-AnimatedBanner -SB $sb -Phase $Phase
    [Console]::Write($sb.ToString())
}

function Write-BoxTop([int]$Width = $script:BoxWidth, [string]$Title = "") {
    $sb = [System.Text.StringBuilder]::new(256)
    Append-BoxTop -SB $sb -Title $Title -Width $Width
    [Console]::Write($sb.ToString())
}

function Write-BoxLine([string]$Content = "", [int]$Width = $script:BoxWidth) {
    $sb = [System.Text.StringBuilder]::new(512)
    Append-BoxLine -SB $sb -Content $Content -Width $Width
    [Console]::Write($sb.ToString())
}

function Write-BoxDivider([int]$Width = $script:BoxWidth) {
    $sb = [System.Text.StringBuilder]::new(256)
    Append-BoxDivider -SB $sb -Width $Width
    [Console]::Write($sb.ToString())
}

function Write-BoxBottom([int]$Width = $script:BoxWidth) {
    $sb = [System.Text.StringBuilder]::new(256)
    Append-BoxBottom -SB $sb -Width $Width
    [Console]::Write($sb.ToString())
}

function Show-SplashIntro {
    param([bool]$Animate = $true)
    Clear-Host
    [Console]::CursorVisible = $false

    if (-not $Animate) {
        Show-Banner -Phase 0
        return
    }

    $steps = @(
        "Initializing M.Getway Routing Engine...",
        "Scanning Physical Adapters & Active VPN...",
        "Loading domains.json Registry..."
    )
    $spinChars = @("█", "▓", "▒", "░", "▒", "▓")

    $phase = 0
    for ($s = 0; $s -lt $steps.Count; $s++) {
        for ($tick = 0; $tick -lt 6; $tick++) {
            $phase++
            $sb = [System.Text.StringBuilder]::new(4096)
            [void]$sb.Append("$($script:ESC)[H")
            Append-AnimatedBanner -SB $sb -Phase $phase

            for ($prev = 0; $prev -lt $s; $prev++) {
                [void]$sb.Append("    $($script:C.Emerald)[OK]$($script:C.Reset)  $($script:C.White)$($steps[$prev])$($script:C.Reset)$($script:ESC)[K`r`n")
            }
            $sp = $spinChars[$phase % $spinChars.Count]
            [void]$sb.Append("    $($script:C.Cyan)[$sp$sp]$($script:C.Reset)  $($script:C.Silver)$($steps[$s])$($script:C.Reset)$($script:ESC)[K`r`n")
            [void]$sb.Append("$($script:ESC)[J")
            [Console]::Write($sb.ToString())
            Start-Sleep -Milliseconds 38
        }
    }
    Start-Sleep -Milliseconds 120
}

function Show-ProgressBar {
    param(
        [int]$Current,
        [int]$Total,
        [string]$Label,
        [string]$RightInfo = "",
        [int]$FrameIndex = 0
    )
    $spinChars = @("■", "▓", "▒", "░", "▒", "▓")
    $spin = $spinChars[$FrameIndex % $spinChars.Count]
    $pct = if ($Total -gt 0) { [Math]::Min(100, [int](($Current / $Total) * 100)) } else { 0 }
    $barWidth = 38
    $filled = [int](($pct / 100) * $barWidth)
    $empty = $barWidth - $filled

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("`r  $($script:C.Cyan)$spin$($script:C.Reset)  ")
    for ($i = 0; $i -lt $filled; $i++) {
        $ratio = if ($barWidth -gt 1) { $i / ($barWidth - 1) } else { 0 }
        $r = [int](0 + 40 * $ratio)
        $g = [int](200 + 50 * $ratio)
        $b = [int](255 - 120 * $ratio)
        [void]$sb.Append((fg $r $g $b))
        [void]$sb.Append("█")
    }
    [void]$sb.Append($script:C.Muted)
    [void]$sb.Append(("░" * $empty))
    [void]$sb.Append($script:C.Reset)
    [void]$sb.Append(("  $($script:C.Bold)$($script:C.White){0,3}%$($script:C.Reset)  " -f $pct))

    $shortLabel = if ($Label.Length -gt 24) { $Label.Substring(0, 21) + "..." } else { $Label.PadRight(24) }
    [void]$sb.Append("$($script:C.Silver)$shortLabel$($script:C.Reset)")
    if ($RightInfo) {
        [void]$sb.Append("  $($script:C.Teal)$RightInfo$($script:C.Reset)")
    }
    [void]$sb.Append("$($script:ESC)[K")
    [Console]::Write($sb.ToString())
}

function Wait-KeyPress([string]$Message = "Press ESC or any key to go back...") {
    [Console]::WriteLine("")
    [Console]::Write("    $($script:C.Muted)» $Message$($script:C.Reset)")
    [Console]::CursorVisible = $false
    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }
    $null = [Console]::ReadKey($true)
}

function Read-EscapableLine {
    param(
        [string]$Prompt,
        [string]$SubHint = "ENTER Confirm  •  ESC Cancel & Go Back"
    )

    [Console]::WriteLine("    $($script:C.Muted)[$SubHint]$($script:C.Reset)")
    [Console]::Write("    $($script:C.Cyan)» $($script:C.White)$Prompt$($script:C.Reset)")
    [Console]::CursorVisible = $true

    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }

    $buf = [System.Text.StringBuilder]::new()
    while ($true) {
        $k = [Console]::ReadKey($true)
        if ($k.Key -eq "Escape") {
            [Console]::CursorVisible = $false
            [Console]::WriteLine("")
            return $null
        } elseif ($k.Key -eq "Enter") {
            [Console]::CursorVisible = $false
            [Console]::WriteLine("")
            return $buf.ToString()
        } elseif ($k.Key -eq "Backspace") {
            if ($buf.Length -gt 0) {
                [void]$buf.Remove($buf.Length - 1, 1)
                [Console]::Write("`b `b")
            }
        } elseif (-not [char]::IsControl($k.KeyChar)) {
            [void]$buf.Append($k.KeyChar)
            [Console]::Write("$($script:C.Teal)$($k.KeyChar)$($script:C.Reset)")
        }
    }
}

# ============================================================================
# REGION: JSON CONFIGURATION & DOMAIN MANAGEMENT
# ============================================================================
function Get-AppConfig {
    if (-not (Test-Path $script:ConfigFile)) {
        $default = [ordered]@{
            meta = [ordered]@{
                appName     = "M.Getway"
                version     = $script:AppVersion
                description = "Iranian Split-Tunnel Domain Registry for M.Getway"
                lastUpdated = (Get-Date).ToUniversalTime().ToString("o")
            }
            settings = [ordered]@{
                updateUrl        = ""
                preferredAdapter = "Auto"
                fallbackDns      = @("178.22.122.100", "185.51.200.2", "1.1.1.1", "8.8.8.8")
                parallelThreads  = 24
                routeMetric      = 1
                enableAnimations = $true
            }
            customDomains = @()
            categories    = @()
        }
        Save-AppConfig $default
        return ($default | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
    }

    $raw = Get-Content -Path $script:ConfigFile -Raw -Encoding UTF8
    $cfg = $raw | ConvertFrom-Json

    if ($null -eq $cfg.customDomains) { $cfg | Add-Member -NotePropertyName customDomains -NotePropertyValue @() -Force }
    if ($null -eq $cfg.categories) { $cfg | Add-Member -NotePropertyName categories -NotePropertyValue @() -Force }
    if ($null -eq $cfg.settings) {
        $cfg | Add-Member -NotePropertyName settings -NotePropertyValue ([PSCustomObject]@{
            updateUrl        = ""
            preferredAdapter = "Auto"
            fallbackDns      = @("178.22.122.100", "185.51.200.2", "1.1.1.1", "8.8.8.8")
            parallelThreads  = 24
            routeMetric      = 1
            enableAnimations = $true
        }) -Force
    }
    return $cfg
}

function Save-AppConfig($Config) {
    if ($Config.meta) {
        $Config.meta.lastUpdated = (Get-Date).ToUniversalTime().ToString("o")
    }
    $json = $Config | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($script:ConfigFile, $json, [System.Text.UTF8Encoding]::new($false))
}

function Format-CleanDomain([string]$InputDomain) {
    if ([string]::IsNullOrWhiteSpace($InputDomain)) { return $null }
    $d = $InputDomain.Trim().ToLower()
    $d = $d -replace '^https?://', ''
    $d = $d -replace '/.*$', ''
    $d = $d -replace ':\d+$', ''
    $d = $d.Trim('.')

    if (-not $d) { return $null }
    if ($d -eq 'localhost') { return $null }
    if ($d -match '^\d{1,3}(\.\d{1,3}){3}$') { return $null }
    if ($d -match '^[0-9.*]+$') { return $null }
    if ($d -notmatch '^[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)+$') { return $null }
    return $d
}

function Get-ActiveDomains($Config) {
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($cat in $Config.categories) {
        if ($cat.enabled -ne $false) {
            foreach ($d in $cat.domains) {
                $clean = Format-CleanDomain $d
                if ($clean) { [void]$set.Add($clean) }
            }
        }
    }
    foreach ($d in $Config.customDomains) {
        $clean = Format-CleanDomain $d
        if ($clean) { [void]$set.Add($clean) }
    }
    return @($set | Sort-Object)
}

function Get-SavedState {
    if (-not (Test-Path $script:StateFile)) { return $null }
    try {
        return (Get-Content -Path $script:StateFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Save-RouteState($StateObj) {
    if (-not (Test-Path $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $json = $StateObj | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($script:StateFile, $json, [System.Text.UTF8Encoding]::new($false))
}

# ============================================================================
# REGION: SMART NETWORK & VPN DETECTION
# ============================================================================
$script:VirtualAdapterPattern = '(?i)(vpn|tap|tun|wintun|wireguard|openvpn|cisco|anyconnect|fortinet|l2tp|pptp|sstp|ikev2|ppp|ras|nord|express|proton|clash|sing-box|v2ray|nekoray|tailscale|zerotier|hyper-v|vethernet|vmware|virtualbox|loopback|wsl|docker|radmin|hamachi|outline|warp|cloudflare|kerio|softether)'

function Get-NetworkSummary($Config) {
    $allConfigs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object {
        $_.IPv4DefaultGateway -and $_.NetAdapter -and $_.NetAdapter.Status -eq "Up"
    })

    $adaptersMap = @{}
    foreach ($a in (Get-NetAdapter -ErrorAction SilentlyContinue)) {
        $adaptersMap[$a.ifIndex] = $a
    }

    $physicalList = @()
    $vpnList = @()

    foreach ($cfg in $allConfigs) {
        $nic = $adaptersMap[$cfg.InterfaceIndex]
        $desc = if ($nic) { "$($cfg.InterfaceAlias) $($nic.InterfaceDescription)" } else { "$($cfg.InterfaceAlias)" }
        $isHardware = if ($nic) { [bool]$nic.HardwareInterface } else { $false }
        $isVirtualName = ($desc -match $script:VirtualAdapterPattern)

        $dnsServers = @()
        try {
            $dnsObj = Get-DnsClientServerAddress -InterfaceIndex $cfg.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            if ($dnsObj -and $dnsObj.ServerAddresses) {
                $dnsServers = @($dnsObj.ServerAddresses | Where-Object { $_ -and $_ -notmatch '^127\.' })
            }
        } catch {}

        $item = [PSCustomObject]@{
            Index       = $cfg.InterfaceIndex
            Alias       = $cfg.InterfaceAlias
            Description = if ($nic) { $nic.InterfaceDescription } else { $cfg.InterfaceAlias }
            Gateway     = $cfg.IPv4DefaultGateway.NextHop
            IPv4        = ($cfg.IPv4Address | Select-Object -First 1).IPAddress
            DNS         = $dnsServers
            IsHardware  = $isHardware
        }

        if ($isVirtualName -or (-not $isHardware)) {
            $vpnList += $item
        } else {
            $physicalList += $item
        }
    }

    $vpnConnections = @(Get-VpnConnection -ErrorAction SilentlyContinue | Where-Object { $_.ConnectionStatus -eq "Connected" })

    $selected = $null
    $pref = if ($Config -and $Config.settings.preferredAdapter) { $Config.settings.preferredAdapter } else { "Auto" }

    if ($pref -ne "Auto") {
        $selected = $physicalList | Where-Object { $_.Alias -eq $pref } | Select-Object -First 1
    }
    if (-not $selected -and $physicalList.Count -gt 0) {
        $selected = $physicalList | Select-Object -First 1
    }
    if (-not $selected -and $allConfigs.Count -gt 0) {
        $c0 = $allConfigs[0]
        $selected = [PSCustomObject]@{
            Index       = $c0.InterfaceIndex
            Alias       = $c0.InterfaceAlias
            Description = $c0.InterfaceAlias
            Gateway     = $c0.IPv4DefaultGateway.NextHop
            IPv4        = ($c0.IPv4Address | Select-Object -First 1).IPAddress
            DNS         = @()
            IsHardware  = $false
        }
    }

    $vpnActive = ($vpnList.Count -gt 0) -or ($vpnConnections.Count -gt 0)
    $vpnName = if ($vpnConnections.Count -gt 0) {
        $vpnConnections[0].Name
    } elseif ($vpnList.Count -gt 0) {
        $vpnList[0].Alias
    } else {
        "None"
    }

    return [PSCustomObject]@{
        Physical    = $selected
        AllPhysical = $physicalList
        VpnActive   = $vpnActive
        VpnName     = $vpnName
        VpnAdapters = $vpnList
    }
}

# ============================================================================
# REGION: PARALLEL DNS & SPLIT-TUNNEL ROUTING ENGINE
# ============================================================================
function Invoke-ApplySplitTunnel {
    param($Config, [switch]$QuietWait)

    $netInfo = Get-NetworkSummary $Config
    if (-not $netInfo.Physical) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] No active physical network gateway found!$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $net = $netInfo.Physical
    $domains = Get-ActiveDomains $Config

    if ($domains.Count -eq 0) {
        [Console]::WriteLine("    $($script:C.Amber)[WARN] No enabled domains found in domains.json.$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $dnsServers = @()
    if ($net.DNS) { $dnsServers += $net.DNS }
    if ($Config.settings.fallbackDns) { $dnsServers += $Config.settings.fallbackDns }
    $dnsServers = @($dnsServers | Where-Object { $_ } | Select-Object -Unique)

    $threads = if ($Config.settings.parallelThreads -gt 0) { [int]$Config.settings.parallelThreads } else { 24 }
    $metric = if ($Config.settings.routeMetric -gt 0) { [int]$Config.settings.routeMetric } else { 1 }

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)APPLYING SPLIT-TUNNEL ROUTES$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Adapter  :$($script:C.Reset)  $($script:C.White)$($net.Alias)$($script:C.Reset)  $($script:C.Muted)($($net.Gateway))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Domains  :$($script:C.Reset)  $($script:C.Teal)$($domains.Count)$($script:C.Reset) active   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)Threads:$($script:C.Reset) $($script:C.Cyan)$threads$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)DNS:$($script:C.Reset) $($script:C.Muted)$($dnsServers[0])$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom
    [Console]::WriteLine("")

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    [Console]::CursorVisible = $false

    $pool = [RunspaceFactory]::CreateRunspacePool(1, $threads)
    $pool.Open()

    $workerScript = {
        param($DomainName, $DnsList)

        function Test-IsPrivateIPv4([string]$ipStr) {
            try {
                $addr = [System.Net.IPAddress]::Parse($ipStr)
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
                    $b[0] -ge 224
                )
            } catch { return $true }
        }

        $found = @()
        foreach ($srv in $DnsList) {
            if (-not $srv) { continue }
            try {
                $res = Resolve-DnsName -Name $DomainName -Type A -Server $srv -DnsOnly -QuickTimeout -ErrorAction Stop
                $ips = @($res | Where-Object { $_.Type -eq "A" -and $_.IPAddress } | ForEach-Object { $_.IPAddress })
                $pub = @($ips | Where-Object { -not (Test-IsPrivateIPv4 $_) } | Select-Object -Unique)
                if ($pub.Count -gt 0) {
                    $found = $pub
                    break
                }
            } catch {}
        }

        if ($found.Count -eq 0) {
            try {
                $addrs = [System.Net.Dns]::GetHostAddresses($DomainName)
                $found = @(
                    $addrs |
                    Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                    ForEach-Object { $_.IPAddressToString } |
                    Where-Object { -not (Test-IsPrivateIPv4 $_) } |
                    Select-Object -Unique
                )
            } catch {}
        }

        return [PSCustomObject]@{
            Domain = $DomainName
            IPs    = $found
        }
    }

    $jobs = [System.Collections.ArrayList]::new()
    foreach ($d in $domains) {
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript($workerScript).AddArgument($d).AddArgument($dnsServers)
        $handle = $ps.BeginInvoke()
        [void]$jobs.Add([PSCustomObject]@{
            Domain = $d
            PS     = $ps
            Handle = $handle
            Done   = $false
        })
    }

    $ipToDomains = @{}
    $resolvedDomains = 0
    $failedDomains = 0
    $completed = 0
    $frame = 0
    $lastDomain = "Starting..."

    while ($completed -lt $jobs.Count) {
        $anyCompleted = $false
        foreach ($job in $jobs) {
            if (-not $job.Done -and $job.Handle.IsCompleted) {
                $job.Done = $true
                $completed++
                $anyCompleted = $true
                $lastDomain = $job.Domain
                try {
                    $res = $job.PS.EndInvoke($job.Handle)
                    if ($res -and $res.IPs -and $res.IPs.Count -gt 0) {
                        $resolvedDomains++
                        foreach ($ip in $res.IPs) {
                            if (-not $ipToDomains.ContainsKey($ip)) {
                                $ipToDomains[$ip] = [System.Collections.ArrayList]::new()
                            }
                            if (-not $ipToDomains[$ip].Contains($job.Domain)) {
                                [void]$ipToDomains[$ip].Add($job.Domain)
                            }
                        }
                    } else {
                        $failedDomains++
                    }
                } catch {
                    $failedDomains++
                } finally {
                    $job.PS.Dispose()
                }
            }
        }
        $frame++
        Show-ProgressBar -Current $completed -Total $jobs.Count -Label $lastDomain -RightInfo "$($ipToDomains.Count) IPs" -FrameIndex $frame
        if (-not $anyCompleted) { Start-Sleep -Milliseconds 35 }
    }

    $pool.Close()
    $pool.Dispose()
    [Console]::WriteLine("")

    $existingRoutes = [System.Collections.Generic.HashSet[string]]::new()
    try {
        $activeRoutes = Get-NetRoute -AddressFamily IPv4 -InterfaceIndex $net.Index -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
            Where-Object { $_.NextHop -eq $net.Gateway }
        foreach ($r in $activeRoutes) {
            [void]$existingRoutes.Add($r.DestinationPrefix)
        }
    } catch {}

    $prevState = Get-SavedState
    $managedMap = @{}
    if ($prevState -and $prevState.InterfaceIndex -eq $net.Index -and $prevState.Gateway -eq $net.Gateway) {
        foreach ($r in $prevState.AddedRoutes) {
            $managedMap[$r.IP] = $r
        }
    }

    $ipList = @($ipToDomains.Keys | Sort-Object)
    $newlyAdded = 0
    $alreadyExisted = 0
    $routeErrors = 0
    $idx = 0

    foreach ($ip in $ipList) {
        $idx++
        $prefix = "$ip/32"
        $domStr = ($ipToDomains[$ip] -join ", ")

        if ($existingRoutes.Contains($prefix)) {
            $alreadyExisted++
            if (-not $managedMap.ContainsKey($ip)) {
                $managedMap[$ip] = [PSCustomObject]@{ IP = $ip; Prefix = $prefix; Domains = $domStr }
            }
        } else {
            try {
                New-NetRoute `
                    -DestinationPrefix $prefix `
                    -InterfaceIndex $net.Index `
                    -NextHop $net.Gateway `
                    -RouteMetric $metric `
                    -PolicyStore ActiveStore `
                    -ErrorAction Stop | Out-Null
                $newlyAdded++
                $managedMap[$ip] = [PSCustomObject]@{ IP = $ip; Prefix = $prefix; Domains = $domStr }
            } catch {
                $routeErrors++
            }
        }

        if ($idx % 5 -eq 0 -or $idx -eq $ipList.Count) {
            $frame++
            Show-ProgressBar -Current $idx -Total $ipList.Count -Label "Applying route $ip" -RightInfo "+$newlyAdded new" -FrameIndex $frame
        }
    }

    $sw.Stop()
    [Console]::WriteLine("")
    [Console]::WriteLine("")

    $managedArray = @($managedMap.Values | Sort-Object IP)
    $newState = [ordered]@{
        App            = "M.Getway"
        Version        = $script:AppVersion
        InterfaceIndex = $net.Index
        InterfaceAlias = $net.Alias
        Gateway        = $net.Gateway
        AddedRoutes    = $managedArray
        Updated        = (Get-Date).ToString("o")
    }
    Save-RouteState $newState
    try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] SPLIT-TUNNEL APPLIED SUCCESSFULLY$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Resolved Domains  :$($script:C.Reset)  $($script:C.Emerald)$resolvedDomains$($script:C.Reset) / $($domains.Count)   $($script:C.Muted)(Unresolved: $failedDomains)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Unique Public IPs :$($script:C.Reset)  $($script:C.Cyan)$($ipList.Count)$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Emerald)+$newlyAdded new$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)$alreadyExisted existing$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Total Managed     :$($script:C.Reset)  $($script:C.Teal)$($managedArray.Count) direct routes$($script:C.Reset) via $($script:C.White)$($net.Gateway)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Elapsed Time      :$($script:C.Reset)  $($script:C.Amber)$([Math]::Round($sw.Elapsed.TotalSeconds, 2))s$($script:C.Reset)   $($script:C.Muted)(Errors: $routeErrors)$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom

    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-RemoveSplitTunnel {
    param([switch]$QuietWait)

    $state = Get-SavedState
    if (-not $state -or -not $state.AddedRoutes -or $state.AddedRoutes.Count -eq 0) {
        [Console]::WriteLine("    $($script:C.Amber)[INFO] No managed M.Getway routes found to remove.$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $routes = @($state.AddedRoutes)
    $total = $routes.Count
    $removed = 0
    $idx = 0
    $frame = 0

    [Console]::WriteLine("    $($script:C.Cyan)Removing $total managed routes from $($state.InterfaceAlias) ($($state.Gateway))...$($script:C.Reset)")
    [Console]::WriteLine("")

    foreach ($r in $routes) {
        $idx++
        try {
            $matches = Get-NetRoute -DestinationPrefix $r.Prefix -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
                Where-Object { $_.InterfaceIndex -eq $state.InterfaceIndex -and $_.NextHop -eq $state.Gateway }
            if ($matches) {
                $matches | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
                $removed++
            }
        } catch {}

        if ($idx % 4 -eq 0 -or $idx -eq $total) {
            $frame++
            Show-ProgressBar -Current $idx -Total $total -Label "Removing $($r.Prefix)" -RightInfo "$removed cleared" -FrameIndex $frame
        }
    }

    if (Test-Path $script:StateFile) {
        Remove-Item -Path $script:StateFile -Force -ErrorAction SilentlyContinue
    }
    try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}

    [Console]::WriteLine("")
    [Console]::WriteLine("")
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] CLEANUP COMPLETE$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Removed Routes :$($script:C.Reset)  $($script:C.Emerald)$removed$($script:C.Reset) / $total managed routes cleared."
    Write-BoxLine "$($script:C.Silver)State File     :$($script:C.Reset)  $($script:C.Muted)Reset cleanly.$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom

    if (-not $QuietWait) { Wait-KeyPress }
}

function Show-RouteStatus {
    param([switch]$QuietWait)

    $state = Get-SavedState
    if (-not $state -or -not $state.AddedRoutes) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Amber)SPLIT-TUNNEL STATUS$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)No active M.Getway split-tunnel configuration found.$($script:C.Reset)"
        Write-BoxLine "$($script:C.Muted)Select [1] Apply / Refresh Split-Tunnel from the main menu to activate.$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $routes = @($state.AddedRoutes)
    $updatedStr = try { ([DateTime]::Parse($state.Updated)).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss") } catch { $state.Updated }

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)ACTIVE SPLIT-TUNNEL STATUS$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Adapter        :$($script:C.Reset)  $($script:C.White)$($state.InterfaceAlias)$($script:C.Reset)   $($script:C.Muted)(Index: $($state.InterfaceIndex))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Direct Gateway :$($script:C.Reset)  $($script:C.Emerald)$($state.Gateway)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Managed Routes :$($script:C.Reset)  $($script:C.Teal)$($routes.Count)$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)Last Updated:$($script:C.Reset) $($script:C.White)$updatedStr$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxDivider
    Write-BoxLine "$($script:C.Bold)$($script:C.Cyan)$('IP / PREFIX'.PadRight(22))$('MATCHED DOMAINS')$($script:C.Reset)"

    $previewCount = [Math]::Min($routes.Count, 16)
    for ($i = 0; $i -lt $previewCount; $i++) {
        $r = $routes[$i]
        $dom = if ($r.Domains) { $r.Domains } else { "-" }
        if ($dom.Length -gt 54) { $dom = $dom.Substring(0, 51) + "..." }
        Write-BoxLine "$($script:C.White)$($r.Prefix.PadRight(22))$($script:C.Silver)$dom$($script:C.Reset)"
    }
    if ($routes.Count -gt $previewCount) {
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Muted)... and $($routes.Count - $previewCount) more active routes.$($script:C.Reset)"
    }
    Write-BoxBottom

    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-TestDomainRouting {
    param($Config, [string]$TargetDomain = "", [switch]$QuietWait)

    if (-not $TargetDomain) {
        $TargetDomain = Read-EscapableLine -Prompt "Domain to test (e.g. digikala.com): "
        if ($null -eq $TargetDomain -or [string]::IsNullOrWhiteSpace($TargetDomain)) { return }
    }

    $clean = Format-CleanDomain $TargetDomain
    if (-not $clean) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Invalid domain name.$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $netInfo = Get-NetworkSummary $Config
    [Console]::WriteLine("")
    [Console]::WriteLine("    $($script:C.Cyan)Resolving and inspecting Windows routing table for $($script:C.White)$clean$($script:C.Cyan)...$($script:C.Reset)")

    $ips = @()
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses($clean)
        $ips = @($addrs | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | ForEach-Object { $_.IPAddressToString } | Select-Object -Unique)
    } catch {}

    if ($ips.Count -eq 0) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Could not resolve IPv4 address for $clean.$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    [Console]::WriteLine("")
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)ROUTING VERIFICATION: $clean$($script:C.Reset)"
    Write-BoxLine ""
    foreach ($ip in $ips) {
        $route = $null
        try {
            $route = Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue | Select-Object -Last 1
        } catch {}

        if ($route) {
            $isDirect = ($netInfo.Physical -and $route.InterfaceIndex -eq $netInfo.Physical.Index)
            $badge = if ($isDirect) {
                "$($script:C.Bold)$($script:C.Emerald)■ DIRECT (BYPASSES VPN)$($script:C.Reset)"
            } else {
                "$($script:C.Bold)$($script:C.Magenta)■ VIA VPN / OTHER$($script:C.Reset)"
            }
            Write-BoxLine "$($script:C.White)$($ip.PadRight(18))$($script:C.Reset)  »  $badge"
            Write-BoxLine "$($script:C.Muted)   Prefix: $($route.DestinationPrefix)   •   NextHop: $($route.NextHop)   •   IfIndex: $($route.InterfaceIndex)$($script:C.Reset)"
        } else {
            Write-BoxLine "$($script:C.White)$($ip.PadRight(18))$($script:C.Reset)  »  $($script:C.Amber)Unable to inspect route$($script:C.Reset)"
        }
    }
    Write-BoxLine ""
    Write-BoxBottom

    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-QuickHealthCheck {
    param($Config)

    $netInfo = Get-NetworkSummary $Config
    [Console]::WriteLine("    $($script:C.Cyan)Running Split-Tunnel Health Check (Public IP & Key Services)...$($script:C.Reset)")
    [Console]::WriteLine("")

    $extIp = "Unavailable"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $extIp = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 5 -ErrorAction Stop).Trim()
    } catch {}

    $probeSites = @(
        @{ Domain = "digikala.com"; Expected = "DIRECT" }
        @{ Domain = "bmi.ir";       Expected = "DIRECT" }
        @{ Domain = "shaparak.ir";  Expected = "DIRECT" }
        @{ Domain = "snapp.ir";     Expected = "DIRECT" }
        @{ Domain = "aparat.com";   Expected = "DIRECT" }
        @{ Domain = "google.com";   Expected = "VPN" }
    )

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)SPLIT-TUNNEL HEALTH CHECK$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Default Public IP  :$($script:C.Reset)  $($script:C.White)$extIp$($script:C.Reset)   $($script:C.Muted)(via default/VPN route)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Physical Gateway   :$($script:C.Reset)  $($script:C.Teal)$(if ($netInfo.Physical) { "$($netInfo.Physical.Alias) ($($netInfo.Physical.Gateway))" } else { 'None' })$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxDivider
    Write-BoxLine "$($script:C.Bold)$($script:C.Cyan)$('DOMAIN'.PadRight(20))$('RESOLVED IP'.PadRight(19))$('ROUTING STATUS')$($script:C.Reset)"

    foreach ($p in $probeSites) {
        $dom = $p.Domain
        $ip = "-"
        $statusTxt = "$($script:C.Amber)UNRESOLVED$($script:C.Reset)"
        try {
            $addr = [System.Net.Dns]::GetHostAddresses($dom) |
                Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                Select-Object -First 1
            if ($addr) {
                $ip = $addr.IPAddressToString
                $route = Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue | Select-Object -Last 1
                if ($route) {
                    $isDirect = ($netInfo.Physical -and $route.InterfaceIndex -eq $netInfo.Physical.Index)
                    if ($isDirect) {
                        $statusTxt = "$($script:C.Bold)$($script:C.Emerald)■ DIRECT (BYPASSES VPN)$($script:C.Reset)"
                    } else {
                        $statusTxt = "$($script:C.Bold)$($script:C.Magenta)■ VIA VPN$($script:C.Reset)"
                    }
                }
            }
        } catch {}

        Write-BoxLine "$($script:C.White)$($dom.PadRight(20))$($script:C.Silver)$($ip.PadRight(19))$statusTxt"
    }

    Write-BoxLine ""
    Write-BoxBottom
    Wait-KeyPress
}

function Show-DiagnosticsMenu($Config) {
    while ($true) {
        $items = @(
            @{ Id = "HEALTH"; Key = "[1]"; Shortcut = "1"; Label = "Quick Split-Tunnel Health Check"; Hint = "IP + 6 Key Sites" }
            @{ Id = "DOMAIN"; Key = "[2]"; Shortcut = "2"; Label = "Test Any Specific Domain";        Hint = "Inspect route & hop" }
            @{ Id = "FLUSH";  Key = "[3]"; Shortcut = "3"; Label = "Flush Windows DNS Cache";         Hint = "Clear stale DNS" }
            @{ Id = "BACK";   Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";               Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "DIAGNOSTICS & BYPASS VERIFICATION" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }

        Clear-Host
        Show-Banner

        switch ($choice) {
            "HEALTH" { Invoke-QuickHealthCheck -Config $Config }
            "DOMAIN" { Invoke-TestDomainRouting -Config $Config }
            "FLUSH"  {
                try {
                    Clear-DnsClientCache -ErrorAction Stop
                    [Console]::WriteLine("    $($script:C.Emerald)[OK] Windows DNS resolver cache flushed successfully!$($script:C.Reset)")
                } catch {
                    [Console]::WriteLine("    $($script:C.Coral)[ERR] Failed to flush DNS cache: $($_.Exception.Message)$($script:C.Reset)")
                }
                Wait-KeyPress
            }
        }
    }
}

function Test-AutoSyncTask {
    try {
        $t = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
        return ($null -ne $t)
    } catch { return $false }
}

function Toggle-AutoSyncTask {
    if (Test-AutoSyncTask) {
        try {
            Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop
            [Console]::WriteLine("    $($script:C.Amber)[OK] Auto-Apply Scheduled Task removed.$($script:C.Reset)")
        } catch {
            [Console]::WriteLine("    $($script:C.Coral)[ERR] Could not remove task: $($_.Exception.Message)$($script:C.Reset)")
        }
        Wait-KeyPress
        return
    }

    try {
        $scriptPath = Join-Path $script:BaseDir "M.Getway.ps1"
        $action = New-ScheduledTaskAction `
            -Execute "powershell.exe" `
            -Argument "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Action Apply"

        $trigLogon = New-ScheduledTaskTrigger -AtLogOn

        $cimTriggerClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
        $trigVpn = New-CimInstance -CimClass $cimTriggerClass -ClientOnly
        $trigVpn.Enabled = $true
        $trigVpn.Subscription = "<QueryList><Query Id='0' Path='Application'><Select Path='Application'>*[System[Provider[@Name='RasClient'] and EventID=20225]]</Select></Query></QueryList>"

        $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

        Register-ScheduledTask `
            -TaskName $script:TaskName `
            -Action $action `
            -Trigger @($trigLogon, $trigVpn) `
            -Principal $principal `
            -Settings $settings `
            -Description "Automatically applies M.Getway Iranian split-tunnel routes on VPN connect and Windows logon." `
            -Force | Out-Null

        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] AUTO-APPLY ON VPN CONNECT ENABLED$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)Task Name :$($script:C.Reset)  $($script:C.White)$($script:TaskName)$($script:C.Reset)"
        Write-BoxLine "$($script:C.Silver)Triggers  :$($script:C.Reset)  $($script:C.Teal)VPN Connect (RasClient 20225)  +  Windows Logon$($script:C.Reset)"
        Write-BoxLine "$($script:C.Silver)Mode      :$($script:C.Reset)  $($script:C.Muted)Silent background execution with Administrator privileges$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
    } catch {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Failed to register Scheduled Task: $($_.Exception.Message)$($script:C.Reset)")
    }
    Wait-KeyPress
}

# ============================================================================
# REGION: DOMAIN MANAGER & REMOTE JSON UPDATER
# ============================================================================
function Invoke-AddDomains {
    param($Config, [string]$InputText = "", [switch]$QuietWait)

    if (-not $InputText) {
        [Console]::WriteLine("    $($script:C.Silver)Enter one or more domains separated by space or comma:$($script:C.Reset)")
        $InputText = Read-EscapableLine -Prompt "Domain(s): "
        if ($null -eq $InputText -or [string]::IsNullOrWhiteSpace($InputText)) { return }
    }

    $rawItems = $InputText -split '[\s,;]+'
    $existing = Get-ActiveDomains $Config
    $existingSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $existing) { [void]$existingSet.Add($e) }

    $customList = [System.Collections.ArrayList]::new()
    foreach ($c in $Config.customDomains) { [void]$customList.Add($c) }

    $added = @()
    $skipped = @()

    foreach ($raw in $rawItems) {
        $clean = Format-CleanDomain $raw
        if (-not $clean) { continue }
        if ($existingSet.Contains($clean)) {
            $skipped += $clean
        } else {
            [void]$customList.Add($clean)
            [void]$existingSet.Add($clean)
            $added += $clean
        }
    }

    $Config.customDomains = @($customList | Sort-Object -Unique)
    Save-AppConfig $Config

    [Console]::WriteLine("")
    if ($added.Count -gt 0) {
        [Console]::WriteLine("    $($script:C.Emerald)[OK] Added $($added.Count) domain(s) to domains.json:$($script:C.Reset) $($script:C.White)$($added -join ', ')$($script:C.Reset)")

        # Instant route apply for newly added domains if split-tunnel is active
        $curState = Get-SavedState
        if ($curState -and $curState.InterfaceIndex -and $curState.Gateway) {
            $instantAdded = 0
            $managedList = [System.Collections.ArrayList]::new()
            foreach ($r in $curState.AddedRoutes) { [void]$managedList.Add($r) }
            $metric = if ($Config.settings.routeMetric -gt 0) { [int]$Config.settings.routeMetric } else { 1 }

            foreach ($newDom in $added) {
                try {
                    $addrs = [System.Net.Dns]::GetHostAddresses($newDom) |
                        Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
                        ForEach-Object { $_.IPAddressToString } | Select-Object -Unique
                    foreach ($ip in $addrs) {
                        $pfx = "$ip/32"
                        $exists = Get-NetRoute -DestinationPrefix $pfx -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
                            Where-Object { $_.InterfaceIndex -eq $curState.InterfaceIndex -and $_.NextHop -eq $curState.Gateway }
                        if (-not $exists) {
                            New-NetRoute -DestinationPrefix $pfx -InterfaceIndex $curState.InterfaceIndex -NextHop $curState.Gateway -RouteMetric $metric -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Out-Null
                            [void]$managedList.Add([PSCustomObject]@{ IP = $ip; Prefix = $pfx; Domains = $newDom })
                            $instantAdded++
                        }
                    }
                } catch {}
            }
            if ($instantAdded -gt 0) {
                $curState.AddedRoutes = @($managedList | Sort-Object Prefix -Unique)
                $curState.Updated = (Get-Date).ToString("o")
                Save-RouteState $curState
                try { Clear-DnsClientCache -ErrorAction SilentlyContinue } catch {}
                [Console]::WriteLine("    $($script:C.Teal)[LIVE] Instantly applied $instantAdded direct route(s) + flushed DNS cache!$($script:C.Reset)")
            }
        }
    }
    if ($skipped.Count -gt 0) {
        [Console]::WriteLine("    $($script:C.Amber)[INFO] Already in list:$($script:C.Reset) $($script:C.Muted)$($skipped -join ', ')$($script:C.Reset)")
    }
    if ($added.Count -eq 0 -and $skipped.Count -eq 0) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] No valid domains detected.$($script:C.Reset)")
    }

    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-UpdateFromJson {
    param($Config, [string]$SourceUrl = "", [switch]$QuietWait)

    $target = if ($SourceUrl) { $SourceUrl } elseif ($Config.settings.updateUrl) { $Config.settings.updateUrl } else { "" }

    if (-not $target) {
        [Console]::WriteLine("    $($script:C.Silver)Enter a Remote JSON URL (https://...) OR local .json/.txt file path:$($script:C.Reset)")
        $rawTarget = Read-EscapableLine -Prompt "URL or Path: "
        if ($null -eq $rawTarget) { return }
        $target = $rawTarget.Trim().Trim('"')
    }

    if (-not $target) { return }

    [Console]::WriteLine("")
    [Console]::WriteLine("    $($script:C.Cyan)Fetching domain list from $($script:C.White)$target$($script:C.Cyan)...$($script:C.Reset)")

    $rawContent = $null
    try {
        if ($target -match '^https?://') {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $resp = Invoke-WebRequest -Uri $target -UseBasicParsing -TimeoutSec 20
            $rawContent = $resp.Content
            $Config.settings.updateUrl = $target
        } elseif (Test-Path $target) {
            $rawContent = Get-Content -Path $target -Raw -Encoding UTF8
        } else {
            throw "Source path or URL not found."
        }
    } catch {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Failed to load source: $($_.Exception.Message)$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $beforeCount = (Get-ActiveDomains $Config).Count
    $merged = 0

    try {
        $parsed = $rawContent | ConvertFrom-Json -ErrorAction Stop
        if ($parsed.categories) {
            $Config.categories = $parsed.categories
            $merged = 1
        } elseif ($parsed.domains) {
            $custom = @($Config.customDomains) + @($parsed.domains | ForEach-Object { Format-CleanDomain $_ } | Where-Object { $_ })
            $Config.customDomains = @($custom | Sort-Object -Unique)
            $merged = 1
        } elseif ($parsed -is [System.Array]) {
            $custom = @($Config.customDomains) + @($parsed | ForEach-Object { Format-CleanDomain $_ } | Where-Object { $_ })
            $Config.customDomains = @($custom | Sort-Object -Unique)
            $merged = 1
        }
    } catch {
        $tokens = $rawContent -split '[\s;\r\n,]+'
        $valid = @($tokens | ForEach-Object { Format-CleanDomain $_ } | Where-Object { $_ } | Select-Object -Unique)
        if ($valid.Count -gt 0) {
            $Config.customDomains = @((@($Config.customDomains) + $valid) | Sort-Object -Unique)
            $merged = 1
        }
    }

    if ($merged) {
        Save-AppConfig $Config
        $afterCount = (Get-ActiveDomains $Config).Count
        $diff = $afterCount - $beforeCount
        [Console]::WriteLine("    $($script:C.Emerald)[OK] domains.json updated! Total active domains: $afterCount (delta: $diff)$($script:C.Reset)")
    } else {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Unsupported format in source file.$($script:C.Reset)")
    }

    if (-not $QuietWait) { Wait-KeyPress }
}

# ============================================================================
# REGION: CONTINUOUSLY ANIMATED ZERO-FLICKER TUI ENGINE
# ============================================================================
function Append-DashboardCard {
    param(
        [System.Text.StringBuilder]$SB,
        [hashtable]$Snap,
        [int]$Phase
    )

    $pulseOn = (($Phase / 5) % 2) -eq 0
    $vpnDot = if ($Snap.VpnActive) {
        if ($pulseOn) { "$($script:C.Magenta)■$($script:C.Reset)" } else { "$($script:C.Purple)■$($script:C.Reset)" }
    } else {
        "$($script:C.Muted)■$($script:C.Reset)"
    }
    $tunDot = if ($Snap.RouteCount -gt 0) {
        if ($pulseOn) { "$($script:C.Emerald)■$($script:C.Reset)" } else { "$($script:C.Teal)■$($script:C.Reset)" }
    } else {
        "$($script:C.Amber)■$($script:C.Reset)"
    }

    $adapterTxt = if ($Snap.AdapterAlias) {
        "$($script:C.White)$($Snap.AdapterAlias)$($script:C.Reset)  $($script:C.Muted)($($Snap.Gateway))$($script:C.Reset)"
    } else {
        "$($script:C.Coral)Not Detected$($script:C.Reset)"
    }

    $vpnTxt = if ($Snap.VpnActive) {
        "$vpnDot $($script:C.Bold)$($script:C.Magenta)ACTIVE$($script:C.Reset)  $($script:C.Muted)($($Snap.VpnName))$($script:C.Reset)"
    } else {
        "$vpnDot $($script:C.Muted)Not Detected$($script:C.Reset)"
    }

    $tunnelTxt = if ($Snap.RouteCount -gt 0) {
        "$tunDot $($script:C.Bold)$($script:C.Emerald)PROTECTED$($script:C.Reset)  $($script:C.Teal)($($Snap.RouteCount) direct routes)$($script:C.Reset)"
    } else {
        "$tunDot $($script:C.Amber)INACTIVE$($script:C.Reset)  $($script:C.Muted)(No routes applied)$($script:C.Reset)"
    }

    Append-BoxTop -SB $SB -Title "$($script:C.Bold)$($script:C.Teal)LIVE SYSTEM DASHBOARD$($script:C.Reset)"
    Append-BoxLine -SB $SB -Content ""
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Physical Gateway  :$($script:C.Reset)   $adapterTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)VPN Connection    :$($script:C.Reset)   $vpnTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Split-Tunnel      :$($script:C.Reset)   $tunnelTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Domain Registry   :$($script:C.Reset)   $($script:C.Cyan)$($Snap.DomainCount) domains$($script:C.Reset)  $($script:C.Muted)($($Snap.EnabledCats)/$($Snap.TotalCats) categories + $($Snap.CustomCount) custom)$($script:C.Reset)"
    Append-BoxLine -SB $SB -Content ""
    Append-BoxBottom -SB $SB
    [void]$SB.Append("$($script:ESC)[K`r`n")
}

function Get-DashboardSnapshot($Config) {
    $netInfo = Get-NetworkSummary $Config
    $state = Get-SavedState
    $activeDomains = Get-ActiveDomains $Config
    return @{
        AdapterAlias = if ($netInfo.Physical) { $netInfo.Physical.Alias } else { $null }
        Gateway      = if ($netInfo.Physical) { $netInfo.Physical.Gateway } else { $null }
        VpnActive    = [bool]$netInfo.VpnActive
        VpnName      = $netInfo.VpnName
        RouteCount   = if ($state -and $state.AddedRoutes) { @($state.AddedRoutes).Count } else { 0 }
        DomainCount  = $activeDomains.Count
        EnabledCats  = @($Config.categories | Where-Object { $_.enabled -ne $false }).Count
        TotalCats    = @($Config.categories).Count
        CustomCount  = @($Config.customDomains).Count
    }
}

function Read-AnimatedMenu {
    param(
        [string]$HeaderTitle,
        [array]$Items,
        [hashtable]$DashboardSnap = $null,
        [bool]$ContinuousAnimation = $true
    )

    $selected = 0
    $phase = 0
    $innerWidth = $script:BoxWidth - 6
    [Console]::CursorVisible = $false
    Clear-Host

    while ($true) {
        $sb = [System.Text.StringBuilder]::new(8192)
        [void]$sb.Append("$($script:ESC)[H")

        Append-AnimatedBanner -SB $sb -Phase $phase

        if ($DashboardSnap) {
            Append-DashboardCard -SB $sb -Snap $DashboardSnap -Phase $phase
        }

        Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Cyan)$HeaderTitle$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""

        for ($i = 0; $i -lt $Items.Count; $i++) {
            $it = $Items[$i]
            if ($i -eq $selected) {
                $arrow = if ((($phase / 4) % 2) -eq 0) { "»" } else { ">" }
                $rowText = "$($script:C.SelBg)$($script:C.Bold)$($script:C.Cyan)  $arrow  $($it.Key)   $($script:C.White)$($it.Label.PadRight(38))$($script:C.Teal)$($it.Hint)$($script:C.Reset)"
                $vlen = Get-VisibleLength $rowText
                if ($vlen -lt $innerWidth) {
                    $rowText += "$($script:C.SelBg)$(' ' * ($innerWidth - $vlen))$($script:C.Reset)"
                }
                Append-BoxLine -SB $sb -Content $rowText
            } else {
                $rowText = "     $($script:C.Muted)$($it.Key)$($script:C.Reset)   $($script:C.Silver)$($it.Label.PadRight(38))$($script:C.Muted)$($it.Hint)$($script:C.Reset)"
                Append-BoxLine -SB $sb -Content $rowText
            }
        }

        Append-BoxLine -SB $sb -Content ""
        Append-BoxDivider -SB $sb
        $footer = "  $($script:C.Cyan)UP/DOWN$($script:C.Muted) Navigate   •   $($script:C.Cyan)ENTER$($script:C.Muted) Select   •   $($script:C.Cyan)0-7$($script:C.Muted) Quick Jump   •   $($script:C.Cyan)ESC$($script:C.Muted) Back$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content $footer
        Append-BoxBottom -SB $sb
        [void]$sb.Append("$($script:ESC)[J")

        # Single atomic write -> ZERO FLICKER!
        [Console]::Write($sb.ToString())

        # Non-blocking key poll so animation runs smoothly and keystrokes are instant
        $waited = 0
        $frameDelay = if ($ContinuousAnimation) { 55 } else { 200 }
        while ($waited -lt $frameDelay) {
            if ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)
                switch ($key.Key) {
                    "UpArrow"   { $selected = if ($selected -le 0) { $Items.Count - 1 } else { $selected - 1 } }
                    "DownArrow" { $selected = if ($selected -ge ($Items.Count - 1)) { 0 } else { $selected + 1 } }
                    "Enter"     { return $Items[$selected].Id }
                    "Escape"    { return "BACK" }
                    default {
                        $ch = $key.KeyChar.ToString().ToUpper()
                        $match = $Items | Where-Object { $_.Shortcut -eq $ch } | Select-Object -First 1
                        if ($match) { return $match.Id }
                    }
                }
                break
            }
            Start-Sleep -Milliseconds 12
            $waited += 12
        }

        if ($ContinuousAnimation) {
            $phase = ($phase + 1) % 6000
        }
    }
}

function Show-DomainManagerMenu($Config) {
    while ($true) {
        $items = @(
            @{ Id = "ADD";    Key = "[1]"; Shortcut = "1"; Label = "Add New Domain(s)";          Hint = "Save to domains.json" }
            @{ Id = "REMOVE"; Key = "[2]"; Shortcut = "2"; Label = "Remove a Domain";            Hint = "From custom / categories" }
            @{ Id = "SEARCH"; Key = "[3]"; Shortcut = "3"; Label = "Search Domains";             Hint = "Find in registry" }
            @{ Id = "CATS";   Key = "[4]"; Shortcut = "4"; Label = "Toggle Categories On / Off"; Hint = "$(@($Config.categories).Count) categories" }
            @{ Id = "BACKUP"; Key = "[5]"; Shortcut = "5"; Label = "Backup domains.json";        Hint = "Save timestamped copy" }
            @{ Id = "OPEN";   Key = "[6]"; Shortcut = "6"; Label = "Edit domains.json Directly"; Hint = "Open in Notepad" }
            @{ Id = "BACK";   Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";          Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "DOMAIN REGISTRY MANAGER (domains.json)" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }

        Clear-Host
        Show-Banner

        switch ($choice) {
            "ADD" {
                Invoke-AddDomains -Config $Config
            }
            "REMOVE" {
                $rawRem = Read-EscapableLine -Prompt "Exact domain to remove: "
                if ($null -eq $rawRem -or [string]::IsNullOrWhiteSpace($rawRem)) { continue }
                $target = Format-CleanDomain $rawRem
                if ($target) {
                    $removedAny = $false
                    $newCustom = @($Config.customDomains | Where-Object { $_ -ne $target })
                    if ($newCustom.Count -ne @($Config.customDomains).Count) {
                        $Config.customDomains = $newCustom
                        $removedAny = $true
                    }
                    foreach ($cat in $Config.categories) {
                        $orig = @($cat.domains).Count
                        $cat.domains = @($cat.domains | Where-Object { $_ -ne $target })
                        if (@($cat.domains).Count -ne $orig) { $removedAny = $true }
                    }
                    if ($removedAny) {
                        Save-AppConfig $Config
                        [Console]::WriteLine("    $($script:C.Emerald)[OK] Removed '$target' from domains.json.$($script:C.Reset)")
                    } else {
                        [Console]::WriteLine("    $($script:C.Amber)[INFO] Domain '$target' not found.$($script:C.Reset)")
                    }
                }
                Wait-KeyPress
            }
            "SEARCH" {
                $rawQ = Read-EscapableLine -Prompt "Search keyword (e.g. bank, snapp, .gov.ir): "
                if ($null -eq $rawQ -or [string]::IsNullOrWhiteSpace($rawQ)) { continue }
                $q = $rawQ.Trim().ToLower()
                [Console]::WriteLine("")
                if ($q) {
                    $all = Get-ActiveDomains $Config
                    $hits = @($all | Where-Object { $_ -like "*$q*" })
                    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)SEARCH RESULTS ($($hits.Count) matches)$($script:C.Reset)"
                    Write-BoxLine ""
                    if ($hits.Count -eq 0) {
                        Write-BoxLine "$($script:C.Muted)No matching domains found.$($script:C.Reset)"
                    } else {
                        $maxShow = [Math]::Min($hits.Count, 18)
                        for ($i = 0; $i -lt $maxShow; $i++) {
                            Write-BoxLine "  $($script:C.Teal)•$($script:C.Reset)  $($script:C.White)$($hits[$i])$($script:C.Reset)"
                        }
                        if ($hits.Count -gt $maxShow) {
                            Write-BoxLine ""
                            Write-BoxLine "$($script:C.Muted)... and $($hits.Count - $maxShow) more.$($script:C.Reset)"
                        }
                    }
                    Write-BoxLine ""
                    Write-BoxBottom
                }
                Wait-KeyPress
            }
            "CATS" {
                $catSel = 0
                $catPhase = 0
                $innerW = $script:BoxWidth - 6
                Clear-Host
                while ($true) {
                    $sb = [System.Text.StringBuilder]::new(8192)
                    [void]$sb.Append("$($script:ESC)[H")
                    Append-AnimatedBanner -SB $sb -Phase $catPhase
                    Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Cyan)TOGGLE CATEGORIES (ENTER / SPACE Toggle  •  ESC Back)$($script:C.Reset)"
                    Append-BoxLine -SB $sb -Content ""
                    for ($i = 0; $i -lt $Config.categories.Count; $i++) {
                        $c = $Config.categories[$i]
                        $chk = if ($c.enabled -ne $false) { "$($script:C.Emerald)[ON ]$($script:C.Reset)" } else { "$($script:C.Coral)[OFF]$($script:C.Reset)" }
                        $cnt = "$(@($c.domains).Count) sites"
                        if ($i -eq $catSel) {
                            $line = "$($script:C.SelBg)$($script:C.Cyan)  »  $chk  $($script:C.Bold)$($script:C.White)$($c.name.PadRight(42))$($script:C.Teal)$cnt$($script:C.Reset)"
                            $vlen = Get-VisibleLength $line
                            if ($vlen -lt $innerW) { $line += "$($script:C.SelBg)$(' ' * ($innerW - $vlen))$($script:C.Reset)" }
                            Append-BoxLine -SB $sb -Content $line
                        } else {
                            Append-BoxLine -SB $sb -Content "     $chk  $($script:C.Silver)$($c.name.PadRight(42))$($script:C.Muted)$cnt$($script:C.Reset)"
                        }
                    }
                    Append-BoxLine -SB $sb -Content ""
                    Append-BoxBottom -SB $sb
                    [void]$sb.Append("$($script:ESC)[J")
                    [Console]::Write($sb.ToString())

                    $waited = 0
                    $exitCats = $false
                    while ($waited -lt 55) {
                        if ([Console]::KeyAvailable) {
                            $k = [Console]::ReadKey($true)
                            if ($k.Key -eq "UpArrow") { $catSel = if ($catSel -le 0) { $Config.categories.Count - 1 } else { $catSel - 1 } }
                            elseif ($k.Key -eq "DownArrow") { $catSel = if ($catSel -ge $Config.categories.Count - 1) { 0 } else { $catSel + 1 } }
                            elseif ($k.Key -eq "Enter" -or $k.Key -eq "Spacebar") {
                                $Config.categories[$catSel].enabled = -not ($Config.categories[$catSel].enabled -ne $false)
                                Save-AppConfig $Config
                            }
                            elseif ($k.Key -eq "Escape") { $exitCats = $true }
                            break
                        }
                        Start-Sleep -Milliseconds 12
                        $waited += 12
                    }
                    if ($exitCats) { break }
                    $catPhase = ($catPhase + 1) % 6000
                }
            }
            "BACKUP" {
                $backupDir = Join-Path $script:BaseDir "backups"
                if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
                $stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
                $dest = Join-Path $backupDir "domains.backup-$stamp.json"
                Copy-Item -Path $script:ConfigFile -Destination $dest -Force
                [Console]::WriteLine("    $($script:C.Emerald)[OK] Backup saved cleanly to:$($script:C.Reset)")
                [Console]::WriteLine("    $($script:C.White)$dest$($script:C.Reset)")
                Wait-KeyPress
            }
            "OPEN" {
                Start-Process notepad.exe -ArgumentList "`"$($script:ConfigFile)`""
                [Console]::WriteLine("    $($script:C.Emerald)[OK] Opened domains.json in Notepad.$($script:C.Reset)")
                Wait-KeyPress
                $Config = Get-AppConfig
            }
        }
    }
}

function Show-SettingsMenu($Config) {
    while ($true) {
        $animTxt = if ($Config.settings.enableAnimations) { "ON (Live Neon)" } else { "OFF" }
        $urlHint = if ($Config.settings.updateUrl) { "Configured" } else { "Not set" }
        $autoTxt = if (Test-AutoSyncTask) { "ON (VPN + Logon)" } else { "OFF" }

        $items = @(
            @{ Id = "ADAPTER";  Key = "[1]"; Shortcut = "1"; Label = "Select Physical Network Adapter"; Hint = $Config.settings.preferredAdapter }
            @{ Id = "URL";      Key = "[2]"; Shortcut = "2"; Label = "Set Remote JSON Update URL";      Hint = $urlHint }
            @{ Id = "ANIM";     Key = "[3]"; Shortcut = "3"; Label = "Toggle Live Neon Animation";      Hint = $animTxt }
            @{ Id = "AUTOSYNC"; Key = "[4]"; Shortcut = "4"; Label = "Auto-Apply on VPN Connect";       Hint = $autoTxt }
            @{ Id = "BACK";     Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";               Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "SETTINGS & AUTOMATION" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }

        Clear-Host
        Show-Banner

        switch ($choice) {
            "ADAPTER" {
                $netInfo = Get-NetworkSummary $Config
                $opts = @(@{ Id = "Auto"; Key = "[0]"; Shortcut = "0"; Label = "Auto-Detect Best Physical Adapter"; Hint = "Recommended" })
                $n = 1
                foreach ($p in $netInfo.AllPhysical) {
                    $opts += @{ Id = $p.Alias; Key = "[$n]"; Shortcut = "$n"; Label = $p.Alias; Hint = "GW: $($p.Gateway)" }
                    $n++
                }
                $picked = Read-AnimatedMenu -HeaderTitle "SELECT PHYSICAL NETWORK ADAPTER" -Items $opts -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
                if ($picked -and $picked -ne "BACK") {
                    $Config.settings.preferredAdapter = $picked
                    Save-AppConfig $Config
                }
            }
            "URL" {
                [Console]::WriteLine("    $($script:C.Silver)Current URL: $($script:C.Muted)$($Config.settings.updateUrl)$($script:C.Reset)")
                $rawNewUrl = Read-EscapableLine -Prompt "New Remote JSON URL (blank to clear): "
                if ($null -eq $rawNewUrl) { continue }
                $newUrl = $rawNewUrl.Trim()
                $Config.settings.updateUrl = $newUrl
                Save-AppConfig $Config
                [Console]::WriteLine("    $($script:C.Emerald)[OK] Update URL saved.$($script:C.Reset)")
                Wait-KeyPress
            }
            "ANIM" {
                $Config.settings.enableAnimations = -not [bool]$Config.settings.enableAnimations
                Save-AppConfig $Config
            }
            "AUTOSYNC" {
                Toggle-AutoSyncTask
            }
        }
    }
}

function Confirm-ExitDialog {
    param([bool]$ContinuousAnimation = $true)

    # Default to "No, Stay" ($false) so repeated ESC presses never accidentally exit
    $isYes = $false
    $phase = 0
    [Console]::CursorVisible = $false
    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }

    while ($true) {
        $sb = [System.Text.StringBuilder]::new(4096)
        [void]$sb.Append("$($script:ESC)[H")
        Append-AnimatedBanner -SB $sb -Phase $phase

        Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Amber)CONFIRM EXIT$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""
        Append-BoxLine -SB $sb -Content "  $($script:C.White)Are you sure you want to exit $($script:C.Bold)$($script:C.Cyan)M.Getway$($script:C.Reset)$($script:C.White)?$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content "  $($script:C.Muted)Note: Any active split-tunnel routes will remain active in Windows.$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""

        $noBtn = if (-not $isYes) {
            "$($script:C.SelBg)$($script:C.Bold)$($script:C.Emerald)  » [  No, Stay  ]  $($script:C.Reset)"
        } else {
            "    $($script:C.Muted)[  No, Stay  ]$($script:C.Reset)  "
        }

        $yesBtn = if ($isYes) {
            "$($script:C.SelBg)$($script:C.Bold)$($script:C.Coral)  » [  Yes, Exit  ]  $($script:C.Reset)"
        } else {
            "    $($script:C.Muted)[  Yes, Exit  ]$($script:C.Reset)  "
        }

        Append-BoxLine -SB $sb -Content "          $noBtn          $yesBtn"
        Append-BoxLine -SB $sb -Content ""
        Append-BoxDivider -SB $sb
        $hint = "   $($script:C.Cyan)LEFT/RIGHT$($script:C.Muted) Switch   •   $($script:C.Cyan)ENTER$($script:C.Muted) Confirm   •   $($script:C.Cyan)Y$($script:C.Muted) Yes   •   $($script:C.Cyan)N / ESC$($script:C.Muted) Stay$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content $hint
        Append-BoxBottom -SB $sb
        [void]$sb.Append("$($script:ESC)[J")
        [Console]::Write($sb.ToString())

        $waited = 0
        $frameDelay = if ($ContinuousAnimation) { 55 } else { 200 }
        while ($waited -lt $frameDelay) {
            if ([Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                switch ($k.Key) {
                    "LeftArrow"  { $isYes = $false }
                    "RightArrow" { $isYes = $true }
                    "UpArrow"    { $isYes = -not $isYes }
                    "DownArrow"  { $isYes = -not $isYes }
                    "Tab"        { $isYes = -not $isYes }
                    "Enter"      { return $isYes }
                    "Escape"     { return $false }
                    default {
                        $ch = $k.KeyChar.ToString().ToUpper()
                        if ($ch -eq "Y") { return $true }
                        if ($ch -eq "N") { return $false }
                    }
                }
                break
            }
            Start-Sleep -Milliseconds 12
            $waited += 12
        }

        if ($ContinuousAnimation) {
            $phase = ($phase + 1) % 6000
        }
    }
}

function Start-InteractiveUI {
    $config = Get-AppConfig
    Show-SplashIntro -Animate ([bool]$config.settings.enableAnimations)

    while ($true) {
        $config = Get-AppConfig
        $dashSnap = Get-DashboardSnapshot $config

        $menuItems = @(
            @{ Id = "APPLY";    Key = "[1]"; Shortcut = "1"; Label = "Apply / Refresh Split-Tunnel";  Hint = "Fast Parallel DNS" }
            @{ Id = "STATUS";   Key = "[2]"; Shortcut = "2"; Label = "Active Routes & Status";        Hint = "View routing table" }
            @{ Id = "REMOVE";   Key = "[3]"; Shortcut = "3"; Label = "Remove All Managed Routes";     Hint = "Clean restore" }
            @{ Id = "DOMAINS";  Key = "[4]"; Shortcut = "4"; Label = "Manage Domains (domains.json)"; Hint = "Add / Search / Toggle" }
            @{ Id = "UPDATE";   Key = "[5]"; Shortcut = "5"; Label = "Update / Import Domain List";   Hint = "Remote URL / Local" }
            @{ Id = "DIAG";     Key = "[6]"; Shortcut = "6"; Label = "Diagnostics & Health Check";    Hint = "IP / Bypass / DNS" }
            @{ Id = "SETTINGS"; Key = "[7]"; Shortcut = "7"; Label = "Settings & Auto-Sync on VPN";   Hint = "Adapter / Scheduler" }
            @{ Id = "EXIT";     Key = "[0]"; Shortcut = "0"; Label = "Exit M.Getway";                 Hint = "Quit" }
        )

        $choice = Read-AnimatedMenu `
            -HeaderTitle "M.GETWAY COMMAND CENTER" `
            -Items $menuItems `
            -DashboardSnap $dashSnap `
            -ContinuousAnimation ([bool]$config.settings.enableAnimations)

        if ($choice -eq "EXIT" -or $choice -eq "BACK") {
            $shouldExit = Confirm-ExitDialog -ContinuousAnimation ([bool]$config.settings.enableAnimations)
            if (-not $shouldExit) { continue }

            Clear-Host
            Show-Banner -Phase 12
            [Console]::WriteLine("    $($script:C.Teal)■ Thank you for using M.Getway  —  Stay fast & connected!$($script:C.Reset)")
            [Console]::WriteLine("")
            [Console]::CursorVisible = $true
            break
        }

        Clear-Host
        Show-Banner -Phase 8

        switch ($choice) {
            "APPLY"    { Invoke-ApplySplitTunnel -Config $config }
            "STATUS"   { Show-RouteStatus }
            "REMOVE"   { Invoke-RemoveSplitTunnel }
            "DOMAINS"  { Show-DomainManagerMenu -Config $config }
            "UPDATE"   { Invoke-UpdateFromJson -Config $config }
            "DIAG"     { Show-DiagnosticsMenu -Config $config }
            "SETTINGS" { Show-SettingsMenu -Config $config }
        }
    }
}

# ============================================================================
# REGION: ENTRY POINT
# ============================================================================
Initialize-Console

if ($Action -in @("Menu", "Apply", "Remove")) {
    Request-Elevation | Out-Null
}

$cfg = Get-AppConfig

switch ($Action) {
    "Menu"   { Start-InteractiveUI }
    "Apply"  { Show-Banner; Invoke-ApplySplitTunnel -Config $cfg -QuietWait }
    "Status" { Show-Banner; Show-RouteStatus -QuietWait }
    "Remove" { Show-Banner; Invoke-RemoveSplitTunnel -QuietWait }
    "Add"    { Show-Banner; Invoke-AddDomains -Config $cfg -InputText $Domain -QuietWait }
    "Update" { Show-Banner; Invoke-UpdateFromJson -Config $cfg -SourceUrl $Url -QuietWait }
    "Test"   { Show-Banner; Invoke-TestDomainRouting -Config $cfg -TargetDomain $Domain -QuietWait }
}
