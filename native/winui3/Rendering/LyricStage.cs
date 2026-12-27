// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.Effects;
using Microsoft.Graphics.Canvas.Brushes;
using Windows.Foundation;
using System.Numerics;
using LyricsAdapter.Core;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class LyricStage : IDisposable
{
    private sealed record Segment(Rect Box, int Begin, int End, bool Emphasis);
    private sealed class Row : IDisposable
    {
        public required Line Line;
        public required CanvasTextLayout Text;
        public required float Height;
        public required float Top;
        public required float TextHeight;
        public required float Size;
        public required float Gap;
        public Segment[][]? Sweep;
        public CanvasTextLayout? Translation;
        public CanvasCommandList? InactiveText;
        public GaussianBlurEffect? Blur;
        public float Offset, Velocity, Scale, Light;
        public RowVisual? Visual;
        public void ReleaseVisual()
        {
            Visual?.Dispose();
            Visual = null;
        }
        public void DropBlur()
        {
            Blur?.Dispose(); Blur = null;
            InactiveText?.Dispose(); InactiveText = null;
        }
        public void Dispose() { ReleaseVisual(); DropBlur(); Text.Dispose(); Translation?.Dispose(); }
    }
    private Row[] rows = [];
    private readonly List<(Rect Area, int Ms)> hits = [];
    private Captions? captions;
    private (int Size, int Gap, int Width, int Dpi, bool Enhanced) key;
    private int index = -1, generation = -1, firstRow;
    private int lead = -1, checkLeadAt;
    private LyricMotion followMotion = LyricMotion.Return;
    private double followAt, changedAt, previousFrame;
    private int previousPosition;
    private double? revealAt;
    private float scroll, anchor;
    public bool Animating { get; private set; }
    public bool Browsing => followAt > 0;
    public bool AutoFollowDue(double time) => Browsing && time >= followAt;
    public bool IsVisible(Captions doc) => ReferenceEquals(captions, doc) && hits.Count > 0;
    public int? Hit(Point p, double time)
    {
        if (viewport != null)
        {
            foreach (var row in rows)
                if (row.Visual?.Contains(p, time) == true) return row.Line.Start;
            return null;
        }
        foreach (var hit in hits) if (hit.Area.Contains(p)) return hit.Ms;
        return null;
    }
    public void Browse(double amount, double now)
    {
        if (rows.Length == 0) return;
        scroll = Clamp(scroll + (float)amount, -anchor, rows[^1].Top - anchor);
        followAt = now + 3;
    }
    private void Follow() { followAt = 0; scroll = 0; }
    public void Synchronize()
    {
        hits.Clear();
        generation = -1;
        Follow();
    }

    private static Segment[][] Measure(Row row)
    {
        List<Segment> segments = [];
        int offset = 0;
        foreach (var w in row.Line.Words)
        {
            if (string.IsNullOrEmpty(w.Text)) continue;
            int at = row.Line.Text.IndexOf(w.Text, offset, StringComparison.Ordinal);
            if (at < 0) continue;
            offset = at + w.Text.Length;
            if (w.End <= w.Start || string.IsNullOrWhiteSpace(w.Text)) continue;
            // DirectWrite resolves clusters, ligatures, bidi runs and soft wraps
            // before we split a timed token into its physical line fragments.
            var areas = row.Text.GetCharacterRegions(at, w.Text.Length).Select(r => r.LayoutBounds).ToArray();
            double total = areas.Sum(a => a.Width);
            if (total <= 0) continue;
            double x = 0;
            foreach (var area in areas)
            {
                int begin = w.Start + (int)((w.End - w.Start) * x / total);
                x += area.Width;
                int end = w.Start + (int)((w.End - w.Start) * x / total);
                segments.Add(new(area, begin, end, w.End - w.Start >= 850 && w.Text.Length <= 14));
            }
        }
        return segments.GroupBy(p => p.Box.Y()).Select(g => g.ToArray()).ToArray();
    }

    private void LayoutRows(ICanvasResourceCreator ds, Captions doc, float width, Preferences prefs, int active)
    {
        foreach (var row in rows) row.Dispose();
        captions = doc;
        float y = 0;
        // Limit the lifetime and number of DirectWrite layouts, not the
        // timestamp range that can be followed or reached by seeking.
        int count = Min(480, doc.Lines.Length);
        firstRow = Clamp(active - count / 2, 0, doc.Lines.Length - count);
        rows = new Row[count];
        for (int i = 0; i < count; i++)
        {
            var line = doc.Lines[firstRow + i];
            float size = prefs.FontSize * (line.Backing ? .76f : 1);
            using var format = new CanvasTextFormat
            {
                FontFamily = prefs.EnhancedFont ? "Microsoft YaHei UI" : "Segoe UI Variable Display",
                FontWeight = Weight(prefs.EnhancedFont ? 900 : 800),
                FontSize = size,
                WordWrapping = CanvasWordWrapping.Wrap,
                HorizontalAlignment = line.Right ? CanvasHorizontalAlignment.Right : CanvasHorizontalAlignment.Left
            };
            var text = new CanvasTextLayout(ds, line.Text, format, width, 0);
            // DirectWrite's Latin and CJK fallback faces have different leading.
            // Reserve a common line box plus 0.4 em above and below the row.
            float textHeight = Max(size * 1.35f, text.LayoutBounds.H());
            float gap = line.Backing ? size * .35f : Max(0, .8f * size + prefs.LineGap - 24);
            CanvasTextLayout? translated = null;
            float height = textHeight;
            if (!string.IsNullOrWhiteSpace(line.Translation))
            {
                format.FontSize = size * .57f;
                format.FontWeight = Weight(600);
                translated = new CanvasTextLayout(ds, line.Translation, format, width, 0);
                height += Max(size * .83f, translated.LayoutBounds.H());
            }
            rows[i] = new() { Line = line, Text = text, Translation = translated, Height = height,
                TextHeight = textHeight, Top = y + gap / 2, Gap = gap, Size = size, Scale = .97f };
            y += height + gap;
        }
        generation = -1;
        Follow();
    }

    private readonly record struct Frame(float Padding, float Width, int Active, float Top, float Reveal,
        float Elapsed, bool Jump);

    private bool Prepare(ICanvasResourceCreatorWithDpi ds, Layout layout, Captions doc, Preferences prefs,
        int position, int seek, bool clockReady, bool reduced, double now, float dt, bool retained, out Frame frame)
    {
        frame = default;
        hits.Clear(); Animating = false;
        if (doc.Lines.Length == 0)
        {
            if (rows.Length != 0) Clear();
            return false;
        }
        Rect view = layout.Lyrics;
        bool portrait = layout.Portrait;
        if (view.Width < 50 || view.Height < 30) return false;
        float padding = Max(6, prefs.FontSize * .22f) + prefs.FontSize * .32f;
        float width = view.W() - padding * 2;
        if (width <= 0) return false;
        var newKey = (prefs.FontSize, prefs.LineGap, (int)width, (int)ds.Dpi, prefs.EnhancedFont);
        int at = doc.Index(position);
        bool installing = !ReferenceEquals(doc, captions);
        if (installing) revealAt = null;
        if (installing || newKey != key || firstRow > 0 && at < firstRow + 48 ||
            firstRow + rows.Length < doc.Lines.Length && at >= firstRow + rows.Length - 48)
        {
            key = newKey;
            LayoutRows(ds, doc, width, prefs, at);
        }
        int active = at - firstRow;
        // Install at zero opacity, using the player's clock. An opening
        // source has no running clock yet. A restored, paused track does.
        bool waiting = revealAt == null;
        if (clockReady) revealAt ??= now;
        float reveal = revealAt is { } start ? reduced ? 1 : Ease((now - start) / .22, .2, .3) : 0;
        Animating = revealAt != null && reveal < 1;
        // Use elapsed time for the closed-form spring. A stalled render thread
        // must not play back missing frames after the audio clock has moved on.
        float elapsed = previousFrame == 0 ? dt : (float)Clamp(now - previousFrame, 0, .35);
        bool returning = AutoFollowDue(now);
        bool reset = generation != seek || lead < 0;
        bool jump = reset || waiting || reduced || !retained && Abs(position - previousPosition) >= 350;
        if (reset || active != index || position < previousPosition || position >= checkLeadAt || returning)
        {
            int next = LyricMotion.Lead(doc.Lines, firstRow, active, position);
            checkLeadAt = next < active && rows[next].Line.End > position ? rows[next].Line.End : int.MaxValue;
            if (lead != next || reset || returning)
            {
                changedAt = now;
                followMotion = returning ? LyricMotion.Return : LyricMotion.Follow(doc.Lines, firstRow + next);
                lead = next;
            }
        }
        previousFrame = now;
        previousPosition = position;
        if (generation != seek || returning) Follow();
        generation = seek;
        index = active;
        if (!Browsing)
        {
            var current = rows[lead];
            anchor = current.Top + (portrait ? 0 : current.Height / 2);
        }
        float top = view.Y() + layout.LyricAnchor - anchor - scroll;
        frame = new(padding, width, active, top, reveal, elapsed, jump);
        return true;
    }

    public void Draw(CanvasDrawingSession ds, Layout layout, Captions doc, Preferences prefs, int position, int seek,
        bool playing, bool clockReady, bool reduced, double now, float dt, float alpha, float controls, Point cursor)
    {
        if (!Prepare(ds, layout, doc, prefs, position, seek, clockReady, reduced, now, dt, false, out var frame)) return;
        Rasterize(ds, layout, prefs, position, playing, reduced, now, alpha, controls, cursor, frame, null);
    }

    private float BlurAt(int i) => i < lead ? 4.5f : Min(4.5f, 1.25f + (i - lead) * 1.25f);

    private void Rasterize(CanvasDrawingSession ds, Layout layout, Preferences prefs, int position, bool playing,
        bool reduced, double now, float alpha, float controls, Point cursor, Frame frame, Rect? sample)
    {
        var (padding, width, active, top, reveal, elapsed, jump) = frame;
        alpha *= reveal;
        var view = layout.Lyrics;
        bool portrait = layout.Portrait;
        float fadeTop = Min(portrait ? 24 : 72, view.H() / 4), fadeBottom = Min(portrait ? 36 : 72, view.H() / 4);
        using var clip = ds.CreateLayer(alpha, view);
        using var mask = new CanvasLinearGradientBrush(ds, [
            new CanvasGradientStop{Position=0,Color=White(0)},
            new CanvasGradientStop{Position=fadeTop/view.H(),Color=White()},
            new CanvasGradientStop{Position=1-fadeBottom/view.H(),Color=White()},
            new CanvasGradientStop{Position=1,Color=White(0)}
        ])
        { StartPoint = new(0, view.Y()), EndPoint = new(0, view.Bottom.F()) };
        using var fade = ds.CreateLayer(mask);
        // Fade the complete lyric surface, including hovered rows. The
        // viewport, row cache and active-line anchor do not move on wake.
        float footer = Max(view.Y(), layout.Footer.Y());
        float footerFade = Clamp(footer - view.Y(), 1, fadeBottom);
        using var lower = portrait && controls > 0
            ? new CanvasLinearGradientBrush(ds, White(), White(1 - controls))
            {
                StartPoint = new(0, footer - footerFade), EndPoint = new(0, footer)
            } : null;
        using var shield = lower != null ? ds.CreateLayer(lower) : null;
        bool highlighted = false;
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            bool hot = i == active || (i < active && position < row.Line.End);
            float target = top + row.Top;
            float scale = hot || Browsing ? 1 : row.Line.Backing && playing ? .75f : .97f;
            bool offscreen = Abs(target - view.MidY()) > view.Height + row.Height;
            if (sample.HasValue)
            {
                if (row.Visual == null) continue;
                var region = sample.Value;
                row.Offset = row.Visual.Y(now);
                if (row.Offset > region.Bottom + 18 || row.Offset + row.Height < region.Top - 18) continue;
            }
            else if (jump || offscreen)
            {
                row.Offset = target; row.Velocity = 0; row.Scale = scale; row.Light = hot ? 1 : 0;
            }
            else
            {
                // Closed form damped step, independent of the display refresh rate.
                float t = elapsed;
                var motion = Browsing ? LyricMotion.Browse : followMotion;
                if (now - changedAt >= motion.Delay(i - lead) || Abs(row.Velocity) > 2)
                {
                    var (offset, velocity) = motion.At(t, row.Offset - target, row.Velocity);
                    row.Offset = target + offset;
                    row.Velocity = velocity;
                }
                row.Scale += (scale - row.Scale) * (1 - MathF.Exp(-t * 11));
                row.Light += ((hot ? 1 : 0) - row.Light) * (1 - MathF.Exp(-t * 12));
                Animating |= Abs(row.Offset - target) > .15 || Abs(row.Light - (hot ? 1 : 0)) > .01;
            }
            if (alpha <= 0 || row.Offset > view.Bottom + 18 || row.Offset + row.Height < view.Y - 18)
            {
                if (row.Blur != null) row.DropBlur();
                continue;
            }
            var box = new Rect(view.X + padding, row.Offset, width, row.Height);
            RenderStats.Current?.Row(prefs.WordSync && hot && row.Line.Words.Length > 0);
            double side = prefs.FontSize * .32;
            var area = new Rect(box.X - side, box.Y - row.Gap / 2, box.Width + 2 * side, box.Height + row.Gap);
            if (!sample.HasValue) hits.Add((area, row.Line.Start));
            bool hover = !highlighted && view.Contains(cursor) && area.Contains(cursor);
            if (hover)
            {
                highlighted = true;
                ds.FillRoundedRectangle(area, 12, 12, White(.08));
            }
            var before = ds.Transform;
            ds.Transform = Matrix3x2.CreateScale(row.Scale, new Vector2(row.Line.Right ? box.Right.F() : box.X(), box.MidY())) * before;
            float blur = prefs.BlurLines && !Browsing && !hover && !hot ? BlurAt(i) * (1 - row.Light) : 0;
            float a = (float)Lerp(hover ? .92 : Browsing ? .72 : .37, 1, row.Light) * .96f;
            ds.Transform = Matrix3x2.CreateTranslation(box.X(), box.Y()) * ds.Transform;
            PaintLine(ds, row, width, a, position, prefs.WordSync && hot, reduced, blur);
            ds.Transform = before;
        }
    }

    private static void PaintLine(CanvasDrawingSession ds, Row row, float width, float a, int position,
        bool sweep, bool reduced, float blur)
    {
        if (blur > .25)
        {
            // The shaped, unswept text is immutable for this layout. Keep
            // only visible rows cached and composite their live opacity.
            if (row.Blur == null)
            {
                row.InactiveText = new CanvasCommandList(ds);
                using (var draw = row.InactiveText.CreateDrawingSession()) DrawLine(draw, row, width, 1, position, false, true);
                row.Blur = new GaussianBlurEffect
                {
                    Source = row.InactiveText, Optimization = EffectOptimization.Speed, BlurAmount = blur,
                    CacheOutput = row.Height < 512 && width < 4096
                };
            }
            else if (Abs(row.Blur.BlurAmount - blur) > .01f) row.Blur.BlurAmount = blur;
            var source = new Rect(-18, -18, width + 36, row.Height + 36);
            ds.DrawImage(row.Blur, -18, -18, source, a);
        }
        else
        {
            DrawLine(ds, row, width, a, position, sweep, reduced);
        }
    }

    private static void DrawLine(CanvasDrawingSession ds, Row row, float width, float opacity, int ms, bool sweep, bool reduce,
        bool includeTranslation = true)
    {
        if (sweep && row.Line.Words.Length > 0) row.Sweep ??= Measure(row);
        if (!sweep || row.Sweep is not { Length: > 0 } parts) ds.DrawTextLayout(row.Text, 0, 0, White(opacity));
        else
        {
            foreach (var group in parts) DrawBand(ds, row, group, width, ms, reduce);
        }
        if (includeTranslation && row.Translation != null) ds.DrawTextLayout(row.Translation, 0, row.TextHeight, White(opacity * .75));
    }

    // Clip a shaped DirectWrite run into sung, current and upcoming spans.
    // Shaping the entire line once keeps kerning and line breaks stable as
    // a syllable rises and long notes bloom. Nothing is clocked by frame count.
    private static void DrawBand(CanvasDrawingSession ds, Row row, Segment[] group, float width, int ms, bool reduce)
    {
        var first = group[0];
        var current = group.LastOrDefault(p => p.Begin <= ms) ?? first;
        float progress = Phase(ms, current.Begin, current.End);
        bool reverse = group.Length > 1 && group[^1].Box.X < first.Box.X;
        float fade = row.Size * .5f;
        float x = reverse ? current.Box.Right.F() - progress * current.Box.W() : current.Box.X() + progress * current.Box.W();
        float top = first.Box.Y(), h = first.Box.H();
        float lift = reduce ? 0 : row.Size * .055f;
        float emphasis = current.Emphasis && !reduce ? MathF.Pow(Max(0, MathF.Sin(progress * MathF.PI)), 1.3f) : 0;
        if (ms < first.Begin || ms >= group[^1].End)
        {
            bool done = ms >= group[^1].End;
            using var mask = ds.CreateLayer(1, new Rect(-6, top, width + 12, h));
            ds.DrawTextLayout(row.Text, 0, done ? -lift : 0, White(done ? .98 : .36));
            return;
        }
        if (progress >= 1) x += reverse ? -fade : fade;
        float sign = reverse ? -1 : 1;
        using var brush = new CanvasLinearGradientBrush(ds, White(.98), White(.36))
        { StartPoint = new(x - sign * fade / 2, 0), EndPoint = new(x + sign * fade / 2, 0) };
        float left = current.Box.X(), right = current.Box.Right.F();
        if (lift == 0)
        {
            using var mask = ds.CreateLayer(1, new Rect(-6, top, width + 12, h));
            ds.DrawTextLayout(row.Text, 0, 0, brush); return;
        }
        if (left > 0)
        {
            using var mask = ds.CreateLayer(1, new Rect(-6, top, left + 6, h));
            ds.DrawTextLayout(row.Text, 0, reverse ? 0 : -lift, brush);
        }
        if (right < width)
        {
            using var mask = ds.CreateLayer(1, new Rect(right, top, width + 6 - right, h));
            ds.DrawTextLayout(row.Text, 0, reverse ? -lift : 0, brush);
        }
        float y = -lift * (Smooth(progress) + emphasis * 1.6f);
        if (emphasis > .015f && row.Visual != null) row.Visual.DrawGlow(ds, current, y, emphasis);
        else if (emphasis > .015f)
        {
            using var lit = new CanvasCommandList(ds);
            using (var s = lit.CreateDrawingSession())
            {
                using var region = s.CreateLayer(1, current.Box);
                s.DrawTextLayout(row.Text, 0, y, White(.87f * emphasis));
            }
            using var glow = new GaussianBlurEffect { Source = lit, BlurAmount = row.Size * .16f };
            ds.DrawImage(glow);
        }
        using var token = ds.CreateLayer(1, new Rect(left <= 0 ? -6 : left, top,
            right - left + (left <= 0 ? 6 : 0) + (right >= width ? 6 : 0), h));
        var original = ds.Transform;
        ds.Transform = Matrix3x2.CreateScale(1 + .026f * emphasis, 1 + .065f * emphasis,
            new Vector2(current.Box.MidX(), current.Box.MidY())) * original;
        ds.DrawTextLayout(row.Text, 0, y, brush);
        ds.Transform = original;
    }
    private void Clear()
    {
        foreach (var row in rows) row.Dispose();
        rows = []; captions = null; revealAt = null;
        hits.Clear(); Follow();
    }
    public void Dispose() { ReleaseLayers(); Clear(); }
}
