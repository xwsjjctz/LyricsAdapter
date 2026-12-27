# SPDX-License-Identifier: GPL-3.0-only
# Real NSIS installs and shortcuts. Only run on an empty GitHub-hosted Windows VM.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('0.7.3','0.7.4')][string]$Previous)
$ErrorActionPreference = 'Stop'
$local = $env:LOCALAPPDATA
$legacy = Join-Path $local 'Programs\lyrics-adapter'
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
    Get-Process LyricsAdapter -ErrorAction SilentlyContinue | Format-Table Id,Path,MainWindowTitle | Out-Host
    # Release inherited log handles if a modal warning is holding the VM open.
    Get-Process LyricsAdapter -ErrorAction SilentlyContinue | Where-Object Path -eq $player | Stop-Process -Force
    foreach ($path in "$profile/diagnostics.log","$desktop/Velopack.log","$desktop/packages/Velopack.log") {
        if (Test-Path $path) { Get-Content $path -Tail 12 | Out-Host }
    }
    Get-WinEvent -FilterHashtable @{LogName='Application'; Id=1000,1026; StartTime=(Get-Date).AddMinutes(-10)} -ErrorAction SilentlyContinue |
        Where-Object Message -Match 'LyricsAdapter.exe' | Select-Object -First 2 -ExpandProperty Message | Out-Host
    throw "Timed out waiting for $Description"
}

# The player is the interactive subject of this test. Hiding its first window
# prevents CloseMainWindow from delivering WM_CLOSE and flushing renderer state.
function Open-TestPlayer([string]$Argument = '') {
    $start = [Diagnostics.ProcessStartInfo]::new($player)
    $start.WorkingDirectory = $legacy
    $start.ArgumentList.Add('--enable-logging=file')
    $start.ArgumentList.Add("--log-file=$env:RUNNER_TEMP\electron-smoke.log")
    if ($Previous -eq '0.7.3') {
        $start.ArgumentList.Add('--disable-webgl')
        $start.ArgumentList.Add('--disable-accelerated-2d-canvas')
    } else {
        $start.ArgumentList.Add('--disable-audio-output')
    }
    if ($Argument) { $start.ArgumentList.Add($Argument) }
    return [Diagnostics.Process]::Start($start)
}

function Close-TestPlayer([Diagnostics.Process]$PlayerProcess) {
    Wait-UpgradeStep 'player window ready for normal close' {
        $PlayerProcess.Refresh()
        if ($PlayerProcess.HasExited) { throw "Unexpected early exit: $($PlayerProcess.ExitCode)" }
        $PlayerProcess.MainWindowHandle -ne 0 -and $PlayerProcess.CloseMainWindow()
    }
    if (!$PlayerProcess.WaitForExit(30000)) { throw 'Player did not exit cleanly after WM_CLOSE.' }
}

$install = Start-Process -FilePath "$env:RUNNER_TEMP/LyricsAdapter-Setup-$Previous.exe" -ArgumentList '/S','/currentuser',"/D=$legacy" -WindowStyle Hidden -PassThru -Wait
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
    node "$PSScriptRoot/fixture.cjs" seed
    if ($LASTEXITCODE) { throw 'Unable to seed the legacy library.' }
    $old = Open-TestPlayer
    $children = @{}
    $until = [datetime]::UtcNow.AddSeconds(3)
    while ([datetime]::UtcNow -lt $until) {
        foreach ($child in Get-Process LyricsAdapter -ErrorAction SilentlyContinue) {
            if (!$children.ContainsKey($child.Id) -and !$child.HasExited) {
                try {
                    [void]$child.Handle
                    $children[$child.Id] = $child
                } catch {}
            }
        }
        Start-Sleep -Milliseconds 25
    }
    foreach ($child in $children.Values) {
        if ($child.HasExited) { Write-Host ('Player process {0} exited with 0x{1:X8}' -f $child.Id, $child.ExitCode) }
    }
    $file = "LyricsAdapter-Setup-$version.exe"
    Wait-UpgradeStep 'Electron automatic download' { Test-Path "$cache/pending/update-info.json" }
    if ((Get-FileHash "$cache/pending/$file").Hash -ne (Get-FileHash "release/$file").Hash) {
        throw 'Electron downloaded an unexpected installer.'
    }
    node "$PSScriptRoot/fixture.cjs" legacy
    if ($LASTEXITCODE) { throw 'The old player did not load the fixture.' }
    Close-TestPlayer $old
    Wait-UpgradeStep 'NSIS update on exit' {
        (Test-Path "$legacy/resources/transition/manifest.json") -and (Test-Path $player) -and
            (Get-Item $player).VersionInfo.ProductVersion -in $version,"$version.0"
    }
} finally { if (!$server.HasExited) { $server.Kill() } }

node "$PSScriptRoot/fixture.cjs" legacy
if ($LASTEXITCODE) { throw 'The update lost the old library.' }
$original = (Get-FileHash "$HOME/.la/state.sqlite3").Hash
$marker = "$profile/electron-v1.json"
function Open-ThroughElectron([string]$Step) {
    $bridge = Open-TestPlayer
    Wait-UpgradeStep "WinUI handoff $Step" { $bridge.HasExited -and (Test-Path $marker) }
    $native = @(Get-Process LyricsAdapter | Where-Object Path -EQ ([IO.Path]::GetFullPath("$desktop/current/LyricsAdapter.exe")))
    if ($bridge.ExitCode -or $native.Count -ne 1 -or !($native[0].MainWindowHandle)) { throw 'Native window did not start.' }
    return $native[0]
}
function Close-CheckLibrary([Diagnostics.Process]$Process) {
    Close-TestPlayer $Process
    if ((Get-FileHash "$HOME/.la/state.sqlite3").Hash -ne $original) { throw 'Changed the original database.' }
    if ((Get-Content $marker -Raw | ConvertFrom-Json).backup -ne $id) { throw 'Repeated migration.' }
    node "$PSScriptRoot/fixture.cjs" verify "$local/LyricsAdapter.Backups/transition-$id/Electron/state.sqlite3"
    if ($LASTEXITCODE) { throw 'Incorrect backup or native library.' }
}
$first = Open-ThroughElectron 'first launch'
$id = (Get-Content $marker -Raw | ConvertFrom-Json).backup
if ($id -notmatch '^[0-9a-f]{32}$') { throw 'Missing migration receipt.' }
if ((Open-ThroughElectron 'second launch').Id -ne $first.Id) { throw 'Expected one native process.' }
Close-CheckLibrary $first
Write-Host "Electron $Previous upgraded to WinUI $version with verified backup and single import."

if ($Previous -eq '0.7.4') {
    # Build a disposable next patch on this VM only. It is never an Actions
    # artifact, a candidate for publication or a change to package.json.
    $basePackage = "$desktop/packages/LyricsAdapter.Desktop-$version-full.nupkg"
    & "$PSScriptRoot/../../Build.ps1" -Installer -PreviousPackage $basePackage -RehearseNextUpdate
    $feed = "$PSScriptRoot/../../.artifacts/publish-rehearsal-next/installer"
    $assets = (Get-Content "$feed/releases.win.json" -Raw | ConvertFrom-Json).Assets
    $full = $assets | Where-Object Type -eq Full
    if (!($assets | Where-Object Type -eq Delta) -or !$full) { throw 'Missing full or delta update.' }
    $project = [xml](Get-Content "$PSScriptRoot/../../LyricsAdapter.WinUI.csproj" -Raw)
    $sdk = ($project.Project.ItemGroup.PackageReference | Where-Object Include -eq 'Velopack').Version
    dotnet publish "$PSScriptRoot/StageUpdate.csproj" -c Release "-p:VelopackVersion=$sdk" -o "$env:RUNNER_TEMP/probe"
    if ($LASTEXITCODE) { throw 'Cannot build the local feed probe.' }
    $probe = "$desktop/current/StageUpdate.exe"
    Copy-Item -LiteralPath "$env:RUNNER_TEMP/probe/StageUpdate.exe" -Destination $probe
    & $probe $feed $full.Version
    if ($LASTEXITCODE) { throw 'Failed to stage the native delta.' }
    # The bridge must receive a first frame, then WinUI must apply on exit.
    Close-CheckLibrary (Open-ThroughElectron 'pending update')
    Wait-UpgradeStep 'Velopack application on exit' {
        $manifest = "$desktop/current/sq.version"
        (Test-Path $manifest) -and (Get-Content $manifest -Raw).Contains("<version>$($full.Version)</version>")
    }
    $expected = "$PSScriptRoot/../../.artifacts/publish-rehearsal-next/win-x64"
    foreach ($name in Get-Content "$expected.files.txt") {
        if ((Get-FileHash "$expected/$name").Hash -ne (Get-FileHash "$desktop/current/$name").Hash) {
            throw "Installed update mismatch: $name"
        }
    }
    $updated = Open-ThroughElectron 'updated native player'
    if (!$updated.MainModule.FileVersionInfo.ProductVersion.StartsWith($full.Version)) { throw 'Wrong version after restart.' }
    Close-CheckLibrary $updated
    Write-Host "WinUI $version updated to $($full.Version). Library and original backup verified."
}

# Explicit rollback opens the legacy profile. It must not reopen or overwrite WinUI.
$nativeHash = (Get-FileHash "$profile/library.sqlite").Hash
$rollback = Open-TestPlayer '--electron'
Wait-UpgradeStep 'restored Electron window' { $rollback.Refresh(); $rollback.MainWindowHandle -ne 0 }
Start-Sleep -Seconds 5
Close-TestPlayer $rollback
if ((Get-FileHash "$profile/library.sqlite").Hash -ne $nativeHash) { throw 'Rollback changed WinUI data.' }
Write-Host 'Explicit Electron rollback preserved the native database.'
if (Test-Path "$env:RUNNER_TEMP/electron-smoke.log") {
    Select-String -Path "$env:RUNNER_TEMP/electron-smoke.log" -Pattern 'FATAL|renderer process|crash|exception' |
        Select-Object -Last 8 -ExpandProperty Line
}
