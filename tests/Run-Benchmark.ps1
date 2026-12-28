<#
.SYNOPSIS
    M.Getway Repeatable Benchmark Runner (Median & p95 for DNS / TCP / TLS / HTTP + Route Proof)
.EXAMPLE
    .\tests\Run-Benchmark.ps1 -Iterations 5
#>

param(
    [int]$Iterations = 3,
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"
$rootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$srcDir  = Join-Path $rootDir "src"

@(
    "Logger.psm1", "StateStore.psm1", "DomainMatcher.psm1",
    "NetworkDiscovery.psm1", "DnsResolver.psm1", "Diagnostics.psm1"
) | ForEach-Object {
    Import-Module (Join-Path $srcDir $_) -Force -DisableNameChecking
}

Initialize-MGetwayLogger
$cfg = Read-MGetwayConfig -ConfigPath (Join-Path $rootDir "domains.json")
$statePath = Join-Path $env:ProgramData "M.Getway\state.json"
if (-not $OutputDir) { $OutputDir = Join-Path $env:ProgramData "M.Getway\reports" }

Write-Host ""
Write-Host "  Running M.Getway Benchmark ($Iterations iterations per target)..." -ForegroundColor Cyan
$report = Invoke-MGetwayBenchmark -Config $cfg -StatePath $statePath -Iterations $Iterations

$exported = Export-DiagnosticsReport -ReportObj $report -OutputDir $OutputDir -Prefix "benchmark"

Write-Host ""
Write-Host "  Mode     : $($report.Mode)" -ForegroundColor Yellow
Write-Host "  VPN      : $($report.VpnName) ($($report.VpnType) / $($report.VpnMode))"
Write-Host "  Physical : $($report.PhysicalAlias) ($($report.PhysicalGw))"
Write-Host "  Routes   : $($report.ManagedRoutes) managed"
Write-Host ""
$report.Results | Format-Table Hostname, ExpectedPath, ActualPath, PathMatch, ManagedStatus, IsSharedCdn, DnsMedianMs, TcpMedianMs, TlsMedianMs, HttpMedianMs -AutoSize
Write-Host "  JSON Report : $($exported.JsonPath)" -ForegroundColor Green
Write-Host "  TXT Report  : $($exported.TxtPath)" -ForegroundColor Green
