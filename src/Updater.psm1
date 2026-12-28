# M.Getway Safe Self-Updater (Checks GitHub version.json, verifies SHA256, launches M.Getway-Setup.exe)

function Test-MGetwayAppUpdate {
    param(
        [Parameter(Mandatory = $true)][string]$CurrentVersion,
        [string]$ManifestUrl = "https://raw.githubusercontent.com/thisismohhey-dev/M.Getway/main/version.json",
        [int]$TimeoutSec = 15
    )

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $raw = (Invoke-WebRequest -Uri $ManifestUrl -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop).Content
        $manifest = $raw | ConvertFrom-Json -ErrorAction Stop

        if (-not $manifest.version -or -not $manifest.downloadUrl) {
            throw "Invalid update manifest: missing version or downloadUrl"
        }

        $curVer = [version]$CurrentVersion
        $remVer = [version]$manifest.version
        $hasUpdate = ($remVer -gt $curVer)

        return [PSCustomObject]@{
            Success        = $true
            HasUpdate      = $hasUpdate
            CurrentVersion = $CurrentVersion
            LatestVersion  = $manifest.version
            ReleaseDate    = $manifest.releaseDate
            DownloadUrl    = $manifest.downloadUrl
            Sha256         = $manifest.sha256
            Changelog      = @($manifest.changelog)
            Error          = ""
        }
    } catch {
        Write-MGetwayLog -Level "WARN" -Component "Updater" -Message "Update check failed" -Detail $_.Exception.Message
        return [PSCustomObject]@{
            Success        = $false
            HasUpdate      = $false
            CurrentVersion = $CurrentVersion
            LatestVersion  = ""
            ReleaseDate    = ""
            DownloadUrl    = ""
            Sha256         = ""
            Changelog      = @()
            Error          = $_.Exception.Message
        }
    }
}

function Install-MGetwayAppUpdate {
    param(
        [Parameter(Mandatory = $true)]$UpdateInfo
    )

    if (-not $UpdateInfo -or -not $UpdateInfo.DownloadUrl) {
        return [PSCustomObject]@{ Success = $false; Error = "No download URL provided." }
    }

    # Security: only allow HTTPS downloads from GitHub
    if ($UpdateInfo.DownloadUrl -notmatch '^https://(github\.com|objects\.githubusercontent\.com|raw\.githubusercontent\.com)/') {
        return [PSCustomObject]@{ Success = $false; Error = "Blocked untrusted download host: $($UpdateInfo.DownloadUrl)" }
    }

    $destPath = Join-Path $env:TEMP "M.Getway-Setup-$($UpdateInfo.LatestVersion).exe"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $UpdateInfo.DownloadUrl -OutFile $destPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop

        if (-not (Test-Path $destPath)) {
            throw "Downloaded installer file not found."
        }

        # Verify SHA256 checksum if provided in manifest
        if ($UpdateInfo.Sha256) {
            $actualHash = (Get-FileHash -Path $destPath -Algorithm SHA256).Hash.ToUpper()
            $expectedHash = $UpdateInfo.Sha256.Trim().ToUpper()
            if ($actualHash -ne $expectedHash) {
                Remove-Item -Path $destPath -Force -ErrorAction SilentlyContinue
                throw "SHA256 checksum mismatch! Expected $expectedHash, got $actualHash"
            }
        }

        Write-MGetwayLog -Level "INFO" -Component "Updater" -Message "Verified M.Getway v$($UpdateInfo.LatestVersion) installer; launching upgrade"
        Start-Process -FilePath $destPath -Verb RunAs

        return [PSCustomObject]@{
            Success       = $true
            InstallerPath = $destPath
            Error         = ""
        }
    } catch {
        Write-MGetwayLog -Level "ERROR" -Component "Updater" -Message "Failed to download/verify update" -Detail $_.Exception.Message
        return [PSCustomObject]@{
            Success       = $false
            InstallerPath = ""
            Error         = $_.Exception.Message
        }
    }
}

Export-ModuleMember -Function Test-MGetwayAppUpdate, Install-MGetwayAppUpdate
