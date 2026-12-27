# SPDX-License-Identifier: GPL-3.0-only
# Windows, .NET 10 and ffmpeg.exe on PATH. Never launch the installed app.
[CmdletBinding()]
param(
    [ValidateSet('Library', 'Wall', 'Marquee', 'Lines', 'Cadence', 'Words', 'Accents', 'Duet', 'Flow', 'Portrait', 'Paused', 'IdleFocus', 'Exercise')]
    [string[]]$Scenes = @('Library', 'Lines', 'Words', 'Flow', 'Exercise'),
    [switch]$Compare,
    [switch]$Gpu
)
$ErrorActionPreference = 'Stop'

function Get-EngineTime($counters, [int]$processId) {
    $data = @($counters | Where-Object {
        $_.InstanceName.StartsWith("pid_${processId}_") -and $_.Status -in 0,1
    })
    if ($data.Count) { ($data | Measure-Object CookedValue -Sum).Sum }
}

function Measure-Renderer([string]$scene, [bool]$legacy) {
    $flags = @('--preview', '--render-stats')
    if ($legacy) { $flags += '--legacy-render' }
    if ($scene -in 'Lines','Cadence','Words','Accents','Duet','Flow','Portrait','IdleFocus') { $flags += '--focus' }
    if ($scene -in 'Flow','Portrait','IdleFocus') { $flags += '--flow' }
    switch ($scene) {
        'Lines' { $flags += '--lines' }
        'Cadence' { $flags += '--lines','--cadence' }
        'Accents' { $flags += '--accents' }
        'Duet' { $flags += '--duet' }
        'Portrait' { $flags += '--portrait' }
        'Wall' { $flags += '--wall' }
        'Paused' { $flags += '--paused' }
        'IdleFocus' { $flags += '--paused' }
        'Marquee' { $flags += '--long-title' }
        'Exercise' { $flags += '--exercise' }
    }
    $app = Start-Process -FilePath "$folder/LyricsAdapter.exe" -ArgumentList $flags -WindowStyle Hidden -PassThru
    $label = "$scene-$(if ($legacy) {'canvas'} else {'layers'})-$($app.Id)"
    $log = Join-Path ([IO.Path]::GetTempPath()) "LyricsAdapter-render-$($app.Id)-$($app.StartTime.ToFileTimeUtc()).csv"
    $samples = @()
    $cpu = $null
    if ($scene -ne 'Exercise') {
        $marker = "$folder/ready-$($app.Id)-$($app.StartTime.ToFileTimeUtc()).txt"
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (!(Test-Path -LiteralPath $marker) -and !$app.HasExited -and $wait.Elapsed.TotalSeconds -lt 20) {
            Start-Sleep -Milliseconds 100
        }
        if ($app.HasExited) {
            $diagnostics = "$folder/startup-$($app.Id).log"
            if (Test-Path -LiteralPath $diagnostics) { Get-Content -LiteralPath $diagnostics | Write-Warning }
            throw "$label exited early ($($app.ExitCode))."
        }
        if (!(Test-Path -LiteralPath $marker)) { throw "$label did not open the test track." }
        Start-Sleep -Seconds 3
        $ready = [double](Get-Content -LiteralPath $marker -Raw)
        $app.Refresh()
        $start = $app.TotalProcessorTime
        $timer = [Diagnostics.Stopwatch]::StartNew()
        if ($Gpu) {
            # Per-engine counters can overlap. Keep DWM separate. Neither
            # number is an overall GPU busy percentage or a power reading.
            $desktop = Get-Process -Name dwm | Where-Object SessionId -eq $app.SessionId | Select-Object -First 1
            $samples = @(Get-Counter '\GPU Engine(*)\Utilization Percentage' -SampleInterval 1 -MaxSamples 8 -ErrorAction SilentlyContinue |
                ForEach-Object {
                    [pscustomobject]@{
                        App = Get-EngineTime $_.CounterSamples $app.Id
                        Desktop = Get-EngineTime $_.CounterSamples $desktop.Id
                    }
                })
            if ($samples.Count) { $samples | Export-Csv -Path "$folder/$label-gpu.csv" }
        }
        if ($timer.Elapsed.TotalSeconds -lt 7) { Start-Sleep -Milliseconds ([int](7000 - $timer.Elapsed.TotalMilliseconds)) }
        $app.Refresh()
        if (!$app.HasExited) {
            $cpu = [math]::Round(($app.TotalProcessorTime - $start).TotalMilliseconds / $timer.Elapsed.TotalSeconds, 1)
        }
    }
    if (!$app.WaitForExit(45000)) { throw "$label timed out." }
    if ($app.ExitCode -ne 0) {
        if ($scene -eq 'Exercise' -and (Test-Path "$folder/exercise-error.log")) {
            Get-Content "$folder/exercise-error.log" | Write-Warning
        }
        throw "$label exited with code $($app.ExitCode)."
    }
    Copy-Item -LiteralPath $log -Destination "$folder/$label.csv"
    $data = @(Import-Csv -LiteralPath $log)
    if (($data | Measure-Object fallbacks -Sum).Sum) { throw "$label unexpected Composition fallback." }
    if ($scene -eq 'Exercise') { Write-Host "$label passed"; return }
    $stable = @($data | Where-Object { [double]$_.time -gt $ready + 3 -and [double]$_.time -lt $ready + 14 })
    $span = ($stable | Measure-Object span -Sum).Sum
    if ($span -lt 8) { throw "$label lacks a stable sample." }
    $report = [ordered]@{ Scene = $label; CpuMsPerSec = $cpu }
    foreach ($field in 'canvas','library','flow','glass','labels','rows','sweeps','callbacks','work_ms') {
        $report[$field] = [math]::Round(($stable | Measure-Object $field -Sum).Sum / $span, 2)
    }
    if ($Gpu) {
        foreach ($key in 'App','Desktop') {
            $avg = ($samples | Where-Object { $null -ne $_.$key } | Measure-Object $key -Average).Average
            if ($null -ne $avg) { $report["${key}Engines"] = [math]::Round($avg, 2) }
        }
    }
    if (!$legacy -and ($report.canvas -gt 0 -or $report.library -gt 0)) {
        throw "$label unexpected steady-state canvas or library repaint. Avoid pointer movement or resizing during sampling."
    }
    if (!$legacy -and $scene -in 'Flow','Portrait' -and ($report.flow -le 0 -or $report.flow -gt 32)) {
        throw "$label unexpected background cadence."
    }
    if ($scene -in 'Words','Flow','Portrait','Duet','Accents' -and $report.sweeps -le 0) { throw "$label missing word highlights." }
    if ($scene -in 'Words','Flow','Portrait' -and ($stable | Where-Object { [int]$_.sweeps -eq 0 })) {
        throw "$label stopped drawing a continuously sung line."
    }
    if (!$legacy -and $scene -eq 'Accents' -and $report.callbacks -gt 0 -and
        !($stable | Where-Object { [int]$_.sweeps -eq 0 })) {
        throw "$label kept painting words through the rest."
    }
    if (!$legacy -and $scene -eq 'Duet' -and $report.sweeps -le $report.callbacks) { throw "$label missing overlapping voices." }
    if (!$legacy -and $scene -in 'Paused','IdleFocus' -and $report.callbacks -gt 0) { throw "$label unexpected idle frames." }
    if (!$legacy -and $scene -in 'Lines','Cadence' -and ($report.rows -le 0 -or $report.sweeps -ne 0)) {
        throw "$label missing line changes or unexpected sweep."
    }
    if (!$legacy -and $scene -in 'Library','Marquee' -and ($report.labels -lt .75 -or $report.labels -gt 1.25)) {
        throw "$label unexpected elapsed-time updates."
    }
    [pscustomobject]$report
}

Push-Location -LiteralPath (Join-Path $PSScriptRoot '../..')
try {
    $folder = Join-Path (Get-Location) '.artifacts/render-check'
    $build = @('LyricsAdapter.WinUI.csproj','-p:Configuration=Release','-p:Platform=x64','-p:SelfContained=false',
        '-p:BuildTaskbar=false','-p:BuildPlugins=false','-p:RenderBenchmark=true')
    dotnet restore @build --locked-mode | Out-Host
    if ($LASTEXITCODE) { throw 'Restore failed.' }
    dotnet build @build --no-restore -o $folder | Out-Host
    if ($LASTEXITCODE) { throw 'Build failed.' }
    ffmpeg.exe -nostdin -loglevel error -y -f lavfi -i 'anullsrc=r=44100:cl=stereo' -t 120 -c:a aac "$folder/render-fixture.m4a"
    if ($LASTEXITCODE) { throw 'Could not generate silence.' }
    $reports = foreach ($scene in $Scenes) {
        if ($Compare -and $scene -ne 'Exercise') { Measure-Renderer $scene $true }
        Measure-Renderer $scene $false
    }
    if ($reports) {
        $reports | Export-Csv -LiteralPath "$folder/summary.csv"
        $reports
    }
} finally { Pop-Location }
