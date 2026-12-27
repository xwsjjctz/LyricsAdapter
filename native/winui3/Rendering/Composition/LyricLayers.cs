// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class LyricStage
{
    private LyricViewport? viewport;
    private Frame lastFrame;
    private LyricInterlude? interlude;
    public double NextWake { get; private set; }
    private double motionUntil;
    public bool Moving(double time) => time < motionUntil;

    public void Compose(CompositionHost host, CanvasRenderTarget metrics, Layout layout, Captions doc,
        Preferences prefs, int position, int seek, bool playing, bool clockReady, double rate, bool reduced,
        double now, float dt, float controls, Point cursor)
    {
        NextWake = double.PositiveInfinity;
        motionUntil = 0;
        if (!Prepare(metrics, layout, doc, prefs, position, seek, playing, clockReady, reduced, now, dt, true, out var frame))
        {
            ReleaseLayers();
            return;
        }
        var (padding, width, active, top, reveal, _, jump) = frame;
        lastFrame = frame;
        Rect view = layout.Lyrics;
        viewport ??= new(host, view);
        viewport.Fade(layout, reveal, controls);
        if (Browsing) NextWake = followAt;
        int due = timeline.Next(firstRow + active);
        if (focusEnd > position) due = Min(due, focusEnd);
        if (interlude != null && (rest is not { } cue || !interlude.Matches(cue, rate, seek, position)))
        {
            interlude.Dispose();
            interlude = null;
        }
        if (rest is { } gap)
        {
            due = Min(due, gap.End);
            interlude ??= new(host, viewport.Rows, gap, position, rate, seek);
        }
        var motion = Browsing ? LyricMotion.Browse : followMotion;
        float x = view.X() + padding;
        float side = prefs.FontSize * .32f;
        bool highlighted = false;
        double releaseAt = 0;
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            float target = top + row.Top;
            bool hot = row.Hot;
            float scale = ScaleAt(row, playing);
            bool outside = target > view.Bottom + 160 || target + row.Height < view.Y - 160;
            if (outside && (jump || row.Visual == null || row.Visual.Y(now) > view.Bottom + 24 ||
                row.Visual.Y(now) + row.Height < view.Y - 24))
            {
                row.ReleaseVisual();
                if (row.Blur != null) row.DropBlur();
                row.Offset = target; row.Velocity = 0; row.Scale = scale; row.Light = hot ? 1 : 0;
                continue;
            }

            double delay = Browsing ? 0 : Max(0, changedAt + row.Delay - now);
            bool snap = jump || Abs(row.Offset - target) > 2 * view.Height;
            if (snap) row.Offset = target;
            var visual = row.Visual ??= new(host, viewport.Rows, row, width, side, x);
            visual.Move(now, target, snap, motion, delay);
            motionUntil = Max(motionUntil, visual.MovingUntil);
            var area = new Rect(x - side, row.Offset - row.Gap / 2, width + 2 * side, row.Height + row.Gap);
            if (!row.Collapsed) hits.Add((area, row.Line.Start));
            bool hover = !row.Collapsed && !highlighted && view.Contains(cursor) && area.Contains(cursor);
            highlighted |= hover;
            float blur = prefs.BlurLines && !Browsing && !hover && !hot && !row.Collapsed ? BlurAt(row, layout) : 0;
            row.Light = hot ? 1 : 0;
            bool sweep = prefs.WordSync && hot && row.Line.Words.Length > 0;
            int sample = 0;
            if (sweep && row.Words(metrics) is { } words)
            {
                sample = words.Sample(position, reduced, ref due, out bool moving);
                Animating |= moving && rate > 0;
            }
            else sweep = false;
            float alpha = Opacity(row, hover, playing);
            visual.Style(scale, sweep ? alpha / .96f : alpha, snap);
            visual.Draw(blur, hover, sweep, reduced, sample, now, snap);
            releaseAt = Max(releaseAt, visual.FadeEnd);
        }
        if (rate > 0 && due < int.MaxValue)
            NextWake = Min(NextWake, now + Max(0, due - position) / (1000d * rate));
        if (releaseAt > now) NextWake = Min(NextWake, releaseAt);
        // Reevaluate a stationary pointer after the rows have moved beneath it.
        if (motionUntil > now && view.Contains(cursor)) NextWake = Min(NextWake, motionUntil);
    }

    public void Sample(CanvasDrawingSession ds, Rect region, Layout layout, Preferences prefs, int position,
        bool playing, bool reduced, double now, float controls, Point cursor)
    {
        if (viewport != null && region.Right > layout.Lyrics.Left)
            Rasterize(ds, layout, prefs, position, playing, reduced, now, 1, controls, cursor, lastFrame, region);
    }

    public void ReleaseLayers()
    {
        if (viewport == null) return;
        foreach (var row in rows) row.ReleaseVisual();
        interlude?.Dispose();
        interlude = null;
        viewport.Dispose();
        viewport = null;
        motionUntil = 0;
    }
}
