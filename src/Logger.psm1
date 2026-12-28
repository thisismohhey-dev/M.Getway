# M.Getway Rotating Structured Logger (PowerShell 5.1+ compatible)

$script:LogDir = Join-Path $env:ProgramData "M.Getway\logs"
$script:LogFile = Join-Path $script:LogDir "mgetway.log"
$script:MaxLogBytes = 2MB
$script:MaxArchives = 3
$script:RecentErrors = [System.Collections.ArrayList]::new()

function Initialize-MGetwayLogger {
    param(
        [string]$LogDirectory = "",
        [int]$MaxSizeBytes = 2097152,
        [int]$MaxArchiveCount = 3
    )
    if ($LogDirectory) {
        $script:LogDir = $LogDirectory
        $script:LogFile = Join-Path $script:LogDir "mgetway.log"
    }
    $script:MaxLogBytes = $MaxSizeBytes
    $script:MaxArchives = $MaxArchiveCount

    if (-not (Test-Path $script:LogDir)) {
        try {
            New-Item -ItemType Directory -Path $script:LogDir -Force -ErrorAction Stop | Out-Null
        } catch {
            # Fallback to temp if ProgramData is unavailable in non-elevated contexts
            $script:LogDir = Join-Path $env:TEMP "M.Getway\logs"
            $script:LogFile = Join-Path $script:LogDir "mgetway.log"
            New-Item -ItemType Directory -Path $script:LogDir -Force -ErrorAction SilentlyContinue | Out-Null
        }
    }
}

function Invoke-LogRotation {
    if (-not (Test-Path $script:LogFile)) { return }
    try {
        $info = Get-Item -Path $script:LogFile -ErrorAction Stop
        if ($info.Length -lt $script:MaxLogBytes) { return }

        for ($i = $script:MaxArchives; $i -ge 1; $i--) {
            $src = if ($i -eq 1) { $script:LogFile } else { "$($script:LogFile).$($i - 1)" }
            $dst = "$($script:LogFile).$i"
            if (Test-Path $src) {
                if (Test-Path $dst) { Remove-Item -Path $dst -Force -ErrorAction SilentlyContinue }
                Move-Item -Path $src -Destination $dst -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        # Never crash caller due to log rotation
    }
}

function Write-MGetwayLog {
    param(
        [ValidateSet("DEBUG", "INFO", "WARN", "ERROR")]
        [string]$Level = "INFO",
        [string]$Component = "Core",
        [string]$Message = "",
        [string]$Detail = ""
    )

    $ts = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    $line = "[$ts] [$Level] [$Component] $Message"
    if ($Detail) { $line += " | $Detail" }

    if ($Level -in @("WARN", "ERROR")) {
        [void]$script:RecentErrors.Add([PSCustomObject]@{
            Timestamp = $ts
            Level     = $Level
            Component = $Component
            Message   = $Message
            Detail    = $Detail
        })
        while ($script:RecentErrors.Count -gt 50) {
            $script:RecentErrors.RemoveAt(0)
        }
    }

    try {
        if (-not (Test-Path $script:LogDir)) {
            Initialize-MGetwayLogger
        }
        Invoke-LogRotation
        [System.IO.File]::AppendAllText($script:LogFile, "$line`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch {
        # Last-resort ignore if filesystem is read-only
    }
}

function Get-MGetwayRecentErrors {
    param([int]$Last = 15)
    if ($script:RecentErrors.Count -eq 0) { return @() }
    $start = [Math]::Max(0, $script:RecentErrors.Count - $Last)
    $out = @()
    for ($i = $start; $i -lt $script:RecentErrors.Count; $i++) {
        $out += $script:RecentErrors[$i]
    }
    return $out
}

function Clear-MGetwayRecentErrors {
    $script:RecentErrors.Clear()
}

function Get-MGetwayLogPath {
    return $script:LogFile
}

Export-ModuleMember -Function Initialize-MGetwayLogger, Write-MGetwayLog, Get-MGetwayRecentErrors, Clear-MGetwayRecentErrors, Get-MGetwayLogPath
