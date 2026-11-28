[CmdletBinding()]
param(
    [switch]$Bundled,
    [string]$CoreSource
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
$target = 'x86_64-pc-windows-msvc'
$mode = if ($Bundled) { 'bundled' } else { 'standard' }
$work = Join-Path $root 'target\windows-build'
$output = Join-Path $root "target\windows-$mode"

if (-not $CoreSource) {
    $CoreSource = Join-Path $root '..\rs_dream_player'
}
$CoreSource = (Resolve-Path -LiteralPath $CoreSource).ProviderPath
foreach ($crate in 'mod_sys', 'api') {
    if (-not (Test-Path -LiteralPath (Join-Path $CoreSource "$crate\Cargo.toml"))) {
        throw "Missing $crate in $CoreSource. Pass -CoreSource pointing to the core sources used to build Dream Player."
    }
}

function Save-Download($Url, $File) {
    & curl.exe --fail --silent --show-error --location --connect-timeout 15 --max-time 180 --retry 1 --output $File $Url
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $Url" }
}

function Save-Verified($Url, $File, $Hash) {
    if ($Hash -notmatch '^[a-fA-F0-9]{64}$') { throw "Missing SHA-256 for $Url" }
    if ((Test-Path -LiteralPath $File) -and (Get-FileHash -LiteralPath $File).Hash -eq $Hash) {
        return
    }
    $partial = "$File.part"
    Save-Download $Url $partial
    if ((Get-FileHash -LiteralPath $partial).Hash -ne $Hash) {
        throw "SHA-256 mismatch: $Url"
    }
    Move-Item -LiteralPath $partial -Destination $File -Force
}

function Get-ReleaseAsset($Repo, $Pattern) {
    $metadata = Join-Path $downloads (($Repo -replace '/', '-') + '.json')
    Save-Download "https://api.github.com/repos/$Repo/releases/latest" $metadata
    $release = Get-Content -LiteralPath $metadata -Raw | ConvertFrom-Json
    $assets = @($release.assets | Where-Object { $_.name -match $Pattern })
    if ($assets.Count -ne 1) { throw "Expected one asset matching $Pattern in $Repo release $($release.tag_name)" }
    $asset = $assets[0]
    $file = Join-Path $downloads $asset.name
    Save-Verified $asset.browser_download_url $file ($asset.digest -replace '^sha256:')
    return @{ Release = $release; Asset = $asset; File = $file }
}

$stage = Join-Path $work $mode
New-Item -ItemType Directory -Force $stage, $output | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'src') -Destination $stage -Recurse -Force
Copy-Item -LiteralPath (Join-Path $root 'Cargo.lock') -Destination $stage -Force
$manifest = [IO.File]::ReadAllText((Join-Path $root 'Cargo.toml'))
$corePath = $CoreSource.Replace('\', '/')
$manifest = $manifest.Replace('../rs_dream_player/', "$corePath/")
$utf8 = New-Object System.Text.UTF8Encoding $false
[IO.File]::WriteAllText((Join-Path $stage 'Cargo.toml'), $manifest, $utf8)

$previousBundle = $env:YTDLP_BUNDLE_DIR
$cargoDir = Join-Path $stage 'build'
$cargoArgs = @('build', '--release', '--locked', '--lib', '--target', $target, '--target-dir', $cargoDir)
try {
    if ($Bundled) {
        $downloads = Join-Path $work 'downloads'
        $tools = Join-Path $stage 'tools'
        $notices = Join-Path $output 'third-party'
        New-Item -ItemType Directory -Force $downloads, $tools, $notices | Out-Null
        $yt = Get-ReleaseAsset 'yt-dlp/yt-dlp' '^yt-dlp\.exe$'
        $deno = Get-ReleaseAsset 'denoland/deno' '^deno-x86_64-pc-windows-msvc\.zip$'
        $ffmpeg = Get-ReleaseAsset 'GyanD/codexffmpeg' '^ffmpeg-[0-9.]+-essentials_build\.zip$'

        Copy-Item -LiteralPath $yt.File -Destination $tools -Force
        Expand-Archive -LiteralPath $deno.File -DestinationPath $tools -Force

        # Extract just the two FFmpeg programs and their license from the ZIP.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($ffmpeg.File)
        try {
            foreach ($name in 'ffmpeg.exe', 'ffprobe.exe', 'LICENSE') {
                $entry = $archive.Entries | Where-Object { $_.Name -eq $name }
                if (-not $entry) { throw "Missing $name in $($ffmpeg.File)" }
                $destination = if ($name -eq 'LICENSE') { Join-Path $notices 'ffmpeg-LICENSE.txt' } else { Join-Path $tools $name }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $true)
            }
        } finally {
            $archive.Dispose()
        }

        Save-Download "https://raw.githubusercontent.com/yt-dlp/yt-dlp/$($yt.Release.tag_name)/LICENSE" (Join-Path $notices 'yt-dlp-LICENSE.txt')
        Save-Download "https://raw.githubusercontent.com/yt-dlp/yt-dlp/$($yt.Release.tag_name)/THIRD_PARTY_LICENSES.txt" (Join-Path $notices 'yt-dlp-THIRD_PARTY_LICENSES.txt')
        Save-Download "https://raw.githubusercontent.com/denoland/deno/$($deno.Release.tag_name)/LICENSE.md" (Join-Path $notices 'deno-LICENSE.md')
        @(
            "yt-dlp: $($yt.Release.html_url)"
            "Deno: $($deno.Release.html_url)"
            "FFmpeg: $($ffmpeg.Release.html_url)"
            "FFmpeg ZIP SHA-256: $($ffmpeg.Asset.digest)"
            'FFmpeg build and source information: https://www.gyan.dev/ffmpeg/builds/'
        ) | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $notices 'sources.txt')

        $hashes = foreach ($name in 'yt-dlp.exe', 'deno.exe', 'ffmpeg.exe', 'ffprobe.exe') {
            (Get-FileHash -LiteralPath (Join-Path $tools $name)).Hash
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes(($hashes -join '')))).Replace('-', '').ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
        [IO.File]::WriteAllText((Join-Path $tools 'bundle-id.txt'), $id, $utf8)
        $env:YTDLP_BUNDLE_DIR = $tools
        $cargoArgs[0] = 'rustc'
        $cargoArgs += @('--features', 'bundled-tools', '--', '-C', 'target-feature=+crt-static')
    }

    Push-Location $stage
    try {
        & cargo @cargoArgs
        if ($LASTEXITCODE -ne 0) { throw "Cargo build failed ($mode)" }
    } finally {
        Pop-Location
    }
    $dll = Join-Path $output 'rs_mod_ytdlp.dll'
    Copy-Item -LiteralPath (Join-Path $cargoDir "$target\release\rs_mod_ytdlp.dll") -Destination $dll -Force
    Write-Output $dll
} finally {
    $env:YTDLP_BUNDLE_DIR = $previousBundle
}
