# SPDX-License-Identifier: GPL-3.0-only
# Builds assets in the Windows Actions job. Publication belongs to release.yml.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Repository)
$ErrorActionPreference = 'Stop'
$version = (Get-Content "$PSScriptRoot/../../package.json" -Raw | ConvertFrom-Json).version
if ($Tag -cne "v$version") { throw 'Release tag and package version differ.' }
$preview = $version.StartsWith('0.') -or $version.Contains('-')
$work = Join-Path $env:RUNNER_TEMP "native-$([guid]::NewGuid())"
[void][IO.Directory]::CreateDirectory($work)

# Use only a previously published package, never the contents of a draft.
# On the first native release (or without an eligible base) vpk emits a full update.
$history = gh api "repos/$Repository/releases?per_page=100" | ConvertFrom-Json
if ($LASTEXITCODE) { throw 'Could not check prior native releases.' }
$previous = $history | Where-Object {
    !$_.draft -and ($preview -or !$_.prerelease) -and $_.tag_name -match '^v\d+\.\d+\.\d+(-[A-Za-z0-9.-]+)?$' -and
        [semver]$_.tag_name.Substring(1) -lt [semver]$version -and
        $_.assets.name -contains "LyricsAdapter.Desktop-$($_.tag_name.Substring(1))-full.nupkg"
} | Sort-Object { [semver]$_.tag_name.Substring(1) } -Descending | Select-Object -First 1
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
$notes = gh api "repos/$Repository/releases/generate-notes" -f "tag_name=$Tag" -f "target_commitish=$env:GITHUB_SHA" --jq .body
if ($LASTEXITCODE) { throw 'Failed to generate native release notes.' }
$env:GH_TOKEN = $null
if ($notes) {
    $options.ReleaseNotes = Join-Path $work 'notes.md'
    Set-Content -LiteralPath $options.ReleaseNotes -Value $notes -Encoding utf8
}

# Windows hosted runners are disposable. Select the certificate by thumbprint
# so neither the password nor the private key appears in vpk command lines.
if ($env:WIN_SIGN_PFX -or $env:WIN_SIGN_PASSWORD) {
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

& "$PSScriptRoot/Build.ps1" -Installer -Archive 7z -PublishLabel release @options
if ($env:VPK_SIGN_PARAMS) {
    $signature = Get-AuthenticodeSignature "$PSScriptRoot/.artifacts/publish-release/installer/LyricsAdapter-win-x64-Setup.exe"
    if ($signature.Status -ne 'Valid') { throw 'Installer signature verification failed.' }
}
