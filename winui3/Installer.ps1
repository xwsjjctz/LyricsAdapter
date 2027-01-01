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
if (!$folder.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) -or (Split-Path -Leaf $folder) -ne 'win-x64-system') {
    throw 'Expected the framework-dependent Windows installer payload.'
}
$runtime = ($project.Project.ItemGroup.PackageReference | Where-Object Include -eq 'Microsoft.WindowsAppSDK.Runtime').Version
if ($runtime -notmatch '^\d+\.\d+\.\d+$' -or !(Select-String -LiteralPath "$PSScriptRoot/Setup/RuntimeDependency.cs" -SimpleMatch "Version = `"$runtime`";" -Quiet)) {
    throw 'Update the Microsoft runtime download pin and bootstrap version before packaging.'
}
$id = 'LyricsAdapter.Desktop'
$out = Join-Path (Split-Path -Parent $folder) 'installer'
$work = Join-Path $root "pack-$([guid]::NewGuid())"
$stage = Join-Path $work 'app'
$releases = Join-Path $work 'release'
[void](New-Item -ItemType Directory -Path $stage, $releases)
try {
    $payload = @(Get-Content -LiteralPath $FileList -Encoding UTF8)
    foreach ($name in $payload) {
        if ([IO.Path]::IsPathRooted($name) -or $name -match '(^|[\\/])\.\.([\\/]|$)|\.(pfx|sqlite3?|log|pdb)$') {
            throw "Unexpected publish entry $name"
        }
        $dest = Join-Path $stage $name
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
        [IO.File]::Copy((Join-Path $folder $name), $dest)
    }
    if (Test-Path -LiteralPath "$stage/Microsoft.ui.xaml.dll") { throw 'Unexpected app-local WinUI in installer.' }
    $bootstrap = 'Microsoft.WindowsAppRuntime.Bootstrap.dll'
    foreach ($file in 'LyricsAdapter.exe','Velopack.dll',$bootstrap,'Microsoft.WindowsAppRuntime.Bootstrap.Net.dll','LyricsAdapter.TaskbarHost.exe','Plugins/guest.mjs') {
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
        '--icon', "$PSScriptRoot/../assets/app-icon/icon-win.ico", '--noPortable')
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
    # Verify the full update directly against the staged native files, independently of NSIS.
    $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $releases $full[0].FileName))
    try {
        foreach ($name in $payload) {
            $entry = $archive.GetEntry('lib/app/' + $name.Replace('\', '/'))
            if (!$entry) { throw "Missing file in native update: $name" }
            $stream = $entry.Open()
            try {
                if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath (Join-Path $stage $name)).Hash) {
                    throw "Native update payload mismatch: $name"
                }
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    # The outer launcher runs on the inbox .NET Framework and only downloads
    # the Windows App Runtime if the real x64 bootstrap probe fails.
    $launcher = Join-Path $work 'LyricsAdapter-win-x64-Setup.exe'
    $compiler = "$env:WINDIR/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    # Compress only the outer installer's resources. Never rewrite the signed
    # Velopack bundle or the full/delta packages referenced by the feed.
    $packer = Join-Path $work 'Lzms.exe'
    & $compiler /nologo /target:exe /platform:x64 /optimize+ /define:PACK_TOOL "/out:$packer" "$PSScriptRoot\Setup\Lzms.cs"
    if ($LASTEXITCODE) { throw 'Cannot compile the LZMS packer.' }
    Copy-Item -LiteralPath $setup[0].FullName -Destination "$work\Setup.exe"
    Copy-Item -LiteralPath "$stage\$bootstrap" -Destination $work
    & $packer pack "$work\Setup.exe" "$work\$bootstrap"
    if ($LASTEXITCODE) { throw 'LZMS compression failed.' }
    $assemblyVersion = ($Version -split '-')[0]
    if ($assemblyVersion -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid installer version.' }
    [IO.File]::WriteAllText("$work/Version.cs", "[assembly:System.Reflection.AssemblyFileVersion(`"$assemblyVersion.0`")]")
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 /r:System.Net.Http.dll /r:System.Windows.Forms.dll `
        "/out:$launcher" "/win32icon:$PSScriptRoot\..\assets\app-icon\icon-win.ico" `
        "/resource:$work\Setup.exe.lzms,Setup.exe.lzms" "/resource:$work\$bootstrap.lzms,$bootstrap.lzms" `
        "$PSScriptRoot\Setup\Lzms.cs" `
        "$PSScriptRoot\Setup\Launcher.cs" "$PSScriptRoot\Setup\RuntimeDependency.cs" "$work\Version.cs"
    if ($LASTEXITCODE) { throw 'Cannot compile the Windows App Runtime launcher.' }
    if ($env:VPK_SIGN_PARAMS) {
        $signTool = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin/10.0.26100.0/x64/signtool.exe'
        $signArgs = $env:VPK_SIGN_PARAMS.Split(' ')
        & $signTool sign @signArgs $launcher
        if ($LASTEXITCODE) { throw 'Cannot sign the Windows App Runtime launcher.' }
    }
    & $packer $launcher "$work\Setup.exe" "$work\$bootstrap"
    if ($LASTEXITCODE) { throw 'LZMS installer verification failed.' }
    Write-Host ('Verified LZMS installer: {0:N2} MiB' -f ((Get-Item -LiteralPath $launcher).Length / 1MB))
    [void][IO.Directory]::CreateDirectory($out)
    foreach ($asset in $feed.Assets) {
        Copy-Item -LiteralPath (Join-Path $releases $asset.FileName) -Destination $out -Force
    }
    Copy-Item -LiteralPath $launcher -Destination $out -Force
    [IO.File]::WriteAllText("$out/releases.win.json", ($feed | ConvertTo-Json -Depth 16), [Text.UTF8Encoding]::new($false))
    Write-Host "LyricsAdapter $Version installer and update feed: $out"
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ((Split-Path -Parent $resolved) -eq $root -and (Split-Path -Leaf $resolved) -match '^pack-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
