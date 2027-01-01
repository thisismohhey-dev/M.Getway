<#
.SYNOPSIS
    M.Getway v3.0.0 - Modular Iranian Split-Tunnel Router for Windows
.DESCRIPTION
    OS-level split-tunnel engine that routes verified Iranian destinations directly
    through your physical network gateway while keeping all non-Iranian traffic on VPN.
    Features modular discovery, TTL-aware DNS resolution, shared-IP/CDN guard,
    dry-run planning, atomic state + rollback, diagnostics/benchmarking, and self-update.
#>

param(
    [ValidateSet("Menu", "Plan", "Apply", "Refresh", "Status", "Remove", "Add", "Update", "UpdatePrefixes", "UpdateApp", "Test", "Benchmark")]
    [string]$Action = "Menu",
    [string]$Domain = "",
    [string]$Url = "",
    [int]$Iterations = 3,
    [switch]$ForceRefresh
)

$ErrorActionPreference = "Stop"

# ============================================================================
# REGION: PATHS & MODULE IMPORTS
# ============================================================================
$script:ESC = [char]27
$script:AppVersion = "3.1.2"
$script:BoxWidth = 90
$script:IsModernTerm = [bool]($env:WT_SESSION -or ($env:TERM_PROGRAM -eq "vscode"))
$script:TaskName = "M.Getway Auto-Sync"
$script:BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SrcDir = Join-Path $script:BaseDir "src"
$script:ConfigFile = Join-Path $script:BaseDir "domains.json"
$script:StateDir = Join-Path $env:ProgramData "M.Getway"
$script:StateFile = Join-Path $script:StateDir "state.json"
$script:ReportsDir = Join-Path $script:StateDir "reports"

$requiredModules = @(
    "Logger.psm1",
    "StateStore.psm1",
    "DomainMatcher.psm1",
    "PrefixProvider.psm1",
    "NetworkDiscovery.psm1",
    "DnsResolver.psm1",
    "RoutePlanner.psm1",
    "RouteManager.psm1",
    "Diagnostics.psm1",
    "Updater.psm1"
)

foreach ($mod in $requiredModules) {
    $modPath = Join-Path $script:SrcDir $mod
    if (-not (Test-Path $modPath)) {
        Write-Host "[ERROR] Missing required module: $modPath" -ForegroundColor Red
        exit 1
    }
    Import-Module $modPath -Force -DisableNameChecking
}

Initialize-MGetwayLogger

$script:LogoLines = @(
    "  ███╗   ███╗     ██████╗ ███████╗████████╗██╗    ██╗ █████╗ ██╗   ██╗"
    "  ████╗ ████║    ██╔════╝ ██╔════╝╚══██╔══╝██║    ██║██╔══██╗╚██╗ ██╔╝"
    "  ██╔████╔██║    ██║  ███╗█████╗     ██║   ██║ █╗ ██║███████║ ╚████╔╝ "
    "  ██║╚██╔╝██║    ██║   ██║██╔══╝     ██║   ██║███╗██║██╔══██║  ╚██╔╝  "
    "  ██║ ╚═╝ ██║██╗ ╚██████╔╝███████╗   ██║   ╚███╔███╔╝██║  ██║   ██║   "
    "  ╚═╝     ╚═╝╚═╝  ╚═════╝ ╚══════╝   ╚═╝    ╚══╝╚══╝ ╚═╝  ╚═╝   ╚═╝   "
)

# ============================================================================
# REGION: CONSOLE & ZERO-FLICKER ANSI TRUECOLOR ENGINE
# ============================================================================
function Initialize-Console {
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        [Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
        $Host.UI.RawUI.WindowTitle = "M.Getway v$($script:AppVersion)  //  Windows Terminal Edition"
    } catch {}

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

    # Apply sleek Deep Midnight Slate canvas (#0B1120) in Windows Terminal via OSC 11/10
    if ($script:IsModernTerm -and $Action -eq "Menu") {
        [Console]::Write("$($script:ESC)]11;#0B1120$([char]7)$($script:ESC)]10;#E2E8F0$([char]7)")
    }
}

function Reset-ModernTerminalTheme {
    if ($script:IsModernTerm) {
        [Console]::Write("$($script:ESC)]111$([char]7)$($script:ESC)]110$([char]7)$($script:ESC)[0m")
    }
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
    if ($ForceRefresh) { $argList += " -ForceRefresh" }
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
        exit 0
    } catch {
        Write-Host "Administrator privileges are required to modify Windows routes." -ForegroundColor Red
        exit 1
    }
}

function fg([int]$r, [int]$g, [int]$b) { return "$($script:ESC)[38;2;$r;$g;${b}m" }
function bg([int]$r, [int]$g, [int]$b) { return "$($script:ESC)[48;2;$r;$g;${b}m" }

$script:C = @{
    Reset     = "$($script:ESC)[0m"
    Bold      = "$($script:ESC)[1m"
    Cyan      = (fg 56 228 255)
    Teal      = (fg 45 242 195)
    Emerald   = (fg 52 211 153)
    Electric  = (fg 96 165 250)
    Purple    = (fg 192 132 252)
    Magenta   = (fg 244 114 182)
    Amber     = (fg 251 191 36)
    Coral     = (fg 251 113 133)
    White     = (fg 248 250 252)
    Silver    = (fg 186 200 220)
    Muted     = (fg 100 116 139)
    Border    = (fg 56 142 195)
    SelBg     = (bg 23 48 82)
    PillGrnBg = (bg 6 78 59)
    PillMagBg = (bg 88 28 72)
    PillAmbBg = (bg 92 52 14)
    PillCynBg = (bg 14 55 84)
}

# Adaptive glyph set: Full sleek rounded Unicode in Windows Terminal, safe CP437 fallback in legacy conhost
$script:G = if ($script:IsModernTerm) {
    @{
        TL = "╭"; TR = "╮"; BL = "╰"; BR = "╯"; H = "─"; V = "│"; ML = "├"; MR = "┤"
        Dot = "●"; Hollow = "○"; Spark = "✦"; Diamond = "◆"; Arrow = "❯"; ArrowAlt = "▸"
        WaveHi = "━"; WaveLo = "─"
        Spin = @("⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏")
    }
} else {
    @{
        TL = "╔"; TR = "╗"; BL = "╚"; BR = "╝"; H = "═"; V = "║"; ML = "╠"; MR = "╣"
        Dot = "■"; Hollow = "■"; Spark = "■"; Diamond = "■"; Arrow = "»"; ArrowAlt = ">"
        WaveHi = "═"; WaveLo = "─"
        Spin = @("■", "▓", "▒", "░", "▒", "▓")
    }
}

$script:NeonPalette = @()
for ($p = 0; $p -lt 60; $p++) {
    $rad = ($p / 60.0) * 2.0 * [Math]::PI
    $r = [Math]::Max(0, [Math]::Min(255, [int](125 + 115 * [Math]::Sin($rad + 4.1))))
    $g = [Math]::Max(80, [Math]::Min(255, [int](175 + 75  * [Math]::Sin($rad + 0.5))))
    $b = [Math]::Max(130, [Math]::Min(255, [int](205 + 50 * [Math]::Sin($rad + 2.2))))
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

function Append-AnimatedBanner {
    param([System.Text.StringBuilder]$SB, [int]$Phase = 0)
    $pal = $script:NeonPalette
    $palLen = $pal.Count
    $eol = "$($script:ESC)[K`r`n"

    [void]$SB.Append($eol)
    for ($row = 0; $row -lt $script:LogoLines.Count; $row++) {
        $line = $script:LogoLines[$row]
        [void]$SB.Append("       $($script:C.Bold)")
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

    $waveWidth = 76
    $wavePos = ($Phase * 2) % $waveWidth
    [void]$SB.Append("      ")
    for ($x = 0; $x -lt $waveWidth; $x++) {
        $dist = [Math]::Abs($x - $wavePos)
        if ($dist -gt ($waveWidth / 2)) { $dist = $waveWidth - $dist }
        if ($dist -le 3) { [void]$SB.Append("$($script:C.Cyan)$($script:G.WaveHi)") }
        elseif ($dist -le 8) { [void]$SB.Append("$($script:C.Teal)$($script:G.WaveHi)") }
        elseif ($dist -le 15) { [void]$SB.Append("$($script:C.Border)$($script:G.WaveLo)") }
        else { [void]$SB.Append("$($script:C.Muted)$($script:G.WaveLo)") }
    }
    [void]$SB.Append("$($script:C.Reset)$eol")

    $spark = $pal[($Phase * 2) % $palLen]
    $termTag = if ($script:IsModernTerm) { "Windows Terminal" } else { "Console" }
    $tagline = "       $spark$($script:G.Spark)$($script:C.Reset)  $($script:C.White)Smart Iranian Split-Tunnel Router$($script:C.Reset)  $($script:C.Muted)•$($script:C.Reset)  $($script:C.Teal)v$($script:AppVersion)$($script:C.Reset)  $($script:C.Muted)•$($script:C.Reset)  $($script:C.Electric)$termTag$($script:C.Reset)  $spark$($script:G.Spark)$($script:C.Reset)"
    [void]$SB.Append("$tagline$eol")
    [void]$SB.Append($eol)
}

function Append-BoxTop {
    param([System.Text.StringBuilder]$SB, [string]$Title = "", [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    if ($Title) {
        $tLen = Get-VisibleLength $Title
        $rem = [Math]::Max($Width - 6 - $tLen, 1)
        [void]$SB.Append("  $($script:C.Border)$($script:G.TL)$($script:G.H)$($script:G.H) $($script:C.Reset)$Title$($script:C.Border) $($script:G.H * $rem)$($script:G.TR)$($script:C.Reset)$eol")
    } else {
        [void]$SB.Append("  $($script:C.Border)$($script:G.TL)$($script:G.H * ($Width - 2))$($script:G.TR)$($script:C.Reset)$eol")
    }
}

function Append-BoxLine {
    param([System.Text.StringBuilder]$SB, [string]$Content = "", [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    $inner = Pad-Ansi $Content ($Width - 6)
    [void]$SB.Append("  $($script:C.Border)$($script:G.V)  $($script:C.Reset)$inner$($script:C.Border)  $($script:G.V)$($script:C.Reset)$eol")
}

function Append-BoxDivider {
    param([System.Text.StringBuilder]$SB, [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    [void]$SB.Append("  $($script:C.Border)$($script:G.ML)$($script:G.H * ($Width - 2))$($script:G.MR)$($script:C.Reset)$eol")
}

function Append-BoxBottom {
    param([System.Text.StringBuilder]$SB, [int]$Width = $script:BoxWidth)
    $eol = "$($script:ESC)[K`r`n"
    [void]$SB.Append("  $($script:C.Border)$($script:G.BL)$($script:G.H * ($Width - 2))$($script:G.BR)$($script:C.Reset)$eol")
}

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

function Show-ProgressBar {
    param([int]$Current, [int]$Total, [string]$Label, [string]$RightInfo = "", [int]$FrameIndex = 0)
    # 100% self-contained (safe when invoked from inside .psm1 module callbacks where $script: differs)
    $esc = [char]27
    $isWt = [bool]($env:WT_SESSION -or ($env:TERM_PROGRAM -eq "vscode"))
    $spinChars = if ($isWt) {
        @("⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏")
    } else {
        @("■", "▓", "▒", "░", "▒", "▓")
    }
    $spin = $spinChars[[Math]::Abs($FrameIndex) % $spinChars.Count]
    $pct = if ($Total -gt 0) { [Math]::Min(100, [int](($Current / $Total) * 100)) } else { 0 }
    $barWidth = 38
    $filled = [int](($pct / 100) * $barWidth)
    $empty = $barWidth - $filled

    $cReset  = "$esc[0m"
    $cBold   = "$esc[1m"
    $cCyan   = "$esc[38;2;56;228;255m"
    $cTeal   = "$esc[38;2;45;242;195m"
    $cWhite  = "$esc[38;2;248;250;252m"
    $cSilver = "$esc[38;2;186;200;220m"
    $cMuted  = "$esc[38;2;100;116;139m"

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("`r  $cCyan$spin$cReset  ")
    for ($i = 0; $i -lt $filled; $i++) {
        $ratio = if ($barWidth -gt 1) { $i / ($barWidth - 1) } else { 0 }
        $r = [int](0 + 40 * $ratio)
        $g = [int](200 + 50 * $ratio)
        $b = [int](255 - 120 * $ratio)
        [void]$sb.Append("$esc[38;2;$r;$g;${b}m█")
    }
    [void]$sb.Append($cMuted)
    [void]$sb.Append(("░" * $empty))
    [void]$sb.Append($cReset)
    [void]$sb.Append(("  $cBold$cWhite{0,3}%$cReset  " -f $pct))

    $lbl = if ($Label) { $Label } else { "" }
    $shortLabel = if ($lbl.Length -gt 24) { $lbl.Substring(0, 21) + "..." } else { $lbl.PadRight(24) }
    [void]$sb.Append("$cSilver$shortLabel$cReset")
    if ($RightInfo) { [void]$sb.Append("  $cTeal$RightInfo$cReset") }
    [void]$sb.Append("$esc[K")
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
    param([string]$Prompt, [string]$SubHint = "ENTER Confirm  •  ESC Cancel & Go Back")
    [Console]::WriteLine("    $($script:C.Muted)[$SubHint]$($script:C.Reset)")
    [Console]::Write("    $($script:C.Cyan)» $($script:C.White)$Prompt$($script:C.Reset)")
    [Console]::CursorVisible = $true
    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }

    $buf = [System.Text.StringBuilder]::new()
    while ($true) {
        $k = [Console]::ReadKey($true)
        if ($k.Key -eq "Escape") {
            [Console]::CursorVisible = $false; [Console]::WriteLine(""); return $null
        } elseif ($k.Key -eq "Enter") {
            [Console]::CursorVisible = $false; [Console]::WriteLine(""); return $buf.ToString()
        } elseif ($k.Key -eq "Backspace") {
            if ($buf.Length -gt 0) { [void]$buf.Remove($buf.Length - 1, 1); [Console]::Write("`b `b") }
        } elseif (-not [char]::IsControl($k.KeyChar)) {
            [void]$buf.Append($k.KeyChar); [Console]::Write("$($script:C.Teal)$($k.KeyChar)$($script:C.Reset)")
        }
    }
}

# ============================================================================
# REGION: LIFECYCLE WORKFLOWS (DISCOVER -> RESOLVE -> PLAN -> APPLY -> VERIFY)
# ============================================================================
function Invoke-PlanAndOptionallyApply {
    param(
        $Config,
        [switch]$DryRunOnly,
        [switch]$ForceDnsRefresh,
        [switch]$QuietWait
    )

    $topology = Get-NetworkTopology -Config $Config
    if (-not $topology.Physical) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] No active physical network adapter with IPv4 gateway found!$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $phys = $topology.Physical
    $domains = Get-ConfigActiveDomains -Config $Config
    $dnsServers = @()
    if ($phys.DNS) { $dnsServers += $phys.DNS }
    if ($Config.settings.fallbackDns) { $dnsServers += $Config.settings.fallbackDns }
    $dnsServers = @($dnsServers | Where-Object { $_ } | Select-Object -Unique)

    $dnsCachePath = Get-DnsCachePath -StateDir $script:StateDir
    $prefixCachePath = Get-PrefixCachePath -StateDir $script:StateDir
    $prefixCache = Read-PrefixCache -CachePath $prefixCachePath
    $iranPrefixes = if ($prefixCache -and $prefixCache.ipv4) { @($prefixCache.ipv4) } else { @() }

    $titleLabel = if ($DryRunOnly) { "DRY-RUN ROUTE PLANNER (NO CHANGES APPLIED)" } else { "M.GETWAY ROUTE LIFECYCLE ENGINE" }
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)$titleLabel$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Physical Adapter :$($script:C.Reset)  $($script:C.White)$($phys.Alias)$($script:C.Reset)  $($script:C.Muted)(GW: $($phys.Gateway), Metric: $($phys.InterfaceMetric))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)VPN Topology     :$($script:C.Reset)  $($script:C.Magenta)$($topology.VpnName)$($script:C.Reset)  $($script:C.Muted)($($topology.VpnType) • $($topology.VpnMode))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Policy           :$($script:C.Reset)  $($script:C.Teal)CDN=$($Config.policy.sharedIpPolicy)$($script:C.Reset)  $($script:C.Muted)•$($script:C.Reset)  $($script:C.Cyan)DNS=$($Config.policy.dnsSelectionPolicy)$($script:C.Reset)  $($script:C.Muted)•$($script:C.Reset)  $($script:C.Amber)IPv6=Unsupported$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom
    [Console]::WriteLine("")

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $script:pFrame = 0
    $dnsResults = Resolve-DomainBatch `
        -Domains $domains `
        -DnsServers $dnsServers `
        -CachePath $dnsCachePath `
        -Policy $Config.policy.dnsSelectionPolicy `
        -MaxThreads $Config.settings.parallelThreads `
        -Retries $Config.settings.dnsRetries `
        -ForceRefresh:$ForceDnsRefresh `
        -OnProgress {
            param($done, $tot, $lbl, $resCnt)
            $script:pFrame++
            Show-ProgressBar -Current $done -Total $tot -Label $lbl -RightInfo "$resCnt done" -FrameIndex $script:pFrame
        }
    [Console]::WriteLine("")

    $existingRoutes = @()
    try { $existingRoutes = @(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop) } catch {}
    $curState = Read-MGetwayState -StatePath $script:StateFile

    $plan = Build-MGetwayRoutePlan `
        -Topology $topology `
        -Config $Config `
        -DnsResults $dnsResults `
        -IranPrefixes $iranPrefixes `
        -ExistingActiveRoutes $existingRoutes `
        -CurrentState $curState

    $resolvedOk = @($dnsResults | Where-Object { $_.Success }).Count
    $fromCacheCnt = @($dnsResults | Where-Object { $_.FromCache }).Count

    [Console]::WriteLine("")
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Teal)ROUTE PLAN SUMMARY$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)DNS Resolution    :$($script:C.Reset)  $($script:C.Emerald)$resolvedOk$($script:C.Reset) / $($domains.Count) ok   $($script:C.Muted)(TTL Cache Hits: $fromCacheCnt)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Planned Changes   :$($script:C.Reset)  $($script:C.Emerald)+$($plan.ToAdd.Count) Add$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Cyan)=$($plan.ToKeep.Count) Keep$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Amber)-$($plan.ToRemove.Count) Remove$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Safety Guards     :$($script:C.Reset)  $($script:C.Amber)$($plan.SkippedSharedCdn.Count) CDN/Shared Skipped$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)$($plan.SkippedExcluded.Count) Excluded$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Coral)$($plan.Conflicts.Count) Conflicts$($script:C.Reset)"
    if ($plan.Warnings.Count -gt 0) {
        Write-BoxLine ""
        foreach ($w in ($plan.Warnings | Select-Object -First 3)) {
            $wt = if ($w.Length -gt 74) { $w.Substring(0, 71) + "..." } else { $w }
            Write-BoxLine "$($script:C.Amber)[WARN] $wt$($script:C.Reset)"
        }
    }
    Write-BoxLine ""
    Write-BoxBottom

    if ($DryRunOnly) {
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    [Console]::WriteLine("")
    $applyRes = Invoke-MGetwayApplyPlan `
        -Plan $plan `
        -StatePath $script:StateFile `
        -Config $Config `
        -OnProgress {
            param($done, $tot, $lbl, $info)
            $script:pFrame++
            Show-ProgressBar -Current $done -Total $tot -Label $lbl -RightInfo $info -FrameIndex $script:pFrame
        }
    $sw.Stop()
    [Console]::WriteLine("")
    [Console]::WriteLine("")

    if ($applyRes.Success) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] SPLIT-TUNNEL APPLIED & VERIFIED$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)Applied Changes   :$($script:C.Reset)  $($script:C.Emerald)+$($applyRes.AddedCount) Added$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Amber)-$($applyRes.RemovedCount) Cleaned$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Teal)$($applyRes.TotalManaged) Managed Total$($script:C.Reset)"
        Write-BoxLine "$($script:C.Silver)Post-Apply Verify :$($script:C.Reset)  $($script:C.Cyan)$($applyRes.VerifiedCount) / $($applyRes.VerifiedTotal)$($script:C.Reset) sampled routes verified via Find-NetRoute"
        Write-BoxLine "$($script:C.Silver)Elapsed Time      :$($script:C.Reset)  $($script:C.White)$([Math]::Round($sw.Elapsed.TotalSeconds, 2))s$($script:C.Reset)   $($script:C.Muted)(Errors: $($applyRes.Errors.Count))$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
    } else {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Coral)[ERR] APPLY FAILED (ROLLBACK: $($applyRes.RolledBack))$($script:C.Reset)"
        Write-BoxLine ""
        foreach ($e in ($applyRes.Errors | Select-Object -First 4)) {
            Write-BoxLine "$($script:C.Coral)• $e$($script:C.Reset)"
        }
        Write-BoxLine ""
        Write-BoxBottom
    }

    if (-not $QuietWait) { Wait-KeyPress }
}

function Show-RouteStatusScreen {
    param([switch]$QuietWait)
    $state = Read-MGetwayState -StatePath $script:StateFile
    if (-not $state -or -not $state.ManagedRoutes -or $state.ManagedRoutes.Count -eq 0) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Amber)SPLIT-TUNNEL STATUS$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)No active M.Getway split-tunnel configuration found.$($script:C.Reset)"
        Write-BoxLine "$($script:C.Muted)Select [1] Apply / Refresh Split-Tunnel from the main menu to activate.$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    $routes = @($state.ManagedRoutes)
    $updatedStr = try { ([DateTime]::Parse($state.Updated)).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss") } catch { $state.Updated }

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)ACTIVE SPLIT-TUNNEL STATUS (v$($state.SchemaVersion))$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Adapter        :$($script:C.Reset)  $($script:C.White)$($state.InterfaceAlias)$($script:C.Reset)   $($script:C.Muted)(Index: $($state.InterfaceIndex))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Direct Gateway :$($script:C.Reset)  $($script:C.Emerald)$($state.Gateway)$($script:C.Reset)   $($script:C.Muted)•   IPv6: $($state.Ipv6Mode)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Managed Routes :$($script:C.Reset)  $($script:C.Teal)$($routes.Count)$($script:C.Reset)   $($script:C.Muted)•$($script:C.Reset)   $($script:C.Silver)Updated:$($script:C.Reset) $($script:C.White)$updatedStr$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxDivider
    Write-BoxLine "$($script:C.Bold)$($script:C.Cyan)$('PREFIX'.PadRight(20))$('SOURCE'.PadRight(13))$('DOMAINS')$($script:C.Reset)"

    $previewCount = [Math]::Min($routes.Count, 15)
    for ($i = 0; $i -lt $previewCount; $i++) {
        $r = $routes[$i]
        $src = if ($r.Source) { $r.Source } else { "dns" }
        $dom = if ($r.Domains) { $r.Domains } else { "-" }
        if ($dom.Length -gt 42) { $dom = $dom.Substring(0, 39) + "..." }
        Write-BoxLine "$($script:C.White)$($r.Prefix.PadRight(20))$($script:C.Teal)$($src.PadRight(13))$($script:C.Silver)$dom$($script:C.Reset)"
    }
    if ($routes.Count -gt $previewCount) {
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Muted)... and $($routes.Count - $previewCount) more owned routes.$($script:C.Reset)"
    }
    Write-BoxBottom
    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-RemoveScreen {
    param([switch]$QuietWait)
    $script:rFrame = 0
    $res = Invoke-MGetwayCleanup -StatePath $script:StateFile -OnProgress {
        param($done, $tot, $lbl, $info)
        $script:rFrame++
        Show-ProgressBar -Current $done -Total $tot -Label $lbl -RightInfo $info -FrameIndex $script:rFrame
    }
    [Console]::WriteLine("")
    [Console]::WriteLine("")
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] OWNERSHIP-VERIFIED CLEANUP COMPLETE$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Removed Routes  :$($script:C.Reset)  $($script:C.Emerald)$($res.RemovedCount)$($script:C.Reset) / $($res.TotalManaged) M.Getway-owned routes removed."
    Write-BoxLine "$($script:C.Silver)Safety Check    :$($script:C.Reset)  $($script:C.Teal)Pre-existing OS/VPN routes untouched (skipped unowned: $($res.SkippedUnowned)).$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom
    if (-not $QuietWait) { Wait-KeyPress }
}

# ============================================================================
# REGION: DIAGNOSTICS, BENCHMARK, UPDATER & AUTOMATION
# ============================================================================
function Show-DiagnosticsMenu($Config) {
    while ($true) {
        $items = @(
            @{ Id = "BENCH";   Key = "[1]"; Shortcut = "1"; Label = "Run Multi-Target Benchmark";     Hint = "Median/p95 + JSON/TXT" }
            @{ Id = "PROBE";   Key = "[2]"; Shortcut = "2"; Label = "Deep Probe Specific Hostname";   Hint = "DNS/TCP/TLS/HTTP/Route" }
            @{ Id = "IFACES";  Key = "[3]"; Shortcut = "3"; Label = "Network Interfaces & VPN Dump";  Hint = "Index/Metric/GW/DNS" }
            @{ Id = "LOGS";    Key = "[4]"; Shortcut = "4"; Label = "View Recent Engine Warnings/Log";Hint = "Rotating log viewer" }
            @{ Id = "FLUSH";   Key = "[5]"; Shortcut = "5"; Label = "Flush Windows DNS Cache";        Hint = "Manual Clear-DnsCache" }
            @{ Id = "BACK";    Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";              Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "DIAGNOSTICS, PROBES & BENCHMARK" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }

        Clear-Host
        Show-Banner

        switch ($choice) {
            "BENCH" { Invoke-BenchmarkScreen -Config $Config -Iterations 3 }
            "PROBE" { Invoke-ProbeScreen -Config $Config }
            "IFACES" {
                $topo = Get-NetworkTopology -Config $Config
                Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)NETWORK INTERFACES & VPN TOPOLOGY$($script:C.Reset)"
                Write-BoxLine ""
                Write-BoxLine "$($script:C.Silver)VPN Status :$($script:C.Reset)  $($script:C.Magenta)$($topo.VpnName)$($script:C.Reset)  $($script:C.Muted)($($topo.VpnType) • $($topo.VpnMode))$($script:C.Reset)"
                Write-BoxLine ""
                Write-BoxDivider
                Write-BoxLine "$($script:C.Bold)$($script:C.Cyan)$('IDX'.PadRight(5))$('ROLE'.PadRight(10))$('ALIAS'.PadRight(20))$('GATEWAY'.PadRight(16))$('METRIC'.PadRight(8))$('DNS')$($script:C.Reset)"
                foreach ($ifc in ($topo.AllInterfaces | Where-Object { $_.IsUp -or $_.Role -eq "VPN" } | Select-Object -First 14)) {
                    $al = if ($ifc.Alias.Length -gt 18) { $ifc.Alias.Substring(0, 16) + ".." } else { $ifc.Alias }
                    $gw = if ($ifc.Gateway) { $ifc.Gateway } else { "-" }
                    $dn = if ($ifc.DNS -and $ifc.DNS.Count -gt 0) { $ifc.DNS[0] } else { "-" }
                    Write-BoxLine "$($script:C.White)$("$($ifc.InterfaceIndex)".PadRight(5))$($script:C.Teal)$($ifc.Role.PadRight(10))$($script:C.White)$($al.PadRight(20))$($script:C.Silver)$($gw.PadRight(16))$($script:C.Amber)$("$($ifc.InterfaceMetric)".PadRight(8))$($script:C.Muted)$dn$($script:C.Reset)"
                }
                Write-BoxLine ""
                Write-BoxBottom
                Wait-KeyPress
            }
            "LOGS" {
                $errs = Get-MGetwayRecentErrors -Last 14
                Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)RECENT ENGINE WARNINGS & ERRORS$($script:C.Reset)"
                Write-BoxLine ""
                Write-BoxLine "$($script:C.Silver)Log File :$($script:C.Reset)  $($script:C.Muted)$(Get-MGetwayLogPath)$($script:C.Reset)"
                Write-BoxLine ""
                if ($errs.Count -eq 0) {
                    Write-BoxLine "$($script:C.Emerald)[OK] No warnings or errors recorded in this session.$($script:C.Reset)"
                } else {
                    foreach ($e in $errs) {
                        $msg = "[$($e.Level)] [$($e.Component)] $($e.Message)"
                        if ($msg.Length -gt 75) { $msg = $msg.Substring(0, 72) + "..." }
                        $col = if ($e.Level -eq "ERROR") { $script:C.Coral } else { $script:C.Amber }
                        Write-BoxLine "$col$msg$($script:C.Reset)"
                    }
                }
                Write-BoxLine ""
                Write-BoxBottom
                Wait-KeyPress
            }
            "FLUSH" {
                try {
                    Clear-DnsClientCache -ErrorAction Stop
                    [Console]::WriteLine("    $($script:C.Emerald)[OK] Windows DNS cache flushed.$($script:C.Reset)")
                } catch {
                    [Console]::WriteLine("    $($script:C.Coral)[ERR] $($_.Exception.Message)$($script:C.Reset)")
                }
                Wait-KeyPress
            }
        }
    }
}

function Invoke-ProbeScreen {
    param($Config, [string]$TargetDomain = "", [switch]$QuietWait)
    if (-not $TargetDomain) {
        $TargetDomain = Read-EscapableLine -Prompt "Hostname to probe (e.g. digikala.com): "
        if ($null -eq $TargetDomain -or [string]::IsNullOrWhiteSpace($TargetDomain)) { return }
    }
    $clean = Format-CleanDomain $TargetDomain
    if (-not $clean) {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Invalid hostname.$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }; return
    }

    $topo = Get-NetworkTopology -Config $Config
    $state = Read-MGetwayState -StatePath $script:StateFile
    $dnsSrvs = @()
    if ($topo.Physical -and $topo.Physical.DNS) { $dnsSrvs += $topo.Physical.DNS }
    if ($Config.settings.fallbackDns) { $dnsSrvs += $Config.settings.fallbackDns }

    [Console]::WriteLine("    $($script:C.Cyan)Running timed DNS/TCP/TLS/HTTP + Route probe for $($script:C.White)$clean$($script:C.Cyan)...$($script:C.Reset)")
    $p = Invoke-TimedEndpointProbe -Hostname $clean -DnsServers $dnsSrvs -Topology $topo -State $state

    [Console]::WriteLine("")
    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)DEEP DIAGNOSTIC PROBE: $clean$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Resolved IPv4  :$($script:C.Reset)  $($script:C.White)$($p.IP)$($script:C.Reset)   $($script:C.Muted)(TTL: $($p.TTL)s • Resolver: $($p.ResolverUsed) • IPv6 recs: $($p.IPv6Count))$($script:C.Reset)"
    if ($p.CnameChain.Count -gt 0) {
        Write-BoxLine "$($script:C.Silver)CNAME Chain    :$($script:C.Reset)  $($script:C.Teal)$($p.CnameChain -join ' -> ')$($script:C.Reset)"
    }
    $pathCol = if ($p.ActualPath -eq "DIRECT") { $script:C.Emerald } else { $script:C.Magenta }
    Write-BoxLine "$($script:C.Silver)Effective Path :$($script:C.Reset)  $pathCol■ $($p.ActualPath)$($script:C.Reset)   $($script:C.Muted)(Prefix: $($p.RoutePrefix) • GW: $($p.RouteNextHop) • If: $($p.RouteIfIndex))$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Managed Status :$($script:C.Reset)  $($script:C.Cyan)$($p.ManagedStatus)$($script:C.Reset)   $($script:C.Muted)•   Shared/CDN Risk: $(if ($p.IsSharedCdn) { "YES ($($p.CdnProvider))" } else { 'No' })$($script:C.Reset)"
    Write-BoxLine "$($script:C.Silver)Timings        :$($script:C.Reset)  DNS=$($p.DnsMs)ms   TCP=$($p.TcpMs)ms   TLS=$($p.TlsMs)ms   HTTP=$($p.HttpMs)ms (Status $($p.HttpStatus))"
    if ($p.Error) {
        Write-BoxLine "$($script:C.Coral)Probe Error    :  $($p.Error)$($script:C.Reset)"
    }
    Write-BoxLine ""
    Write-BoxBottom
    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-BenchmarkScreen {
    param($Config, [int]$Iterations = 3, [switch]$QuietWait)
    $script:bFrame = 0
    $report = Invoke-MGetwayBenchmark -Config $Config -StatePath $script:StateFile -Iterations $Iterations -OnProgress {
        param($done, $tot, $lbl)
        $script:bFrame++
        Show-ProgressBar -Current $done -Total $tot -Label $lbl -RightInfo "Benchmarking" -FrameIndex $script:bFrame
    }
    [Console]::WriteLine("")
    [Console]::WriteLine("")

    $exported = Export-DiagnosticsReport -ReportObj $report -OutputDir $script:ReportsDir -Prefix "benchmark"

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)BENCHMARK RESULTS ($($report.Mode) • $Iterations runs)$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Bold)$($script:C.Cyan)$('HOST'.PadRight(15))$('PATH'.PadRight(9))$('STATUS'.PadRight(11))$('DNS(m)'.PadRight(9))$('TCP(m)'.PadRight(9))$('TLS(m)'.PadRight(9))$('HTTP(m)')$($script:C.Reset)"
    foreach ($r in $report.Results) {
        $pCol = if ($r.ActualPath -eq "DIRECT") { $script:C.Emerald } else { $script:C.Magenta }
        Write-BoxLine "$($script:C.White)$($r.Hostname.PadRight(15))$pCol$($r.ActualPath.PadRight(9))$($script:C.Teal)$($r.ManagedStatus.PadRight(11))$($script:C.Silver)$("$($r.DnsMedianMs)ms".PadRight(9))$("$($r.TcpMedianMs)ms".PadRight(9))$("$($r.TlsMedianMs)ms".PadRight(9))$("$($r.HttpMedianMs)ms")$($script:C.Reset)"
    }
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Muted)Saved JSON : $($exported.JsonPath)$($script:C.Reset)"
    Write-BoxLine "$($script:C.Muted)Saved TXT  : $($exported.TxtPath)$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxBottom
    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-AppUpdateScreen {
    param($Config, [switch]$QuietWait)
    $manifestUrl = if ($Config.settings.appUpdateUrl) { $Config.settings.appUpdateUrl } else { "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/version.json" }
    [Console]::WriteLine("    $($script:C.Cyan)Checking GitHub for M.Getway updates...$($script:C.Reset)")
    $info = Test-MGetwayAppUpdate -CurrentVersion $script:AppVersion -ManifestUrl $manifestUrl
    [Console]::WriteLine("")

    if (-not $info.Success) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Coral)UPDATE CHECK FAILED$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Coral)$($info.Error)$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    if (-not $info.HasUpdate) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] M.GETWAY IS UP TO DATE$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)Installed Version :$($script:C.Reset)  $($script:C.Emerald)v$($info.CurrentVersion)$($script:C.Reset)"
        Write-BoxLine "$($script:C.Silver)Latest Release    :$($script:C.Reset)  $($script:C.White)v$($info.LatestVersion)$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
        if (-not $QuietWait) { Wait-KeyPress }
        return
    }

    Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)NEW UPDATE AVAILABLE: v$($info.LatestVersion)$($script:C.Reset)"
    Write-BoxLine ""
    Write-BoxLine "$($script:C.Silver)Current -> Latest :$($script:C.Reset)  $($script:C.Amber)v$($info.CurrentVersion)$($script:C.Reset)  »  $($script:C.Emerald)v$($info.LatestVersion)$($script:C.Reset)  $($script:C.Muted)($($info.ReleaseDate))$($script:C.Reset)"
    Write-BoxLine ""
    foreach ($note in ($info.Changelog | Select-Object -First 6)) {
        $nt = if ($note.Length -gt 72) { $note.Substring(0, 69) + "..." } else { $note }
        Write-BoxLine "$($script:C.Teal)• $($script:C.White)$nt$($script:C.Reset)"
    }
    Write-BoxLine ""
    Write-BoxBottom
    [Console]::WriteLine("")

    if (-not $QuietWait) {
        $ans = Read-EscapableLine -Prompt "Download, verify SHA256 & launch installer now? (Y/N): "
        if ($null -eq $ans -or $ans.Trim().ToUpper() -ne "Y") { return }
    }

    [Console]::WriteLine("    $($script:C.Cyan)Downloading & verifying M.Getway-Setup.exe...$($script:C.Reset)")
    $dl = Install-MGetwayAppUpdate -UpdateInfo $info
    if ($dl.Success) {
        [Console]::WriteLine("    $($script:C.Emerald)[OK] Verified SHA256 & launched installer! Closing current window...$($script:C.Reset)")
        Start-Sleep -Seconds 1
        exit 0
    } else {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Update failed: $($dl.Error)$($script:C.Reset)")
        if (-not $QuietWait) { Wait-KeyPress }
    }
}

function Invoke-UpdatePrefixesScreen {
    param($Config, [switch]$QuietWait)
    $cachePath = Get-PrefixCachePath -StateDir $script:StateDir
    [Console]::WriteLine("    $($script:C.Cyan)Downloading & validating Iranian IPv4/IPv6 CIDR prefixes...$($script:C.Reset)")
    $res = Update-IranPrefixCache -Config $Config -CachePath $cachePath
    [Console]::WriteLine("")

    if ($res.Success) {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Emerald)[OK] IRAN PREFIX FEED UPDATED$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxLine "$($script:C.Silver)IPv4 Prefixes :$($script:C.Reset)  $($script:C.Teal)$($res.Ipv4Count)$($script:C.Reset) validated CIDRs"
        Write-BoxLine "$($script:C.Silver)IPv6 Prefixes :$($script:C.Reset)  $($script:C.Silver)$($res.Ipv6Count)$($script:C.Reset) stored separately (IPv6 routing currently unsupported)"
        Write-BoxLine "$($script:C.Silver)Source URL    :$($script:C.Reset)  $($script:C.Muted)$($res.SourceUrl)$($script:C.Reset)"
        Write-BoxLine ""
        Write-BoxBottom
    } else {
        Write-BoxTop -Title "$($script:C.Bold)$($script:C.Amber)PREFIX UPDATE FAILED (CACHE PRESERVED: $($res.PreservedCache))$($script:C.Reset)"
        Write-BoxLine ""
        foreach ($e in ($res.Errors | Select-Object -First 3)) {
            Write-BoxLine "$($script:C.Coral)• $e$($script:C.Reset)"
        }
        Write-BoxLine ""
        Write-BoxBottom
    }
    if (-not $QuietWait) { Wait-KeyPress }
}

function Test-AutoSyncTask {
    try { return ($null -ne (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue)) } catch { return $false }
}

function Toggle-AutoSyncTask {
    if (Test-AutoSyncTask) {
        try {
            Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop
            [Console]::WriteLine("    $($script:C.Amber)[OK] Auto-Apply Scheduled Task removed.$($script:C.Reset)")
        } catch {
            [Console]::WriteLine("    $($script:C.Coral)[ERR] $($_.Exception.Message)$($script:C.Reset)")
        }
        Wait-KeyPress; return
    }
    try {
        $scriptPath = Join-Path $script:BaseDir "M.Getway.ps1"
        $act = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Action Apply"
        $t1 = New-ScheduledTaskTrigger -AtLogOn
        $cimCls = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
        $t2 = New-CimInstance -CimClass $cimCls -ClientOnly
        $t2.Enabled = $true
        $t2.Subscription = "<QueryList><Query Id='0' Path='Application'><Select Path='Application'>*[System[Provider[@Name='RasClient'] and EventID=20225]]</Select></Query></QueryList>"
        $prin = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
        Register-ScheduledTask -TaskName $script:TaskName -Action $act -Trigger @($t1, $t2) -Principal $prin -Settings $set -Force | Out-Null
        [Console]::WriteLine("    $($script:C.Emerald)[OK] Auto-Apply on VPN Connect (RasClient 20225) & Logon enabled!$($script:C.Reset)")
    } catch {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] $($_.Exception.Message)$($script:C.Reset)")
    }
    Wait-KeyPress
}

# ============================================================================
# REGION: DOMAIN & EXCLUSION MANAGEMENT
# ============================================================================
function Invoke-AddDomains {
    param($Config, [string]$InputText = "", [switch]$QuietWait)
    if (-not $InputText) {
        [Console]::WriteLine("    $($script:C.Silver)Enter domain(s) or wildcard (*.example.ir) separated by space/comma:$($script:C.Reset)")
        $InputText = Read-EscapableLine -Prompt "Domain(s): "
        if ($null -eq $InputText -or [string]::IsNullOrWhiteSpace($InputText)) { return }
    }

    $existing = Get-ConfigActiveDomains -Config $Config
    $existingSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $existing) { [void]$existingSet.Add($e) }
    $customList = [System.Collections.ArrayList]::new()
    foreach ($c in $Config.customDomains) { [void]$customList.Add($c) }

    $added = @(); $skipped = @()
    foreach ($raw in ($InputText -split '[\s,;]+')) {
        $clean = Format-CleanDomain $raw
        if (-not $clean) { continue }
        if ($existingSet.Contains($clean)) { $skipped += $clean }
        else { [void]$customList.Add($clean); [void]$existingSet.Add($clean); $added += $clean }
    }

    $Config.customDomains = @($customList | Sort-Object -Unique)
    Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config

    [Console]::WriteLine("")
    if ($added.Count -gt 0) {
        [Console]::WriteLine("    $($script:C.Emerald)[OK] Added $($added.Count) domain(s):$($script:C.Reset) $($script:C.White)$($added -join ', ')$($script:C.Reset)")
    }
    if ($skipped.Count -gt 0) {
        [Console]::WriteLine("    $($script:C.Amber)[INFO] Already present:$($script:C.Reset) $($script:C.Muted)$($skipped -join ', ')$($script:C.Reset)")
    }
    if (-not $QuietWait) { Wait-KeyPress }
}

function Invoke-UpdateFromJson {
    param($Config, [string]$SourceUrl = "", [switch]$QuietWait)
    $target = if ($SourceUrl) { $SourceUrl } elseif ($Config.settings.updateUrl) { $Config.settings.updateUrl } else { "" }
    if (-not $target) {
        $rawTarget = Read-EscapableLine -Prompt "Remote JSON URL or local file path: "
        if ($null -eq $rawTarget) { return }
        $target = $rawTarget.Trim().Trim('"')
    }
    if (-not $target) { return }

    [Console]::WriteLine("    $($script:C.Cyan)Fetching structured domain list from $($script:C.White)$target$($script:C.Cyan)...$($script:C.Reset)")
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rawContent = if ($target -match '^https?://') {
            (Invoke-WebRequest -Uri $target -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop).Content
        } elseif (Test-Path $target) {
            Get-Content -Path $target -Raw -Encoding UTF8
        } else { throw "Source not found." }

        $parsed = $rawContent | ConvertFrom-Json -ErrorAction Stop
        if ($parsed.categories) {
            $Config.categories = $parsed.categories
            Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config
            $cnt = (Get-ConfigActiveDomains -Config $Config).Count
            [Console]::WriteLine("    $($script:C.Emerald)[OK] domains.json updated safely (customDomains preserved). Active: $cnt$($script:C.Reset)")
        } else {
            throw "JSON does not contain a valid categories array."
        }
    } catch {
        [Console]::WriteLine("    $($script:C.Coral)[ERR] Update failed: $($_.Exception.Message)$($script:C.Reset)")
    }
    if (-not $QuietWait) { Wait-KeyPress }
}

# ============================================================================
# REGION: CONTINUOUSLY ANIMATED ZERO-FLICKER TUI MENUS
# ============================================================================
function Get-DashboardSnapshot($Config) {
    $topo = Get-NetworkTopology -Config $Config
    $state = Read-MGetwayState -StatePath $script:StateFile
    $activeDomains = Get-ConfigActiveDomains -Config $Config
    $pfxCache = Read-PrefixCache -CachePath (Get-PrefixCachePath -StateDir $script:StateDir)
    return @{
        AdapterAlias = if ($topo.Physical) { $topo.Physical.Alias } else { $null }
        Gateway      = if ($topo.Physical) { $topo.Physical.Gateway } else { $null }
        VpnActive    = [bool]$topo.VpnActive
        VpnName      = $topo.VpnName
        VpnMode      = $topo.VpnMode
        RouteCount   = if ($state -and $state.ManagedRoutes) { @($state.ManagedRoutes).Count } else { 0 }
        DomainCount  = $activeDomains.Count
        EnabledCats  = @($Config.categories | Where-Object { $_.enabled -ne $false }).Count
        TotalCats    = @($Config.categories).Count
        CustomCount  = @($Config.customDomains).Count
        PrefixCount  = if ($pfxCache -and $pfxCache.ipv4) { @($pfxCache.ipv4).Count } else { 0 }
        CdnPolicy    = $Config.policy.sharedIpPolicy
    }
}

function Append-DashboardCard {
    param([System.Text.StringBuilder]$SB, [hashtable]$Snap, [int]$Phase)
    $pulseOn = (($Phase / 5) % 2) -eq 0
    $dot = $script:G.Dot
    $hol = $script:G.Hollow

    $adapterTxt = if ($Snap.AdapterAlias) { "$($script:C.Bold)$($script:C.White)$($Snap.AdapterAlias)$($script:C.Reset)  $($script:C.Muted)($($Snap.Gateway))$($script:C.Reset)" } else { "$($script:C.Coral)Not Detected$($script:C.Reset)" }

    $vpnTxt = if ($Snap.VpnActive) {
        $vDotCol = if ($pulseOn) { $script:C.Magenta } else { $script:C.Purple }
        "$($script:C.PillMagBg)$vDotCol $dot $($script:C.Bold)$($script:C.White)ACTIVE $($script:C.Reset)  $($script:C.Silver)$($Snap.VpnName)$($script:C.Reset) $($script:C.Muted)($($Snap.VpnMode))$($script:C.Reset)"
    } else {
        "$($script:C.Muted)$hol Not Detected$($script:C.Reset)"
    }

    $tunnelTxt = if ($Snap.RouteCount -gt 0) {
        $tDotCol = if ($pulseOn) { $script:C.Emerald } else { $script:C.Teal }
        "$($script:C.PillGrnBg)$tDotCol $dot $($script:C.Bold)$($script:C.White)PROTECTED $($script:C.Reset)  $($script:C.Teal)$($Snap.RouteCount) routes$($script:C.Reset)  $($script:C.Muted)•  CDN Guard: $($Snap.CdnPolicy)$($script:C.Reset)"
    } else {
        "$($script:C.PillAmbBg)$($script:C.Amber) $hol $($script:C.Bold)$($script:C.White)INACTIVE $($script:C.Reset)  $($script:C.Muted)No routes applied yet$($script:C.Reset)"
    }

    Append-BoxTop -SB $SB -Title "$($script:C.Bold)$($script:C.Teal)$($script:G.Diamond) LIVE SYSTEM DASHBOARD$($script:C.Reset)"
    Append-BoxLine -SB $SB -Content ""
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Physical Gateway  :$($script:C.Reset)   $adapterTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)VPN Connection    :$($script:C.Reset)   $vpnTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Split-Tunnel      :$($script:C.Reset)   $tunnelTxt"
    Append-BoxLine -SB $SB -Content "$($script:C.Silver)Intelligence      :$($script:C.Reset)   $($script:C.PillCynBg)$($script:C.Cyan) $($Snap.DomainCount) domains $($script:C.Reset)  $($script:C.Muted)($($Snap.EnabledCats)/$($Snap.TotalCats) categories)  •  $($Snap.PrefixCount) Iran CIDRs$($script:C.Reset)"
    Append-BoxLine -SB $SB -Content ""
    Append-BoxBottom -SB $SB
    [void]$SB.Append("$($script:ESC)[K`r`n")
}

function Read-AnimatedMenu {
    param([string]$HeaderTitle, [array]$Items, [hashtable]$DashboardSnap = $null, [bool]$ContinuousAnimation = $true)
    $selected = 0; $phase = 0; $innerWidth = $script:BoxWidth - 6
    [Console]::CursorVisible = $false
    Clear-Host

    while ($true) {
        $sb = [System.Text.StringBuilder]::new(8192)
        [void]$sb.Append("$($script:ESC)[H")
        Append-AnimatedBanner -SB $sb -Phase $phase
        if ($DashboardSnap) { Append-DashboardCard -SB $sb -Snap $DashboardSnap -Phase $phase }

        Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Cyan)$($script:G.Diamond) $HeaderTitle$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""
        for ($i = 0; $i -lt $Items.Count; $i++) {
            $it = $Items[$i]
            if ($i -eq $selected) {
                $arrow = if ((($phase / 5) % 2) -eq 0) { $script:G.Arrow } else { $script:G.ArrowAlt }
                $rowText = "$($script:C.SelBg)$($script:C.Bold)$($script:C.Cyan)  $arrow  $($it.Key)   $($script:C.White)$($it.Label.PadRight(42))$($script:C.Teal)$($it.Hint)$($script:C.Reset)"
                $vlen = Get-VisibleLength $rowText
                if ($vlen -lt $innerWidth) { $rowText += "$($script:C.SelBg)$(' ' * ($innerWidth - $vlen))$($script:C.Reset)" }
                Append-BoxLine -SB $sb -Content $rowText
            } else {
                Append-BoxLine -SB $sb -Content "     $($script:C.Muted)$($it.Key)$($script:C.Reset)   $($script:C.Silver)$($it.Label.PadRight(42))$($script:C.Muted)$($it.Hint)$($script:C.Reset)"
            }
        }
        Append-BoxLine -SB $sb -Content ""
        Append-BoxDivider -SB $sb
        Append-BoxLine -SB $sb -Content "    $($script:C.Cyan)UP/DOWN$($script:C.Muted) Navigate    •    $($script:C.Cyan)ENTER$($script:C.Muted) Select    •    $($script:C.Cyan)0-8$($script:C.Muted) Quick Jump    •    $($script:C.Cyan)ESC$($script:C.Muted) Back$($script:C.Reset)"
        Append-BoxBottom -SB $sb
        [void]$sb.Append("$($script:ESC)[J")
        [Console]::Write($sb.ToString())

        $waited = 0; $frameDelay = if ($ContinuousAnimation) { if ($script:IsModernTerm) { 36 } else { 55 } } else { 200 }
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
            Start-Sleep -Milliseconds 12; $waited += 12
        }
        if ($ContinuousAnimation) { $phase = ($phase + 1) % 6000 }
    }
}

function Show-DomainManagerMenu($Config) {
    while ($true) {
        $items = @(
            @{ Id = "ADD";    Key = "[1]"; Shortcut = "1"; Label = "Add Domain / Wildcard";       Hint = "Save to domains.json" }
            @{ Id = "REMOVE"; Key = "[2]"; Shortcut = "2"; Label = "Remove a Domain";             Hint = "From custom / categories" }
            @{ Id = "EXCL";   Key = "[3]"; Shortcut = "3"; Label = "Add Exclusion (Domain/IP)";   Hint = "$(@($Config.exclusions.domains).Count + @($Config.exclusions.ips).Count) excluded" }
            @{ Id = "SEARCH"; Key = "[4]"; Shortcut = "4"; Label = "Search Domains";              Hint = "Find in registry" }
            @{ Id = "CATS";   Key = "[5]"; Shortcut = "5"; Label = "Toggle Categories On / Off";  Hint = "$(@($Config.categories).Count) categories" }
            @{ Id = "BACKUP"; Key = "[6]"; Shortcut = "6"; Label = "Backup domains.json";         Hint = "Timestamped backup" }
            @{ Id = "OPEN";   Key = "[7]"; Shortcut = "7"; Label = "Edit domains.json Directly";  Hint = "Open in Notepad" }
            @{ Id = "BACK";   Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";           Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "DOMAIN & EXCLUSION REGISTRY" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }
        Clear-Host; Show-Banner

        switch ($choice) {
            "ADD" { Invoke-AddDomains -Config $Config }
            "REMOVE" {
                $rawRem = Read-EscapableLine -Prompt "Exact domain to remove: "
                if ($null -eq $rawRem -or [string]::IsNullOrWhiteSpace($rawRem)) { continue }
                $target = Format-CleanDomain $rawRem
                if ($target) {
                    $removedAny = $false
                    $newCustom = @($Config.customDomains | Where-Object { $_ -ne $target })
                    if ($newCustom.Count -ne @($Config.customDomains).Count) { $Config.customDomains = $newCustom; $removedAny = $true }
                    foreach ($cat in $Config.categories) {
                        $orig = @($cat.domains).Count
                        $cat.domains = @($cat.domains | Where-Object { $_ -ne $target })
                        if (@($cat.domains).Count -ne $orig) { $removedAny = $true }
                    }
                    if ($removedAny) { Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config; [Console]::WriteLine("    $($script:C.Emerald)[OK] Removed '$target'.$($script:C.Reset)") }
                    else { [Console]::WriteLine("    $($script:C.Amber)[INFO] Not found.$($script:C.Reset)") }
                }
                Wait-KeyPress
            }
            "EXCL" {
                $rawEx = Read-EscapableLine -Prompt "Exclude domain or IPv4 (never direct-routed): "
                if ($null -eq $rawEx -or [string]::IsNullOrWhiteSpace($rawEx)) { continue }
                $val = $rawEx.Trim().ToLower()
                $addr = $null
                if ([System.Net.IPAddress]::TryParse($val, [ref]$addr)) {
                    $Config.exclusions.ips = @((@($Config.exclusions.ips) + $val) | Sort-Object -Unique)
                } else {
                    $cd = Format-CleanDomain $val
                    if ($cd) { $Config.exclusions.domains = @((@($Config.exclusions.domains) + $cd) | Sort-Object -Unique) }
                }
                Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config
                [Console]::WriteLine("    $($script:C.Emerald)[OK] Added '$val' to exclusions.$($script:C.Reset)")
                Wait-KeyPress
            }
            "SEARCH" {
                $rawQ = Read-EscapableLine -Prompt "Search keyword: "
                if ($null -eq $rawQ -or [string]::IsNullOrWhiteSpace($rawQ)) { continue }
                $q = $rawQ.Trim().ToLower()
                $hits = @(Get-ConfigActiveDomains -Config $Config | Where-Object { $_ -like "*$q*" })
                Write-BoxTop -Title "$($script:C.Bold)$($script:C.Cyan)SEARCH RESULTS ($($hits.Count) matches)$($script:C.Reset)"
                Write-BoxLine ""
                foreach ($h in ($hits | Select-Object -First 18)) { Write-BoxLine "  $($script:C.Teal)•$($script:C.Reset)  $($script:C.White)$h$($script:C.Reset)" }
                if ($hits.Count -eq 0) { Write-BoxLine "$($script:C.Muted)No matches.$($script:C.Reset)" }
                Write-BoxLine ""
                Write-BoxBottom
                Wait-KeyPress
            }
            "CATS" {
                $catSel = 0; $catPhase = 0; $innerW = $script:BoxWidth - 6; Clear-Host
                while ($true) {
                    $sb = [System.Text.StringBuilder]::new(8192)
                    [void]$sb.Append("$($script:ESC)[H")
                    Append-AnimatedBanner -SB $sb -Phase $catPhase
                    Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Cyan)TOGGLE CATEGORIES (ENTER/SPACE Toggle • ESC Back)$($script:C.Reset)"
                    Append-BoxLine -SB $sb -Content ""
                    for ($i = 0; $i -lt $Config.categories.Count; $i++) {
                        $c = $Config.categories[$i]
                        $chk = if ($c.enabled -ne $false) { "$($script:C.Emerald)[ON ]$($script:C.Reset)" } else { "$($script:C.Coral)[OFF]$($script:C.Reset)" }
                        $cnt = "$(@($c.domains).Count) sites"
                        if ($i -eq $catSel) {
                            $line = "$($script:C.SelBg)$($script:C.Cyan)  »  $chk  $($script:C.Bold)$($script:C.White)$($c.name.PadRight(42))$($script:C.Teal)$cnt$($script:C.Reset)"
                            $vlen = Get-VisibleLength $line; if ($vlen -lt $innerW) { $line += "$($script:C.SelBg)$(' ' * ($innerW - $vlen))$($script:C.Reset)" }
                            Append-BoxLine -SB $sb -Content $line
                        } else {
                            Append-BoxLine -SB $sb -Content "     $chk  $($script:C.Silver)$($c.name.PadRight(42))$($script:C.Muted)$cnt$($script:C.Reset)"
                        }
                    }
                    Append-BoxLine -SB $sb -Content ""
                    Append-BoxBottom -SB $sb; [void]$sb.Append("$($script:ESC)[J"); [Console]::Write($sb.ToString())
                    $waited = 0; $exitCats = $false
                    while ($waited -lt 55) {
                        if ([Console]::KeyAvailable) {
                            $k = [Console]::ReadKey($true)
                            if ($k.Key -eq "UpArrow") { $catSel = if ($catSel -le 0) { $Config.categories.Count - 1 } else { $catSel - 1 } }
                            elseif ($k.Key -eq "DownArrow") { $catSel = if ($catSel -ge $Config.categories.Count - 1) { 0 } else { $catSel + 1 } }
                            elseif ($k.Key -eq "Enter" -or $k.Key -eq "Spacebar") { $Config.categories[$catSel].enabled = -not ($Config.categories[$catSel].enabled -ne $false); Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config }
                            elseif ($k.Key -eq "Escape") { $exitCats = $true }
                            break
                        }
                        Start-Sleep -Milliseconds 12; $waited += 12
                    }
                    if ($exitCats) { break }
                    $catPhase = ($catPhase + 1) % 6000
                }
            }
            "BACKUP" {
                $backupDir = Join-Path $script:BaseDir "backups"
                if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
                $dest = Join-Path $backupDir "domains.backup-$((Get-Date).ToString('yyyyMMdd-HHmmss')).json"
                Copy-Item -Path $script:ConfigFile -Destination $dest -Force
                [Console]::WriteLine("    $($script:C.Emerald)[OK] Backup saved: $dest$($script:C.Reset)")
                Wait-KeyPress
            }
            "OPEN" {
                Start-Process notepad.exe -ArgumentList "`"$($script:ConfigFile)`""
                Wait-KeyPress
                $Config = Read-MGetwayConfig -ConfigPath $script:ConfigFile
            }
        }
    }
}

function Show-SettingsMenu($Config) {
    while ($true) {
        $autoTxt = if (Test-AutoSyncTask) { "ON (VPN + Logon)" } else { "OFF" }
        $pfxTxt  = if ($Config.policy.includeIranPrefixes) { "ON (BGP CIDRs)" } else { "OFF (Domains only)" }

        $items = @(
            @{ Id = "ADAPTER";   Key = "[1]"; Shortcut = "1"; Label = "Select Physical Network Adapter"; Hint = $Config.settings.preferredAdapter }
            @{ Id = "CDNPOL";    Key = "[2]"; Shortcut = "2"; Label = "Shared-IP / CDN Policy";          Hint = $Config.policy.sharedIpPolicy }
            @{ Id = "PFXTOGGLE"; Key = "[3]"; Shortcut = "3"; Label = "Include Iran IPv4 BGP Prefixes";  Hint = $pfxTxt }
            @{ Id = "PFXUPD";    Key = "[4]"; Shortcut = "4"; Label = "Update Iran Prefix Feed Now";     Hint = "RIPE / ipdeny CIDRs" }
            @{ Id = "AUTOSYNC";  Key = "[5]"; Shortcut = "5"; Label = "Auto-Apply on VPN Connect";       Hint = $autoTxt }
            @{ Id = "APPUPD";    Key = "[6]"; Shortcut = "6"; Label = "Check for M.Getway App Update";   Hint = "v$($script:AppVersion) -> GitHub" }
            @{ Id = "ANIM";      Key = "[7]"; Shortcut = "7"; Label = "Toggle Live Neon Animation";      Hint = if ($Config.settings.enableAnimations) { "ON" } else { "OFF" } }
            @{ Id = "BACK";      Key = "[0]"; Shortcut = "0"; Label = "Back to Main Menu";               Hint = "ESC" }
        )

        $choice = Read-AnimatedMenu -HeaderTitle "SETTINGS, POLICY & SELF-UPDATE" -Items $items -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
        if ($choice -eq "BACK") { return }
        Clear-Host; Show-Banner

        switch ($choice) {
            "ADAPTER" {
                $topo = Get-NetworkTopology -Config $Config
                $opts = @(@{ Id = "Auto"; Key = "[0]"; Shortcut = "0"; Label = "Auto-Detect Best Physical Adapter"; Hint = "Recommended" })
                $n = 1
                foreach ($p in $topo.AllPhysical) { $opts += @{ Id = $p.Alias; Key = "[$n]"; Shortcut = "$n"; Label = $p.Alias; Hint = "GW: $($p.Gateway)" }; $n++ }
                $picked = Read-AnimatedMenu -HeaderTitle "SELECT PHYSICAL NETWORK ADAPTER" -Items $opts -ContinuousAnimation ([bool]$Config.settings.enableAnimations)
                if ($picked -and $picked -ne "BACK") { $Config.settings.preferredAdapter = $picked; Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config }
            }
            "CDNPOL" {
                $order = @("warn-skip", "strict", "allow")
                $idx = [Array]::IndexOf($order, $Config.policy.sharedIpPolicy)
                $Config.policy.sharedIpPolicy = $order[($idx + 1) % $order.Count]
                Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config
            }
            "PFXTOGGLE" {
                $Config.policy.includeIranPrefixes = -not [bool]$Config.policy.includeIranPrefixes
                Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config
            }
            "PFXUPD"   { Invoke-UpdatePrefixesScreen -Config $Config }
            "AUTOSYNC" { Toggle-AutoSyncTask }
            "APPUPD"   { Invoke-AppUpdateScreen -Config $Config }
            "ANIM"     { $Config.settings.enableAnimations = -not [bool]$Config.settings.enableAnimations; Save-MGetwayConfig -ConfigPath $script:ConfigFile -Config $Config }
        }
    }
}

function Confirm-ExitDialog {
    param([bool]$ContinuousAnimation = $true)
    $isYes = $false; $phase = 0; [Console]::CursorVisible = $false
    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }

    while ($true) {
        $sb = [System.Text.StringBuilder]::new(4096)
        [void]$sb.Append("$($script:ESC)[H")
        Append-AnimatedBanner -SB $sb -Phase $phase
        Append-BoxTop -SB $sb -Title "$($script:C.Bold)$($script:C.Amber)CONFIRM EXIT$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""
        Append-BoxLine -SB $sb -Content "  $($script:C.White)Are you sure you want to exit $($script:C.Bold)$($script:C.Cyan)M.Getway$($script:C.Reset)$($script:C.White)?$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content "  $($script:C.Muted)Active split-tunnel routes remain active in Windows until removed.$($script:C.Reset)"
        Append-BoxLine -SB $sb -Content ""
        $noBtn  = if (-not $isYes) { "$($script:C.SelBg)$($script:C.Bold)$($script:C.Emerald)  » [  No, Stay  ]  $($script:C.Reset)" } else { "    $($script:C.Muted)[  No, Stay  ]$($script:C.Reset)  " }
        $yesBtn = if ($isYes)      { "$($script:C.SelBg)$($script:C.Bold)$($script:C.Coral)  » [  Yes, Exit  ]  $($script:C.Reset)" } else { "    $($script:C.Muted)[  Yes, Exit  ]$($script:C.Reset)  " }
        Append-BoxLine -SB $sb -Content "          $noBtn          $yesBtn"
        Append-BoxLine -SB $sb -Content ""
        Append-BoxDivider -SB $sb
        Append-BoxLine -SB $sb -Content "   $($script:C.Cyan)LEFT/RIGHT$($script:C.Muted) Switch   •   $($script:C.Cyan)ENTER$($script:C.Muted) Confirm   •   $($script:C.Cyan)Y$($script:C.Muted) Yes   •   $($script:C.Cyan)N / ESC$($script:C.Muted) Stay$($script:C.Reset)"
        Append-BoxBottom -SB $sb
        [void]$sb.Append("$($script:ESC)[J"); [Console]::Write($sb.ToString())

        $waited = 0; $frameDelay = if ($ContinuousAnimation) { 55 } else { 200 }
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
            Start-Sleep -Milliseconds 12; $waited += 12
        }
        if ($ContinuousAnimation) { $phase = ($phase + 1) % 6000 }
    }
}

function Start-InteractiveUI {
    while ($true) {
        $config = Read-MGetwayConfig -ConfigPath $script:ConfigFile
        $dashSnap = Get-DashboardSnapshot $config

        $menuItems = if ($script:IsModernTerm) {
            @(
                @{ Id = "APPLY";    Key = "[1] ▸"; Shortcut = "1"; Label = "Apply / Refresh Split-Tunnel";  Hint = "Plan -> Apply -> Verify" }
                @{ Id = "PLAN";     Key = "[2] ◈"; Shortcut = "2"; Label = "Dry-Run Plan (Preview Only)";   Hint = "No route changes" }
                @{ Id = "STATUS";   Key = "[3] ◉"; Shortcut = "3"; Label = "Active Routes & Status";        Hint = "View owned routes" }
                @{ Id = "REMOVE";   Key = "[4] ✕"; Shortcut = "4"; Label = "Remove All Owned Routes";       Hint = "Safe ownership cleanup" }
                @{ Id = "DOMAINS";  Key = "[5] ⊕"; Shortcut = "5"; Label = "Manage Domains & Exclusions";   Hint = "Add / Exclude / Toggle" }
                @{ Id = "UPDATE";   Key = "[6] ⇣"; Shortcut = "6"; Label = "Update Domain List (JSON)";     Hint = "GitHub / Local" }
                @{ Id = "DIAG";     Key = "[7] ◎"; Shortcut = "7"; Label = "Diagnostics & Benchmark";       Hint = "DNS/TCP/TLS/HTTP/p95" }
                @{ Id = "SETTINGS"; Key = "[8] ⚙"; Shortcut = "8"; Label = "Settings, Policy & App Update"; Hint = "CDN / Prefixes / v3" }
                @{ Id = "EXIT";     Key = "[0] ⏻"; Shortcut = "0"; Label = "Exit M.Getway";                 Hint = "Quit" }
            )
        } else {
            @(
                @{ Id = "APPLY";    Key = "[1]"; Shortcut = "1"; Label = "Apply / Refresh Split-Tunnel";  Hint = "Plan -> Apply -> Verify" }
                @{ Id = "PLAN";     Key = "[2]"; Shortcut = "2"; Label = "Dry-Run Plan (Preview Only)";   Hint = "No route changes" }
                @{ Id = "STATUS";   Key = "[3]"; Shortcut = "3"; Label = "Active Routes & Status";        Hint = "View owned routes" }
                @{ Id = "REMOVE";   Key = "[4]"; Shortcut = "4"; Label = "Remove All Owned Routes";       Hint = "Safe ownership cleanup" }
                @{ Id = "DOMAINS";  Key = "[5]"; Shortcut = "5"; Label = "Manage Domains & Exclusions";   Hint = "Add / Exclude / Toggle" }
                @{ Id = "UPDATE";   Key = "[6]"; Shortcut = "6"; Label = "Update Domain List (JSON)";     Hint = "GitHub / Local" }
                @{ Id = "DIAG";     Key = "[7]"; Shortcut = "7"; Label = "Diagnostics & Benchmark";       Hint = "DNS/TCP/TLS/HTTP/p95" }
                @{ Id = "SETTINGS"; Key = "[8]"; Shortcut = "8"; Label = "Settings, Policy & App Update"; Hint = "CDN / Prefixes / v3" }
                @{ Id = "EXIT";     Key = "[0]"; Shortcut = "0"; Label = "Exit M.Getway";                 Hint = "Quit" }
            )
        }

        $choice = Read-AnimatedMenu -HeaderTitle "M.GETWAY v$($script:AppVersion) COMMAND CENTER" -Items $menuItems -DashboardSnap $dashSnap -ContinuousAnimation ([bool]$config.settings.enableAnimations)
        if ($choice -eq "EXIT" -or $choice -eq "BACK") {
            if (-not (Confirm-ExitDialog -ContinuousAnimation ([bool]$config.settings.enableAnimations))) { continue }
            Clear-Host; Show-Banner -Phase 12
            [Console]::WriteLine("    $($script:C.Teal)$($script:G.Spark) Thank you for using M.Getway v$($script:AppVersion)  —  Stay fast & connected!$($script:C.Reset)")
            [Console]::WriteLine(""); [Console]::CursorVisible = $true; Reset-ModernTerminalTheme; break
        }

        Clear-Host; Show-Banner -Phase 8
        switch ($choice) {
            "APPLY"    { Invoke-PlanAndOptionallyApply -Config $config }
            "PLAN"     { Invoke-PlanAndOptionallyApply -Config $config -DryRunOnly }
            "STATUS"   { Show-RouteStatusScreen }
            "REMOVE"   { Invoke-RemoveScreen }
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

if ($Action -in @("Menu", "Apply", "Refresh", "Remove")) {
    Request-Elevation | Out-Null
}

$cfg = Read-MGetwayConfig -ConfigPath $script:ConfigFile

switch ($Action) {
    "Menu"           { Start-InteractiveUI }
    "Plan"           { Show-Banner; Invoke-PlanAndOptionallyApply -Config $cfg -DryRunOnly -ForceDnsRefresh:$ForceRefresh -QuietWait }
    "Apply"          { Show-Banner; Invoke-PlanAndOptionallyApply -Config $cfg -ForceDnsRefresh:$ForceRefresh -QuietWait }
    "Refresh"        { Show-Banner; Invoke-PlanAndOptionallyApply -Config $cfg -ForceDnsRefresh -QuietWait }
    "Status"         { Show-Banner; Show-RouteStatusScreen -QuietWait }
    "Remove"         { Show-Banner; Invoke-RemoveScreen -QuietWait }
    "Add"            { Show-Banner; Invoke-AddDomains -Config $cfg -InputText $Domain -QuietWait }
    "Update"         { Show-Banner; Invoke-UpdateFromJson -Config $cfg -SourceUrl $Url -QuietWait }
    "UpdatePrefixes" { Show-Banner; Invoke-UpdatePrefixesScreen -Config $cfg -QuietWait }
    "UpdateApp"      { Show-Banner; Invoke-AppUpdateScreen -Config $cfg -QuietWait }
    "Test"           { Show-Banner; Invoke-ProbeScreen -Config $cfg -TargetDomain $Domain -QuietWait }
    "Benchmark"      { Show-Banner; Invoke-BenchmarkScreen -Config $cfg -Iterations $Iterations -QuietWait }
}
