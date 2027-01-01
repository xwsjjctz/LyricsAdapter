# SPDX-License-Identifier: GPL-3.0-only
# Invoked in a private git archive. Keep npm ci away from the developer checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDir)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $env:GITHUB_ACTIONS) { throw 'Expected a local Windows build.' }
Set-Location -LiteralPath "$PSScriptRoot/../.."
$version = (Get-Content -LiteralPath package.json -Raw | ConvertFrom-Json).version
# A shared compiler can keep analyzer DLLs in this private TEMP locked after exit.
$env:UseSharedCompilation = 'false'
$env:MSBUILDDISABLENODEREUSE = '1'
npm.cmd ci --no-audit --no-fund --prefer-offline
if ($LASTEXITCODE) { throw 'Cannot install locked dependencies.' }
dotnet run --project winui3/Tests/Migration -- --preview
if ($LASTEXITCODE) { throw 'Native migration tests failed.' }
& ./winui3/Release.ps1 -Tag "v$version" -Repository 'xwsjjctz/LyricsAdapter'

$native = 'winui3/.artifacts/publish-release'
New-Item -ItemType Directory -Path "$OutputDir/desktop" | Out-Null
Copy-Item -LiteralPath "$native/installer" -Destination "$OutputDir/desktop/installer" -Recurse
