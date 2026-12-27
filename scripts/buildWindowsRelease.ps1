# SPDX-License-Identifier: GPL-3.0-only
# Invoked in a private git archive. Keep npm ci away from the developer checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDir)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $env:GITHUB_ACTIONS) { throw 'Expected a local Windows build.' }
Set-Location -LiteralPath "$PSScriptRoot/.."
$version = (Get-Content -LiteralPath package.json -Raw | ConvertFrom-Json).version
$env:CSC_IDENTITY_AUTO_DISCOVERY = 'false'
$env:LYRICSADAPTER_TRANSITION = '1'
# A shared compiler can keep analyzer DLLs in this private TEMP locked after exit.
$env:UseSharedCompilation = 'false'
$env:MSBUILDDISABLENODEREUSE = '1'
npm.cmd ci --no-audit --no-fund --prefer-offline
if ($LASTEXITCODE) { throw 'Cannot install locked dependencies.' }
npm.cmd test -- windowsTransition.test.ts nativeMigration.test.ts updater.test.ts updaterAvailability.test.ts releaseDraft.test.ts
if ($LASTEXITCODE) { throw 'Windows transition tests failed.' }
dotnet run --project native/winui3/Tests/Migration -- --preview
if ($LASTEXITCODE) { throw 'Native migration tests failed.' }
& ./native/winui3/Release.ps1 -Tag "v$version" -Repository 'xwsjjctz/LyricsAdapter'
npm.cmd run electron:build:win -- --publish never
if ($LASTEXITCODE) { throw 'NSIS packaging failed.' }
& ./native/winui3/VerifyTransition.ps1 -CheckInstaller
npm.cmd run release:verify -- win
if ($LASTEXITCODE) { throw 'Windows metadata validation failed.' }

$native = 'native/winui3/.artifacts/publish-release'
New-Item -ItemType Directory -Path "$OutputDir/release", "$OutputDir/desktop" | Out-Null
foreach ($file in 'latest.yml', "LyricsAdapter-Setup-$version.exe", "LyricsAdapter-Setup-$version.exe.blockmap") {
    Copy-Item -LiteralPath "release/$file" -Destination "$OutputDir/release"
}
Copy-Item -LiteralPath "$native/installer" -Destination "$OutputDir/desktop/installer" -Recurse
Copy-Item -LiteralPath "$native/LyricsAdapter-win-x64.7z" -Destination "$OutputDir/desktop"
