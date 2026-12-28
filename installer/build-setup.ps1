# Builds M.Getway-Setup.exe v3.0.0 (Self-contained single-file Windows Installer)
# Embeds M.Getway.exe, M.Getway.ps1, domains.json, domains.schema.json, all 10 src/*.psm1 modules, and app.ico!
$ErrorActionPreference = "Stop"

$instDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent $instDir
$srcDir  = Join-Path $rootDir "src"
$csc     = "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$outExe  = Join-Path $rootDir "M.Getway-Setup.exe"

if (-not (Test-Path $csc)) {
    throw "csc.exe not found at $csc"
}

# Ensure M.Getway.exe and app.ico are freshly built first
& (Join-Path $srcDir "build.ps1")

$modules = @(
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

$cscArgs = @(
    "/nologo",
    "/target:exe",
    "/optimize+",
    "/platform:anycpu",
    "/win32manifest:$srcDir\app.manifest",
    "/win32icon:$srcDir\app.ico",
    "/resource:$rootDir\M.Getway.exe,M.Getway.exe",
    "/resource:$rootDir\M.Getway.ps1,M.Getway.ps1",
    "/resource:$rootDir\domains.json,domains.json",
    "/resource:$rootDir\domains.schema.json,domains.schema.json",
    "/resource:$srcDir\app.ico,app.ico"
)

foreach ($m in $modules) {
    $cscArgs += "/resource:$srcDir\$m,src.$m"
}

$cscArgs += "/out:$outExe"
$cscArgs += "$instDir\Setup.cs"

& $csc @cscArgs

if ($LASTEXITCODE -ne 0) {
    throw "Setup compilation failed with exit code $LASTEXITCODE"
}

$hash = (Get-FileHash -Path $outExe -Algorithm SHA256).Hash.ToUpper()
$sizeKB = [Math]::Round((Get-Item $outExe).Length / 1KB, 1)
Write-Host "Built self-contained installer v3.0.0: $outExe ($sizeKB KB)" -ForegroundColor Green
Write-Host "SHA256: $hash" -ForegroundColor Cyan
