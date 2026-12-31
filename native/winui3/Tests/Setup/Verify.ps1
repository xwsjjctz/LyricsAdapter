# SPDX-License-Identifier: GPL-3.0-only
# Use Windows PowerShell to exercise the packaged .NET Framework launcher.
# Never run the installer or change the machine's installed runtime.
[CmdletBinding()]
param(
    [string]$Setup = "$PSScriptRoot/../../.artifacts/publish/installer/LyricsAdapter-win-x64-Setup.exe",
    [switch]$Download
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
    throw 'Use 64-bit powershell.exe -NoProfile -File Tests/Setup/Verify.ps1'
}
$assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Setup).Path))
$runtime = $assembly.GetType('LyricsAdapter.WinUI.RuntimeDependency', $true)
$flags = [Reflection.BindingFlags]'Static,NonPublic'
$ensure = $runtime.GetMethod('Ensure', $flags)
$counts = @{ probes = 0; installs = 0 }
$install = [Action]{ $counts.installs++ }
$ready = [Func[int]]{ $counts.probes++; return 0 }
$missing = [Func[int]]{ $counts.probes++; return -1 }
$recover = [Func[int]]{ $counts.probes++; return $counts.installs - 1 }
$ensure.Invoke($null, @($ready, $install))
if ($counts.probes -ne 1 -or $counts.installs -ne 0) { throw 'Unexpected download.' }
$ensure.Invoke($null, @($recover, $install))
if ($counts.probes -ne 3 -or $counts.installs -ne 1) { throw 'Missing recheck.' }
try {
    $ensure.Invoke($null, @($missing, $install))
    throw 'Accepted missing runtime.'
} catch {
    if ($_.Exception.GetBaseException().Message -notlike '*0xFFFFFFFF*') { throw }
}
if ($counts.probes -ne 5 -or $counts.installs -ne 2) { throw 'Unexpected retry count.' }
Write-Host 'Passed runtime skip, recovery and failed recheck.'
if (!$Download) { return }

$path = Join-Path ([IO.Path]::GetTempPath()) ("LyricsAdapter-Check-" + [guid]::NewGuid() + '.tmp')
try {
    $runtime.GetMethod('Download', $flags).Invoke($null, @($path.PSObject.BaseObject)).GetAwaiter().GetResult()
    $verify = $runtime.GetMethod('Verify', $flags)
    $stream = [IO.File]::Open($path, 'Open', 'ReadWrite', 'None')
    try {
        $verify.Invoke($null, @($stream))
        $stream.Position = 0
        $stream.WriteByte(0)
        $stream.Position = 0
        try {
            $verify.Invoke($null, @($stream))
            throw 'Accepted corrupt runtime.'
        } catch {
            if ($_.Exception.GetBaseException() -isnot [IO.InvalidDataException]) { throw }
        }
        Write-Host "Verified $($stream.Length) bytes and rejected a modified copy."
    } finally { $stream.Dispose() }
} finally {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}
