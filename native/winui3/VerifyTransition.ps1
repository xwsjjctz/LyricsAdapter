# SPDX-License-Identifier: GPL-3.0-only
# Compare the actual Electron payload with what Velopack will install.
[CmdletBinding()]
param(
    [string]$Native = "$PSScriptRoot/.artifacts/publish-release",
    [string]$Bundle = "$PSScriptRoot/../../release/win-unpacked/resources/transition",
    [switch]$CheckInstaller
)
$ErrorActionPreference = 'Stop'
$version = (Get-Content -LiteralPath "$PSScriptRoot/../../package.json" -Raw | ConvertFrom-Json).version
$manifest = Get-Content -LiteralPath "$Bundle/manifest.json" -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
$feed = Get-Content -LiteralPath "$Native/installer/releases.win.json" -Raw -Encoding utf8 | ConvertFrom-Json
$full = @($feed.Assets | Where-Object { $_.PackageId -ceq 'LyricsAdapter.Desktop' -and $_.Type -eq 'Full' })
$package = "LyricsAdapter.Desktop-$version-full.nupkg"
if ($manifest.version -cne $version -or $full.Count -ne 1 -or $full[0].Version -cne $version -or
    $full[0].FileName -cne $package) { throw 'Electron and native release versions must agree.' }
foreach ($asset in $feed.Assets) {
    if ($asset.PackageId -cne 'LyricsAdapter.Desktop' -or $asset.Version -cne $version -or
        $asset.Type -cnotin 'Full','Delta' -or
        $asset.FileName -cne "LyricsAdapter.Desktop-$version-$($asset.Type.ToLowerInvariant()).nupkg") {
        throw 'Unexpected native feed entry.'
    }
    $file = Get-Item -LiteralPath "$Native/installer/$($asset.FileName)"
    if ($file.Length -ne $asset.Size -or (Get-FileHash -LiteralPath $file.FullName).Hash -ne $asset.SHA256) {
        throw "Native update package mismatch: $($asset.FileName)"
    }
}
if ($CheckInstaller) {
    # Verify the compressed NSIS payload, not just electron-builder's staging tree.
    $release = (Get-Item -LiteralPath $Bundle).Parent.Parent.Parent.FullName
    $temp = [IO.Directory]::CreateTempSubdirectory('LyricsAdapter-NSIS-')
    try {
        $z = (Get-Command 7z.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        if (!$z) { $z = "$env:ProgramFiles/7-Zip/7z.exe" }
        & $z e "$release/LyricsAdapter-Setup-$version.exe" '-ir!app-64.7z' "-o$temp" -y
        if ($LASTEXITCODE) { throw 'Cannot read the NSIS installer.' }
        & $z e "$temp/app-64.7z" 'resources/transition/Setup.exe' 'resources/transition/manifest.json' 'locales/en-US.pak' 'locales/zh-CN.pak' "-o$temp" -y
        if ($LASTEXITCODE) { throw 'Cannot extract the transition payload.' }
        foreach ($locale in 'en-US.pak','zh-CN.pak') {
            if (!(Get-Item -LiteralPath "$temp/$locale").Length) { throw "Missing language resources: $locale" }
        }
        foreach ($name in 'manifest.json','Setup.exe') {
            if ((Get-FileHash -LiteralPath "$temp/$name").Hash -ne (Get-FileHash -LiteralPath "$Bundle/$name").Hash) {
                throw "NSIS payload mismatch: $name"
            }
        }
    } finally { $temp.Delete($true) }
}
foreach ($setup in "$Bundle/Setup.exe", "$Native/installer/LyricsAdapter-win-x64-Setup.exe") {
    if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne $manifest.setup) {
        throw 'The embedded and published installers must match.'
    }
}
$zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath "$Native/installer/$package").Path)
try {
    $list = Get-Content -LiteralPath "$Native/win-x64-system.files.txt" -Encoding utf8
    if (!$list.Count -or $list.Count -ne $manifest.files.Count) { throw 'Incomplete native file list.' }
    foreach ($file in $list) {
        $name = $file.Replace('\', '/')
        $entry = $zip.GetEntry("lib/app/$name")
        if (!$entry) { throw "Missing file in native update: $name" }
        $stream = $entry.Open()
        try {
            if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ne $manifest.files[$name]) {
                throw "Native file differs from Electron manifest: $name"
            }
        } finally { $stream.Dispose() }
    }
    Write-Host "Verified Electron handoff to $version ($($list.Count) native files)."
} finally { $zip.Dispose() }
