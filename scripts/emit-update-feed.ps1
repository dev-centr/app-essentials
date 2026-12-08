param(
    [Parameter(Mandatory = $true)][string]$App,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$Repo,
    [Parameter(Mandatory = $true)][string]$Tag,
    [Parameter(Mandatory = $true)][string]$ArtifactsDir,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [string]$Channel = "stable",
    [string]$BuildId = "",
    [string]$ReleaseNotesUrl = "",
    [string]$Notes = ""
)

$ErrorActionPreference = "Stop"

$cleanVersion = $Version.TrimStart("v")
if (-not $BuildId) {
    $BuildId = $cleanVersion
}
if (-not $ReleaseNotesUrl) {
    $ReleaseNotesUrl = "https://github.com/$Repo/releases/tag/$Tag"
}

if (-not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

function Detect-ArtifactMeta([string]$FileName) {
    $lower = $FileName.ToLowerInvariant()

    $os = "linux"
    if ($lower -match "windows|win32|win64|-win-|\.msi$|\.exe$") {
        $os = "windows"
    } elseif ($lower -match "macos|darwin|osx|\.dmg$|\.pkg$") {
        $os = "macos"
    } elseif ($lower -match "linux|\.appimage$|\.deb$|\.tar\.gz$|\.tgz$") {
        $os = "linux"
    }

    $arch = "x64"
    if ($lower -match "arm64|aarch64") {
        $arch = "arm64"
    } elseif ($lower -match "universal") {
        $arch = "universal"
    } elseif ($lower -match "x86|i686|win32" -and $lower -notmatch "x64|x86_64|amd64") {
        $arch = "x86"
    }

    $kind = "binary"
    if ($lower -match "\.msi$") {
        $kind = "msi"
    } elseif ($lower -match "setup.*\.exe$|installer.*\.exe$|-nsis.*\.exe$") {
        $kind = "nsis"
    } elseif ($lower -match "\.exe$") {
        $kind = "portable"
    } elseif ($lower -match "\.dmg$") {
        $kind = "dmg"
    } elseif ($lower -match "\.pkg$") {
        $kind = "pkg"
    } elseif ($lower -match "\.appimage$") {
        $kind = "appimage"
    } elseif ($lower -match "\.deb$") {
        $kind = "deb"
    } elseif ($lower -match "\.tar\.gz$|\.tgz$") {
        $kind = "tar.gz"
    } elseif ($lower -match "\.zip$") {
        $kind = "zip"
    }

    return @{ os = $os; arch = $arch; kind = $kind }
}

$files = Get-ChildItem -LiteralPath $ArtifactsDir -File -Recurse | Where-Object {
    $_.Name -notin @("latest.json", "SHA256SUMS", "SHA256SUMS.txt") -and
    $_.Name -notmatch "\.sig$|\.sha256$|\.blockmap$"
} | Sort-Object Name

$artifacts = @()
$sumLines = New-Object System.Collections.Generic.List[string]

foreach ($file in $files) {
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $sumLines.Add("$hash  $($file.Name)")
    $meta = Detect-ArtifactMeta $file.Name
    $artifacts += [ordered]@{
        os = $meta.os
        arch = $meta.arch
        kind = $meta.kind
        name = $file.Name
        url = "https://github.com/$Repo/releases/download/$Tag/$($file.Name)"
        sha256 = $hash
        size = [int64]$file.Length
    }
}

$payload = [ordered]@{
    schema = "devcentr.update-feed/v1"
    app = $App
    channel = $Channel
    version = $cleanVersion
    buildId = $BuildId
    publishedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    releaseNotesUrl = $ReleaseNotesUrl
    artifacts = $artifacts
}
if ($Notes) {
    $payload.notes = $Notes
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$jsonText = ($payload | ConvertTo-Json -Depth 6) + "`n"
[System.IO.File]::WriteAllText((Join-Path $OutDir "latest.json"), $jsonText, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $OutDir "SHA256SUMS.txt"), (($sumLines -join "`n") + "`n"), $utf8NoBom)
Write-Output "Emitted latest.json ($($artifacts.Count) artifacts) and SHA256SUMS.txt to $OutDir"
