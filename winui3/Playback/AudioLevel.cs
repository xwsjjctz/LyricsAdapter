// SPDX-License-Identifier: GPL-3.0-only
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using System.Diagnostics;

namespace LyricsAdapter.WinUI.Playback;

// Query the peak meter for our own render session. There is no capture
// endpoint, loopback stream or second decoder. Keep COM off the UI thread.
internal sealed class AudioLevel : IDisposable
{
    private Task? worker;
    private long lastRequest;
    private volatile bool stopped;
    private volatile float peak;
    private float level;
    public float Read(bool playing, float dt)
    {
        if (playing)
        {
            Volatile.Write(ref lastRequest, Stopwatch.GetTimestamp());
            if (worker == null || worker.IsCompleted) worker = Task.Run(Observe);
        }
        float target = playing ? peak : 0;
        level += (target - level) * (1 - MathF.Exp(-dt * (target > level ? 16 : 5)));
        return level;
    }
    private bool Needed => !stopped && Stopwatch.GetElapsedTime(Volatile.Read(ref lastRequest)).TotalSeconds < 1.25;
    private async Task Observe()
    {
        while (Needed)
        {
            try
            {
                using var devices = new MMDeviceEnumerator();
                using var output = devices.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
                var sessions = output.AudioSessionManager.Sessions;
                for (int i = 0; i < sessions.Count; i++)
                {
                    using var session = sessions[i];
                    if (session.GetProcessID != Environment.ProcessId) continue;
                    var meter = session.AudioMeterInformation;
                    var max = .012f;
                    while (Needed && session.State == AudioSessionState.AudioSessionStateActive)
                    {
                        float sample = meter.MasterPeakValue;
                        max = MathF.Max(.002f, MathF.Max(max * .996f, sample));
                        peak = Math.Clamp(sample / max, 0, 1);
                        await Task.Delay(33).ConfigureAwait(false);
                    }
                    peak = 0;
                }
            }
            catch (Exception) { peak = 0; } // Devices may be removed during playback.
            if (Needed) await Task.Delay(950).ConfigureAwait(false);
        }
    }
    public void Dispose() => stopped = true;
}
