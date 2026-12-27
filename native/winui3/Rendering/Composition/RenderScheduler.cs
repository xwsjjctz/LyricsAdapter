// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media;
using System.Diagnostics;

namespace LyricsAdapter.WinUI.Rendering;

[Flags]
internal enum RenderDirty
{
    None = 0,
    Library = 1,
    Transport = 2,
    Artwork = 4,
    Lyrics = 8,
    Background = 16,
    Pointer = 32,
    Clock = 64,
    Animation = 128,
    Overlay = 256,
    Content = Library | Transport | Artwork | Lyrics | Background
}

// Only attach to XAML's frame clock while an application draw is pending.
// Every render re-evaluates the next deadline, including when input preempts it.
internal sealed class RenderScheduler : IDisposable
{
    private readonly DispatcherQueueTimer alarm;
    private readonly Action<RenderDirty> render;
    private RenderDirty pending;
    private long earliestFrame;
    private bool listening;

    public RenderScheduler(DispatcherQueue queue, Action<RenderDirty> render)
    {
        this.render = render;
        alarm = queue.CreateTimer();
        alarm.IsRepeating = false;
        alarm.Tick += Wake;
    }

    public void Request(RenderDirty dirty)
    {
        // Input, a media discontinuity or an active sweep always preempts
        // the scheduled deadline, even if the alarm has already fired.
        earliestFrame = 0;
        Enqueue(dirty);
    }

    private void Enqueue(RenderDirty dirty)
    {
        pending |= dirty;
        if (listening) return;
        if (alarm.IsRunning) alarm.Stop();
        listening = true;
        CompositionTarget.Rendering += Frame;
    }

    private void Frame(object? sender, object args)
    {
        // The alarm subscribes a little early. On a fast display the first
        // XAML tick may precede the next meter sample or lyric cue. Avoid
        // polling the media session and traversing the scene on that tick.
        if (earliestFrame != 0 && Stopwatch.GetTimestamp() < earliestFrame) return;
        earliestFrame = 0;
        var work = pending;
        pending = RenderDirty.None;
        render(work);
        if (pending == RenderDirty.None) Detach();
    }

    private void Wake(DispatcherQueueTimer sender, object args) => Enqueue(RenderDirty.Clock);

    public void Schedule(double seconds)
    {
        if (pending != RenderDirty.None || !double.IsFinite(seconds)) return;
        earliestFrame = seconds <= .001 ? 0 : Stopwatch.GetTimestamp() + (long)((seconds - .001) * Stopwatch.Frequency);
        if (seconds < .010) { Enqueue(RenderDirty.Clock); return; }
        // Leave room for the next XAML frame after the dispatcher wakes.
        alarm.Interval = TimeSpan.FromSeconds(seconds - .008);
        alarm.Start();
    }

    private void Detach()
    {
        if (!listening) return;
        listening = false;
        CompositionTarget.Rendering -= Frame;
    }

    public void Stop()
    {
        earliestFrame = 0;
        pending = RenderDirty.None;
        alarm.Stop();
        Detach();
    }

    public void Dispose()
    {
        Stop();
        alarm.Tick -= Wake;
    }
}
