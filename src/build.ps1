# Build script for M.Getway.exe (Zero external dependencies, uses Windows built-in csc.exe)
$ErrorActionPreference = "Stop"

$srcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent $srcDir
$csc = "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$iconPath = Join-Path $srcDir "app.ico"
$outExe = Join-Path $rootDir "M.Getway.exe"

if (-not (Test-Path $csc)) {
    throw "csc.exe not found at $csc"
}

# Generate a sleek custom 64x64 neon cyan-emerald icon for M.Getway.exe
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap(64, 64)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)

# Rounded dark slate background
$bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    (New-Object System.Drawing.Point(0, 0)),
    (New-Object System.Drawing.Point(64, 64)),
    [System.Drawing.Color]::FromArgb(255, 10, 22, 40),
    [System.Drawing.Color]::FromArgb(255, 14, 42, 58)
)
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$r = 14
$path.AddArc(2, 2, $r, $r, 180, 90)
$path.AddArc(62 - $r, 2, $r, $r, 270, 90)
$path.AddArc(62 - $r, 62 - $r, $r, $r, 0, 90)
$path.AddArc(2, 62 - $r, $r, $r, 90, 90)
$path.CloseFigure()
$g.FillPath($bgBrush, $path)

# Glowing cyan-emerald border
$borderBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    (New-Object System.Drawing.Point(0, 0)),
    (New-Object System.Drawing.Point(64, 64)),
    [System.Drawing.Color]::FromArgb(255, 0, 229, 255),
    [System.Drawing.Color]::FromArgb(255, 16, 235, 145)
)
$pen = New-Object System.Drawing.Pen($borderBrush, 3)
$g.DrawPath($pen, $path)

# Draw stylized "M" monogram
$font = New-Object System.Drawing.Font("Segoe UI", 30, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$sf = New-Object System.Drawing.StringFormat
$sf.Alignment = [System.Drawing.StringAlignment]::Center
$sf.LineAlignment = [System.Drawing.StringAlignment]::Center
$g.DrawString("M", $font, $borderBrush, (New-Object System.Drawing.RectangleF(0, 2, 64, 60)), $sf)

# Save PNG bytes inside a valid ICO container
$msPng = New-Object System.IO.MemoryStream
$bmp.Save($msPng, [System.Drawing.Imaging.ImageFormat]::Png)
$pngBytes = $msPng.ToArray()

$fs = [System.IO.File]::Create($iconPath)
$bw = New-Object System.IO.BinaryWriter($fs)
$bw.Write([UInt16]0)             # Reserved
$bw.Write([UInt16]1)             # Type: Icon
$bw.Write([UInt16]1)             # Image count
$bw.Write([Byte]64)              # Width
$bw.Write([Byte]64)              # Height
$bw.Write([Byte]0)               # Palette
$bw.Write([Byte]0)               # Reserved
$bw.Write([UInt16]1)             # Color planes
$bw.Write([UInt16]32)            # Bits per pixel
$bw.Write([UInt32]$pngBytes.Length)
$bw.Write([UInt32]22)            # Data offset
$bw.Write($pngBytes)
$bw.Close()
$fs.Close()
$g.Dispose()
$bmp.Dispose()

# Compile M.Getway.exe with UAC requireAdministrator manifest & custom icon
& $csc `
    /nologo `
    /target:exe `
    /optimize+ `
    /platform:anycpu `
    /win32manifest:"$srcDir\app.manifest" `
    /win32icon:"$iconPath" `
    /out:"$outExe" `
    "$srcDir\Launcher.cs"

if ($LASTEXITCODE -ne 0) {
    throw "Compilation failed with exit code $LASTEXITCODE"
}

Write-Host "Built successfully: $outExe" -ForegroundColor Green
