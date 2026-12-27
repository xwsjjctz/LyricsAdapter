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
    public double NextWake { get; private set; }
    private double motionUntil;
    public bool Moving(double time) => time < motionUntil;

    public void Compose(CompositionHost host, CanvasRenderTarget metrics, Layout layout, Captions doc,
        Preferences prefs, int position, int seek, bool playing, bool clockReady, double rate, bool reduced,
        double now, float dt, float controls, Point cursor)
    {
        NextWake = double.PositiveInfinity;
        motionUntil = 0;
        if (!Prepare(metrics, layout, doc, prefs, position, seek, clockReady, reduced, now, dt, true, out var frame))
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
        int next = firstRow + active + 1;
        int due = next < doc.Lines.Length ? doc.Lines[next].Start : int.MaxValue;
        due = Min(due, checkLeadAt);
        var motion = Browsing ? LyricMotion.Browse : followMotion;
        float x = view.X() + padding;
        float side = prefs.FontSize * .32f;
        bool highlighted = false;
        double releaseAt = 0;
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            float target = top + row.Top;
            bool hot = i == active || i < active && position < row.Line.End;
            if (hot && i < active) due = Min(due, row.Line.End);
            float scale = hot || Browsing ? 1 : row.Line.Backing && playing ? .75f : .97f;
            bool outside = target > view.Bottom + 160 || target + row.Height < view.Y - 160;
            if (outside && (jump || row.Visual == null || row.Visual.Y(now) > view.Bottom + 24 ||
                row.Visual.Y(now) + row.Height < view.Y - 24))
            {
                row.ReleaseVisual();
                if (row.Blur != null) row.DropBlur();
                row.Offset = target; row.Velocity = 0; row.Scale = scale; row.Light = hot ? 1 : 0;
                continue;
            }

            double delay = Max(0, changedAt + motion.Delay(i - lead) - now);
            bool snap = jump || Abs(row.Offset - target) > 2 * view.Height;
            if (snap) row.Offset = target;
            var visual = row.Visual ??= new(host, viewport.Rows, row, width, side, x);
            visual.Move(now, target, snap, motion, delay);
            motionUntil = Max(motionUntil, visual.MovingUntil);
            var area = new Rect(x - side, row.Offset - row.Gap / 2, width + 2 * side, row.Height + row.Gap);
            hits.Add((area, row.Line.Start));
            bool hover = !highlighted && view.Contains(cursor) && area.Contains(cursor);
            highlighted |= hover;
            float blur = prefs.BlurLines && !Browsing && !hover && !hot ? BlurAt(i) : 0;
            row.Light = hot ? 1 : 0;
            float alpha = hot ? .96f : .96f * (hover ? .92f : Browsing ? .72f : .37f);
            bool sweep = prefs.WordSync && hot && row.Line.Words.Length > 0;
            int sample = 0;
            if (sweep)
            {
                bool moving = false;
                foreach (var word in row.Line.Words)
                {
                    if (word.End <= word.Start) continue;
                    if (word.Start > position) due = Min(due, word.Start);
                    else if (position < word.End) moving = true;
                    else sample = Max(sample, word.End);
                }
                if (moving)
                {
                    sample = position;
                    Animating |= rate > 0;
                }
            }
            visual.Style(scale, sweep ? 1 : alpha, snap, motion, delay);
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
        viewport.Dispose();
        viewport = null;
        motionUntil = 0;
    }
}
