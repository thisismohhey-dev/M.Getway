# Builds M.Getway-Setup.exe (Self-contained single-file Windows Installer)
# Embeds M.Getway.exe, M.Getway.ps1, domains.json, and app.ico directly inside Setup.exe!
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

& $csc `
    /nologo `
    /target:exe `
    /optimize+ `
    /platform:anycpu `
    /win32manifest:"$srcDir\app.manifest" `
    /win32icon:"$srcDir\app.ico" `
    /resource:"$rootDir\M.Getway.exe,M.Getway.exe" `
    /resource:"$rootDir\M.Getway.ps1,M.Getway.ps1" `
    /resource:"$rootDir\domains.json,domains.json" `
    /resource:"$srcDir\app.ico,app.ico" `
    /out:"$outExe" `
    "$instDir\Setup.cs"

if ($LASTEXITCODE -ne 0) {
    throw "Setup compilation failed with exit code $LASTEXITCODE"
}

$sizeKB = [Math]::Round((Get-Item $outExe).Length / 1KB, 1)
Write-Host "Built self-contained installer successfully: $outExe ($sizeKB KB)" -ForegroundColor Green
