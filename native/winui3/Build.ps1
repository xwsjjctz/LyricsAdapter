# SPDX-License-Identifier: GPL-3.0-only
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [switch]$Publish,
    [switch]$Installer,
    [switch]$RehearseNextUpdate,
    [string]$PreviousPackage,
    [string]$ReleaseNotes,
    [switch]$SystemWinUI,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]*$')][string]$PublishLabel,
    [ValidateSet('zip', '7z', 'both')][string]$Archive,
    [switch]$Run,
    [switch]$Preview,
    [switch]$Focus,
    [switch]$Flow,
    [switch]$Portrait,
    [switch]$Switcher,
    [switch]$NoPlugins,
    [switch]$NoTaskbar
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function New-WinUIArchive([string]$Folder, [string]$FileList, [string]$Format) {
    # Use MSBuild's precise publish list. Files from a different build (or a
    # local profile a developer placed here) never enter the distribution.
    $dir = Split-Path -Parent $Folder
    $out = Join-Path $dir "LyricsAdapter-$(Split-Path -Leaf $Folder).$Format"
    $temp = Join-Path $dir "$([guid]::NewGuid()).$Format"
    try {
        if ($Format -eq 'zip') {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [IO.Compression.ZipFile]::Open($temp, [IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($file in (Get-Content -LiteralPath $FileList -Encoding UTF8)) {
                    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                        $zip, (Join-Path $Folder $file), $file.Replace('\', '/'), [IO.Compression.CompressionLevel]::Optimal)
                }
            } finally { $zip.Dispose() }
        } else {
            $tool = Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            $exe = if ($tool) { $tool.Source } else { Join-Path $env:ProgramFiles '7-Zip\7z.exe' }
            if (!(Test-Path -LiteralPath $exe)) { throw 'Install 7-Zip or use -Archive zip.' }
            Push-Location -LiteralPath $Folder
            try {
                & $exe a -t7z -mx=9 -md=64m -ms=on -mmt=2 -bsp0 -scsUTF-8 $temp "@$FileList"
                if ($LASTEXITCODE) { throw '7-Zip packaging failed.' }
            } finally { Pop-Location }
        }
        Move-Item -LiteralPath $temp -Destination $out -Force
        Write-Host ('{0}  {1:N2} MiB' -f $out, ((Get-Item -LiteralPath $out).Length / 1MB))
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

if ($Installer -and ($SystemWinUI -or $NoTaskbar -or $NoPlugins -or $Configuration -ne 'Release')) {
    throw 'The installer requires the complete self-contained Release build.'
}
if (($PreviousPackage -or $ReleaseNotes) -and !$Installer) { throw 'Use -Installer to generate an update.' }
if ($PreviousPackage) { $PreviousPackage = (Resolve-Path -LiteralPath $PreviousPackage).Path }
if ($ReleaseNotes) { $ReleaseNotes = (Resolve-Path -LiteralPath $ReleaseNotes).Path }
Push-Location -LiteralPath $PSScriptRoot
try {
    if ($Archive -or $Installer) { $Publish = $true }
    if ($Flow -and !$Preview) { throw '-Flow overrides the current setting only in -Preview mode.' }
    if (!$NoPlugins) {
        if (!(Test-Path -LiteralPath '../../node_modules/esbuild/package.json')) {
            throw 'Run npm ci at the repository root, or pass -NoPlugins for a local-only build.'
        }
        if (!(Get-Command node -CommandType Application -ErrorAction SilentlyContinue)) {
            throw 'Install Node.js for build tooling or use -NoPlugins.'
        }
    }
    $project = 'LyricsAdapter.WinUI.csproj'
    $version = (Get-Content -LiteralPath '../../package.json' -Raw -Encoding UTF8 | ConvertFrom-Json).version
    if ($RehearseNextUpdate) {
        if (!$Installer -or !$PreviousPackage -or $PublishLabel -or $Run) {
            throw 'Update rehearsal requires -Installer and -PreviousPackage with isolated output.'
        }
        $PublishLabel = 'rehearsal-next'
        $base = [semver]$version
        $version = "$($base.Major).$($base.Minor).$($base.Patch + 1)"
    }
    $properties = @('-p:Platform=x64', "-p:Version=$version", "-p:BuildPlugins=$(!$NoPlugins)", "-p:BuildTaskbar=$(!$NoTaskbar)",
        "-p:SelfContained=$($Publish.IsPresent)", "-p:Configuration=$Configuration",
        "-p:WindowsAppSDKSelfContained=$(!$SystemWinUI)")
    dotnet restore $project --locked-mode @properties
    if ($LASTEXITCODE) { throw 'NuGet restore failed.' }
    if ($Publish) {
        $root = if ($PublishLabel) { ".artifacts/publish-$PublishLabel" } else { '.artifacts/publish' }
        $target = if ($SystemWinUI) { "$root/win-x64-system" } else { "$root/win-x64" }
        # A running unpackaged app locks its assemblies but not its shaders.
        # Stop before publishing a mixture of old assemblies and new resources.
        foreach ($name in 'LyricsAdapter.exe', 'LyricsAdapter.WinUI.exe') {
            $existing = Join-Path $PSScriptRoot "$target/$name"
            if (!(Test-Path -LiteralPath $existing)) { continue }
            try {
                [IO.File]::Open($existing, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::Read).Dispose()
            } catch {
                throw "The output is in use or read-only. Choose a different -PublishLabel to publish alongside it. $existing"
            }
        }
        $fileList = Join-Path $PSScriptRoot "$target.files.txt"
        dotnet publish $project --no-restore @properties --output $target "-p:WinUIFileList=$fileList"
    } else {
        $variant = if ($SystemWinUI) { 'system-winui/' } else { '' }
        $target = "bin/x64/$Configuration/$($variant)net10.0-windows10.0.26100.0/win-x64"
        dotnet build $project --no-restore @properties
    }
    if ($LASTEXITCODE) { throw 'WinUI build failed.' }
    $app = (Resolve-Path -LiteralPath (Join-Path $target 'LyricsAdapter.exe')).Path
    if ($Publish) {
        $folder = Split-Path -Parent $app
        $files = Get-Content -LiteralPath $fileList -Encoding UTF8
        $size = ($files | ForEach-Object { (Get-Item -LiteralPath (Join-Path $folder $_)).Length } | Measure-Object -Sum).Sum
        Write-Host ('{0} files, {1:N2} MiB' -f $files.Count, ($size / 1MB))
        foreach ($format in @('zip', '7z')) {
            if ($Archive -in @($format, 'both')) { New-WinUIArchive $folder $fileList $format }
        }
        if ($Installer) {
            & "$PSScriptRoot/Installer.ps1" -Version $version -Folder $folder -FileList $fileList `
                -PreviousPackage $PreviousPackage -ReleaseNotes $ReleaseNotes
        }
    }
    Write-Output $app
    if ($Run) {
        $options = @{ FilePath = $app }
        $flags = @()
        if ($Preview) { $flags += '--preview' }
        if ($Focus) { $flags += '--focus' }
        if ($Flow) { $flags += '--flow' }
        if ($Portrait) { $flags += '--portrait' }
        if ($Preview -and $Switcher) { $flags += '--switcher' }
        if ($flags.Count) { $options.ArgumentList = $flags }
        Start-Process @options
    }
} finally { Pop-Location }
