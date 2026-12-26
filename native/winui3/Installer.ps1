# SPDX-License-Identifier: GPL-3.0-only
# Called by Build.ps1 after dotnet publish. Stage only the MSBuild outputs.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$FileList,
    [string]$PreviousPackage,
    [string]$ReleaseNotes
)
$ErrorActionPreference = 'Stop'
$project = [xml](Get-Content -LiteralPath "$PSScriptRoot/LyricsAdapter.WinUI.csproj" -Raw)
$sdk = ($project.Project.ItemGroup.PackageReference | Where-Object Include -eq 'Velopack').Version
if ($sdk -notmatch '^\d+\.\d+\.\d+$') { throw 'Expected a pinned Velopack version.' }
$tools = Join-Path $PSScriptRoot ".artifacts/vpk-$sdk"
$vpk = Join-Path $tools 'vpk.exe'
if (!(Test-Path -LiteralPath $vpk)) {
    dotnet tool install vpk --version $sdk --tool-path $tools --source https://api.nuget.org/v3/index.json
    if ($LASTEXITCODE) { throw 'Failed to install vpk.' }
}

$root = (Resolve-Path -LiteralPath "$PSScriptRoot/.artifacts").Path
$folder = (Resolve-Path -LiteralPath $Folder).Path
if (!$folder.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) -or (Split-Path -Leaf $folder) -ne 'win-x64') {
    throw 'Expected a self-contained Windows publish folder.'
}
$id = 'LyricsAdapter.Desktop'
$out = Join-Path (Split-Path -Parent $folder) 'installer'
$work = Join-Path $root "pack-$([guid]::NewGuid())"
$stage = Join-Path $work 'app'
$releases = Join-Path $work 'release'
[void](New-Item -ItemType Directory -Path $stage, $releases)
try {
    foreach ($name in (Get-Content -LiteralPath $FileList -Encoding UTF8)) {
        if ([IO.Path]::IsPathRooted($name) -or $name -match '(^|[\\/])\.\.([\\/]|$)|\.(pfx|sqlite3?|log|pdb)$') {
            throw "Unexpected publish entry $name"
        }
        $dest = Join-Path $stage $name
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
        [IO.File]::Copy((Join-Path $folder $name), $dest)
    }
    foreach ($file in 'LyricsAdapter.exe','Velopack.dll','Microsoft.ui.xaml.dll','LyricsAdapter.TaskbarHost.exe','Plugins/guest.mjs') {
        if (!(Test-Path -LiteralPath (Join-Path $stage $file))) { throw "Missing $file" }
    }
    if ($PreviousPackage) {
        if ((Split-Path -Leaf $PreviousPackage) -notlike "$id-*-full.nupkg") { throw 'Expected a previous native full package.' }
        Copy-Item -LiteralPath $PreviousPackage -Destination $releases
    }
    # Put the shortcut in the publisher subfolder so it can coexist with Electron.
    $pack = @('pack', '--packId', $id, '--packVersion', $Version, '--packDir', $stage,
        '--outputDir', $releases, '--channel', 'win', '--runtime', 'win-x64', '--mainExe', 'LyricsAdapter.exe',
        '--packTitle', 'LyricsAdapter', '--packAuthors', 'xwsjjctz', '--shortcuts', 'StartMenu',
        '--icon', "$PSScriptRoot/../../assets/app-icon/icon-win.ico", '--noPortable')
    if ($ReleaseNotes) { $pack += @('--releaseNotes', $ReleaseNotes) }
    & $vpk @pack
    if ($LASTEXITCODE) { throw 'Velopack packaging failed.' }

    $setup = @(Get-ChildItem -LiteralPath $releases -File -Filter '*-Setup.exe')
    $feed = Get-Content -LiteralPath "$releases/releases.win.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    # GithubSource merges the feeds of multiple releases. Each feed must point
    # only at assets that exist on that release, even when a delta was built.
    $feed.Assets = @($feed.Assets | Where-Object { $_.PackageId -ceq $id -and $_.Version -ceq $Version })
    $full = @($feed.Assets | Where-Object Type -eq 'Full')
    if ($setup.Count -ne 1 -or $full.Count -ne 1) { throw 'Missing native installer or full update.' }
    foreach ($asset in $feed.Assets) {
        $file = $asset.FileName
        if ($file -ne [IO.Path]::GetFileName($file) -or $file -notlike "$id-*.nupkg") { throw "Unexpected package $file" }
        $package = Get-Item -LiteralPath (Join-Path $releases $file)
        if ($package.Length -ne $asset.Size -or (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash -ne $asset.SHA256) {
            throw "Package verification failed for $file"
        }
    }
    [void][IO.Directory]::CreateDirectory($out)
    foreach ($asset in $feed.Assets) {
        Copy-Item -LiteralPath (Join-Path $releases $asset.FileName) -Destination $out -Force
    }
    Copy-Item -LiteralPath $setup[0].FullName -Destination "$out/LyricsAdapter-win-x64-Setup.exe" -Force
    [IO.File]::WriteAllText("$out/releases.win.json", ($feed | ConvertTo-Json -Depth 16), [Text.UTF8Encoding]::new($false))
    Write-Host "LyricsAdapter $Version installer and update feed: $out"
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ((Split-Path -Parent $resolved) -eq $root -and (Split-Path -Leaf $resolved) -match '^pack-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
