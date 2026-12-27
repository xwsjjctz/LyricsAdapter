# SPDX-License-Identifier: GPL-3.0-only
# Compare the actual Electron payload with what Velopack will install.
[CmdletBinding()]
param(
    [string]$Native = "$PSScriptRoot/.artifacts/publish-release",
    [string]$Bundle = "$PSScriptRoot/../../release/win-unpacked/resources/transition"
)
$ErrorActionPreference = 'Stop'
$version = (Get-Content -LiteralPath "$PSScriptRoot/../../package.json" -Raw | ConvertFrom-Json).version
$manifest = Get-Content -LiteralPath "$Bundle/manifest.json" -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
$feed = Get-Content -LiteralPath "$Native/installer/releases.win.json" -Raw -Encoding utf8 | ConvertFrom-Json
$full = @($feed.Assets | Where-Object { $_.PackageId -ceq 'LyricsAdapter.Desktop' -and $_.Type -eq 'Full' })
$package = "LyricsAdapter.Desktop-$version-full.nupkg"
if ($manifest.version -cne $version -or $full.Count -ne 1 -or $full[0].Version -cne $version -or
    $full[0].FileName -cne $package) { throw 'Electron and native release versions must agree.' }
foreach ($setup in "$Bundle/Setup.exe", "$Native/installer/LyricsAdapter-win-x64-Setup.exe") {
    if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne $manifest.setup) {
        throw 'The embedded and published installers must match.'
    }
}
$zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath "$Native/installer/$package").Path)
try {
    $list = Get-Content -LiteralPath "$Native/win-x64.files.txt" -Encoding utf8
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
