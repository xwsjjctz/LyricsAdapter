# SPDX-License-Identifier: GPL-3.0-only
# Real NSIS installs and shortcuts. Only run on an empty GitHub-hosted Windows VM.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('0.7.3','0.7.4')][string]$Previous)
$ErrorActionPreference = 'Stop'
$local = $env:LOCALAPPDATA
$legacy = "$local/Programs/lyrics-adapter"
$desktop = "$local/LyricsAdapter.Desktop"
$profile = "$local/LyricsAdapter.WinUI3"
$cache = "$local/LyricsAdapter-Smoke"
$version = (Get-Content ./package.json -Raw | ConvertFrom-Json).version
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true' -or !$IsWindows) {
    throw 'Only disposable hosted Windows runners can run this test.'
}
foreach ($dir in "$HOME/.la", "$env:APPDATA/lyrics-adapter", $legacy, $desktop, $profile, $cache) {
    if (Test-Path -LiteralPath $dir) { throw 'Refusing to touch an existing app or profile.' }
}

function Wait-UpgradeStep([string]$Description, [scriptblock]$Ready) {
    Write-Host "Waiting for $Description"
    $deadline = [datetime]::UtcNow.AddMinutes(3)
    do {
        if (& $Ready) { return }
        Start-Sleep -Milliseconds 500
    } while ([datetime]::UtcNow -lt $deadline)
    Get-Process LyricsAdapter -ErrorAction SilentlyContinue | Select-Object Id,Path,MainWindowTitle
    throw "Timed out waiting for $Description"
}

$install = Start-Process -FilePath "$env:RUNNER_TEMP/LyricsAdapter-Setup-$Previous.exe" -ArgumentList '/S' -WindowStyle Hidden -PassThru -Wait
if ($install.ExitCode) { throw "NSIS failed with $($install.ExitCode)" }
$player = "$legacy/LyricsAdapter.exe"
if ((Get-Item $player).VersionInfo.ProductVersion -notin $Previous,"$Previous.0") { throw 'Unexpected old version.' }
$portFile = "$env:RUNNER_TEMP/feed-port.txt"
$server = Start-Process node.exe -ArgumentList @("$PSScriptRoot/fixture.cjs", 'serve', $portFile) -WindowStyle Hidden -PassThru
try {
    Wait-UpgradeStep 'loopback feed' { Test-Path $portFile }
    $port = [int](Get-Content $portFile -Raw)
    @("provider: generic", "url: http://127.0.0.1:$port/", 'updaterCacheDirName: LyricsAdapter-Smoke') |
        Set-Content "$legacy/resources/app-update.yml" -Encoding ascii
    $old = Start-Process -FilePath $player -PassThru -WindowStyle Hidden
    $file = "LyricsAdapter-Setup-$version.exe"
    Wait-UpgradeStep 'Electron automatic download' { Test-Path "$cache/pending/update-info.json" }
    if ((Get-FileHash "$cache/pending/$file").Hash -ne (Get-FileHash "release/$file").Hash) {
        throw 'Electron downloaded an unexpected installer.'
    }
    $old.Refresh()
    if (!$old.CloseMainWindow() -or !$old.WaitForExit(30000)) { throw 'Electron did not exit cleanly.' }
    Wait-UpgradeStep 'NSIS update on exit' {
        (Test-Path "$legacy/resources/transition/manifest.json") -and (Test-Path $player) -and
            (Get-Item $player).VersionInfo.ProductVersion -in $version,"$version.0"
    }
} finally { if (!$server.HasExited) { $server.Kill() } }

# The old client created this SQLite schema. Use deterministic, offline data.
node "$PSScriptRoot/fixture.cjs" seed
if ($LASTEXITCODE) { throw 'Unable to seed the Electron database.' }
$original = (Get-FileHash "$HOME/.la/state.sqlite3").Hash
$marker = "$profile/electron-v1.json"
foreach ($attempt in 1,2) {
    $bridge = Start-Process -FilePath $player -PassThru -WindowStyle Hidden
    Wait-UpgradeStep "WinUI handoff $attempt" { $bridge.HasExited -and (Test-Path $marker) }
    $native = @(Get-Process LyricsAdapter | Where-Object Path -EQ ([IO.Path]::GetFullPath("$desktop/current/LyricsAdapter.exe")))
    if ($bridge.ExitCode -or $native.Count -ne 1 -or !($native[0].MainWindowHandle)) { throw 'Native window did not start.' }
    $id = (Get-Content $marker -Raw | ConvertFrom-Json).backup
    if ($id -notmatch '^[0-9a-f]{32}$' -or ($attempt -eq 2 -and $id -ne $first)) { throw 'Repeated migration.' }
    $first = $id
}
if (!$native[0].CloseMainWindow() -or !$native[0].WaitForExit(30000)) { throw 'WinUI did not exit cleanly.' }
if ((Get-FileHash "$HOME/.la/state.sqlite3").Hash -ne $original) { throw 'Changed the original database.' }
node "$PSScriptRoot/fixture.cjs" verify "$local/LyricsAdapter.Backups/transition-$id/Electron/state.sqlite3"
if ($LASTEXITCODE) { throw 'Incorrect backup or native library.' }
Write-Host "Electron $Previous upgraded to WinUI $version with verified backup and single import."
