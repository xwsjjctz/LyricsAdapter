# SPDX-License-Identifier: GPL-3.0-only
# Build Windows assets only. Publication is a separate step on the local PC.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Repository)
$ErrorActionPreference = 'Stop'
$version = (Get-Content "$PSScriptRoot/../package.json" -Raw | ConvertFrom-Json).version
if ($Tag -cne "v$version") { throw 'Release tag and package version differ.' }
$preview = $version.StartsWith('0.') -or $version.Contains('-')
$work = Join-Path ([IO.Path]::GetTempPath()) "native-$([guid]::NewGuid())"
[void][IO.Directory]::CreateDirectory($work)

# Use only a previously published package, never the contents of a draft.
# Public releases require both a full update and a delta for this channel.
$history = gh api "repos/$Repository/releases?per_page=100" | ConvertFrom-Json
if ($LASTEXITCODE) { throw 'Could not check prior native releases.' }
$candidates = $history | Where-Object {
    !$_.draft -and $_.tag_name -match '^v\d+\.\d+\.\d+(-[A-Za-z0-9.-]+)?$' -and
        [semver]$_.tag_name.Substring(1) -lt [semver]$version -and
        $_.assets.name -contains "LyricsAdapter.Desktop-$($_.tag_name.Substring(1))-full.nupkg"
} | Sort-Object { [semver]$_.tag_name.Substring(1) } -Descending
$previous = $candidates | Where-Object { $preview -or !$_.prerelease } | Select-Object -First 1
# The first stable release can offer a delta to existing 0.x users.
# Never offer a preview as an update or use it in place of a stable base.
if (!$preview -and !$previous) {
    $previous = $candidates | Where-Object { $_.tag_name -match '^v0\.' } | Select-Object -First 1
}
$options = @{}
if ($previous) {
    $name = "LyricsAdapter.Desktop-$($previous.tag_name.Substring(1))-full.nupkg"
    $asset = $previous.assets | Where-Object name -ceq $name
    if ($asset.digest -match '^sha256:[a-fA-F0-9]{64}$') {
        gh release download $previous.tag_name --repo $Repository --pattern $name --dir $work
        if ($LASTEXITCODE) { throw 'Failed to fetch the previous full update.' }
        $options.PreviousPackage = Join-Path $work $name
        $hash = (Get-FileHash -LiteralPath $options.PreviousPackage -Algorithm SHA256).Hash
        if ("sha256:$hash" -ne $asset.digest) { throw 'Previous release checksum mismatch.' }
    }
}
$env:GH_TOKEN = $null
if (!$options.PreviousPackage) { throw 'A verified previous full package is required to publish a Windows delta.' }
# GitHub generates the full changelog when staging the draft.
$notes = "$PSScriptRoot/../.github/release-notes/$Tag.md"
if (Test-Path -LiteralPath $notes) { $options.ReleaseNotes = $notes }

# Windows hosted runners are disposable. Select the certificate by thumbprint
# so neither the password nor the private key appears in vpk command lines.
if ($env:WIN_SIGN_PFX -or $env:WIN_SIGN_PASSWORD) {
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'PFX import is limited to disposable hosted runners.' }
    if (!$env:WIN_SIGN_PFX -or !$env:WIN_SIGN_PASSWORD) { throw 'Incomplete Windows signing configuration.' }
    $pfx = Join-Path $work 'sign.pfx'
    try {
        [IO.File]::WriteAllBytes($pfx, [Convert]::FromBase64String($env:WIN_SIGN_PFX))
        $password = ConvertTo-SecureString $env:WIN_SIGN_PASSWORD -AsPlainText -Force
        $cert = Import-PfxCertificate -FilePath $pfx -CertStoreLocation Cert:\CurrentUser\My -Password $password
        if (!$cert.HasPrivateKey) { throw 'Signing certificate has no private key.' }
        $env:VPK_SIGN_PARAMS = "/sha1 $($cert.Thumbprint) /fd SHA256 /tr http://timestamp.digicert.com /td SHA256"
    } finally {
        $env:WIN_SIGN_PFX = $env:WIN_SIGN_PASSWORD = $null
        if (Test-Path -LiteralPath $pfx) { Remove-Item -LiteralPath $pfx -Force }
    }
} else {
    Write-Host '::warning::Building unsigned Windows native packages.'
}

& "$PSScriptRoot/Build.ps1" -Installer -PublishLabel release @options
$feed = Get-Content -LiteralPath "$PSScriptRoot/.artifacts/publish-release/installer/releases.win.json" -Raw | ConvertFrom-Json
if (@($feed.Assets | Where-Object Type -eq 'Delta').Count -ne 1) { throw 'Missing Windows delta update.' }
if ($env:VPK_SIGN_PARAMS) {
    $signature = Get-AuthenticodeSignature "$PSScriptRoot/.artifacts/publish-release/installer/LyricsAdapter-win-x64-Setup.exe"
    if ($signature.Status -ne 'Valid') { throw 'Installer signature verification failed.' }
}
