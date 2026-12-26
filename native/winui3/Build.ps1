# SPDX-License-Identifier: GPL-3.0-only
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [switch]$Publish,
    [switch]$Run,
    [switch]$Preview,
    [switch]$Focus,
    [switch]$Flow,
    [switch]$Portrait,
    [switch]$NoPlugins,
    [switch]$NoTaskbar
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-PluginRuntime {
    # Use the repository's Node release without changing PATH, nvm, or the
    # Electron installation. Pin the archive as well as the extracted binary.
    $version = (Get-Content -LiteralPath '../../.nvmrc' -Raw).Trim()
    if ($version -ne '24.19.0') { throw 'Update the Node package checksums in Build.ps1 to match .nvmrc.' }
    $archiveHash = '57f71ab3652e797d84acddc79c81cc9ff1c6ddb2a1974cdb83f00fee9bff4c73'
    $binaryHash = '3602f2bb1a10f2cbab4c36886218a33c1ab3db87290e73b033c46c77147d0237'
    $dir = New-Item -ItemType Directory -Force -Path '.artifacts/node'
    $node = Join-Path $dir.FullName 'node.exe'
    if ((Test-Path -LiteralPath $node) -and (Test-Path -LiteralPath (Join-Path $dir.FullName 'LICENSE')) -and
        (Get-FileHash -LiteralPath $node -Algorithm SHA256).Hash -eq $binaryHash) { return }
    $name = "node-v$version-win-x64"
    $file = Join-Path $dir.FullName "$name.zip"
    if (!(Test-Path -LiteralPath $file) -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $archiveHash) {
        Invoke-WebRequest -UseBasicParsing -Uri "https://nodejs.org/dist/v$version/$name.zip" -OutFile $file
    }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $archiveHash) { throw 'Invalid Node archive.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($file)
    try {
        foreach ($part in @('node.exe', 'LICENSE')) {
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile(
                $zip.GetEntry("$name/$part"), (Join-Path $dir.FullName $part), $true)
        }
    } finally { $zip.Dispose() }
    if ((Get-FileHash -LiteralPath $node -Algorithm SHA256).Hash -ne $binaryHash) { throw 'Invalid Node runtime.' }
}

Push-Location -LiteralPath $PSScriptRoot
try {
    if ($Flow -and !$Preview) { throw '-Flow overrides the current setting only in -Preview mode.' }
    if (!$NoPlugins) {
        if (!(Test-Path -LiteralPath '../../node_modules/esbuild/package.json')) {
            throw 'Run npm ci at the repository root, or pass -NoPlugins for a local-only build.'
        }
        Get-PluginRuntime
    }
    $project = 'LyricsAdapter.WinUI.csproj'
    $properties = @('-p:Platform=x64', "-p:BuildPlugins=$(!$NoPlugins)", "-p:BuildTaskbar=$(!$NoTaskbar)",
        "-p:SelfContained=$($Publish.IsPresent)")
    dotnet restore $project --locked-mode @properties
    if ($LASTEXITCODE) { throw 'NuGet restore failed.' }
    if ($Publish) {
        $target = '.artifacts/publish/win-x64'
        dotnet publish $project --configuration $Configuration --no-restore @properties --output $target
    } else {
        $target = "bin/x64/$Configuration/net10.0-windows10.0.26100.0/win-x64"
        dotnet build $project --configuration $Configuration --no-restore @properties
    }
    if ($LASTEXITCODE) { throw 'WinUI build failed.' }
    $app = (Resolve-Path -LiteralPath (Join-Path $target 'LyricsAdapter.WinUI.exe')).Path
    Write-Output $app
    if ($Run) {
        $options = @{ FilePath = $app }
        $flags = @()
        if ($Preview) { $flags += '--preview' }
        if ($Focus) { $flags += '--focus' }
        if ($Flow) { $flags += '--flow' }
        if ($Portrait) { $flags += '--portrait' }
        if ($flags.Count) { $options.ArgumentList = $flags }
        Start-Process @options
    }
} finally { Pop-Location }
