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
    private sealed class Row : IDisposable
    {
        public required Line Line;
        public required CanvasTextLayout Text;
        public required float Height;
        public required LyricCue Cue;
        public float Top;
        public double Delay;
        public bool Hot, Collapsed;
        public required float TextHeight;
        public float TextX, TranslationX;
        public required float Size;
        public float Before, After;
        public Rect Area(float x, float y, float width, float side) =>
            new(x - side, y - Before, width + 2 * side, Before + Height + After);
        private WordSweep? sweep;
        private bool measured;
        public WordSweep? Words(ICanvasResourceCreatorWithDpi device)
        {
            if (!measured)
            {
                sweep = WordSweep.Create(device, Line, Text, Size);
                measured = true;
            }
            return sweep;
        }
        public void DropWords()
        {
            sweep?.Dispose();
            sweep = null;
            measured = false;
        }
        public CanvasTextLayout? Translation;
        public CanvasCommandList? InactiveText;
        public GaussianBlurEffect? Blur;
        public float Offset, Velocity, Scale, Light;
        public RowVisual? Visual;
        public void ReleaseVisual()
        {
            Visual?.Dispose();
            Visual = null;
            DropWords();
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
    private (int Size, int Gap, float Width, float Dpi, bool Enhanced, bool Resizing) key;
    private bool hasDuet;
    private int index = -1, generation = -1, firstRow;
    private int? animatedSeek;
    private LyricTimeline timeline = new([]);
    private int lead = -1, focusEnd, latestGroup;
    private Layout previousLayout;
    private LyricInterlude.Cue? rest;
    private bool wasPlaying, wasSinging, wasBrowsing;
    private LyricMotion followMotion = LyricMotion.Return;
    private double followAt, changedAt, previousFrame;
    private int previousPosition;
    private double? revealAt;
    private float scroll, anchor;
    public bool Animating { get; private set; }
    public bool ResizingWindow { get; set; }
    public bool Browsing => followAt > 0;
    public bool AutoFollowDue(double time) => Browsing && time >= followAt;
    public bool IsVisible(Captions doc) => ReferenceEquals(captions, doc) && hits.Count > 0;
    public int? Hit(Point p, double time)
    {
        if (viewport != null)
        {
            foreach (var row in rows)
                if (!row.Collapsed && row.Visual?.Contains(p, time) == true) return row.Line.Start;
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
    public void AnimateSeek(int seek) => animatedSeek = seek;
    public void Synchronize()
    {
        animatedSeek = null;
        hits.Clear();
        generation = -1;
        Follow();
    }

    private static CanvasTextLayout Shape(ICanvasResourceCreator device, string text,
        CanvasTextFormat format, float width, bool balance, bool translation = false)
    {
        float em = format.FontSize;
        format.LineSpacingMode = CanvasLineSpacingMode.Uniform;
        // Wrapped lines share a baseline grid. Inter-group space is added in Reflow.
        format.LineSpacing = em * (translation ? 1.3f : 1.42f);
        format.LineSpacingBaseline = format.LineSpacing / 2 + em * .36f;
        var layout = new CanvasTextLayout(device, text, format, width, 0);
        LyricFonts.ApplyFallback(layout, text);
        if (!translation) layout.SetCharacterSpacing(0, text.Length, 0, -em * .012f, 0);
        layout.SetPairKerning(0, text.Length, true);

        // Use the narrowest measure that preserves the same line count.
        // DirectWrite still decides where a valid break can occur. Never
        // insert newlines into the string used to locate the timed syllables.
        int count = layout.LineCount;
        if (balance && count is >= 2 and <= 5 && !text.Contains('\n'))
        {
            float lo = width * (count - 1) / count, hi = width;
            for (int i = 0; i < 6 && hi - lo > 1; i++)
            {
                float mid = (lo + hi) / 2;
                layout.RequestedSize = new(mid, 0);
                if (layout.LineCount > count) lo = mid;
                else hi = mid;
            }
            layout.RequestedSize = new(hi, 0);
        }
        return layout;
    }

    private void LayoutRows(ICanvasResourceCreator ds, Captions doc, float width, bool compact,
        int active, int count)
    {
        foreach (var row in rows) row.Dispose();
        captions = doc;
        // Match Melisma's group width. Reserve the opposite voice's edge
        // throughout a duet, even if this cache window has only one singer.
        float measure = hasDuet
            ? compact ? width * .88f : width * .85f - key.Size * .2f
            : compact ? width : width - key.Size * .4f;
        // Limit the lifetime and number of DirectWrite layouts, not the
        // timestamp range that can be followed or reached by seeking.
        firstRow = Clamp(active - count / 2, 0, doc.Lines.Length - count);
        rows = new Row[count];
        for (int i = 0; i < count; i++)
        {
            var line = doc.Lines[firstRow + i];
            float size = key.Size * (line.Backing ? LyricFonts.BackingScale : 1);
            using var format = new CanvasTextFormat
            {
                FontFamily = LyricFonts.Primary,
                FontWeight = Weight(key.Enhanced ? 850 : 750),
                FontSize = size,
                WordWrapping = CanvasWordWrapping.Wrap,
                HorizontalAlignment = line.Right ? CanvasHorizontalAlignment.Right : CanvasHorizontalAlignment.Left
            };
            var text = Shape(ds, line.Text, format, measure, balance: !key.Resizing);
            float textHeight = Max(format.LineSpacing, text.LayoutBounds.H()) + size * (line.Backing ? .2f : .05f);
            CanvasTextLayout? translated = null;
            float height = textHeight;
            if (!string.IsNullOrWhiteSpace(line.Translation))
            {
                format.FontSize = Max(11, size * LyricFonts.TranslationScale);
                format.FontWeight = Weight(500);
                translated = Shape(ds, line.Translation, format, measure, balance: false, translation: true);
                height += Max(format.LineSpacing, translated.LayoutBounds.H());
            }
            rows[i] = new() { Line = line, Text = text, Translation = translated, Height = height,
                TextHeight = textHeight, TextX = line.Right ? width - (float)text.RequestedSize.Width : 0,
                TranslationX = line.Right && translated != null ? width - (float)translated.RequestedSize.Width : 0,
                Cue = timeline[firstRow + i], Size = size, Scale = LyricFonts.InactiveScale };
        }
        generation = -1;
        Follow();
    }

    // A group changes height only when its backing line enters or leaves.
    // Recalculate these targets on a cue boundary, never on a word tick.
    private void Reflow(int active, bool playing, bool singing, Layout layout,
        float padding, (int Start, int End) gap)
    {
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            row.Hot = singing && i >= lead && i <= active;
            row.Collapsed = row.Cue.First < firstRow + i && playing && !row.Hot && !Browsing;
        }
        // Melisma uses .4em above and below each group. Apply the user's
        // adjustment once across the two adjacent hit regions.
        float outer = Max(0, .4f * key.Size + (key.Gap - 30) * .5f);
        float inner = .15f * key.Size;
        float y = 0;
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            row.Before = i > 0 && rows[i - 1].Cue == row.Cue && !rows[i - 1].Collapsed ? inner : outer;
            row.After = i + 1 < rows.Length && rows[i + 1].Cue == row.Cue && !rows[i + 1].Collapsed ? inner : outer;
            row.Top = row.Collapsed ? y - .8f * row.Height : y + row.Before;
            if (!row.Collapsed) y = row.Top + row.Height + row.After;
        }
        rest = null;
        if (Browsing) return;

        var current = rows[lead];
        var last = rows[Min(rows.Length - 1, current.Cue.Last - firstRow)];
        float end = last.Collapsed ? current.Top + current.Height : last.Top + last.Height;
        anchor = layout.Portrait ? current.Top - current.Before : (current.Top + end) / 2;
        if (gap != default && active + 1 < rows.Length)
        {
            var next = rows[active + 1];
            var dots = new LyricInterlude.Dots(next.Size, layout.Lyrics.W(), layout.Height);
            float h = dots.Height;
            // Before the first lyric, make room below the anchor. In a gap
            // slide the finished block up and keep the next group in place.
            if (active < 0) foreach (var row in rows) row.Top += h;
            else for (int i = 0; i <= active; i++) rows[i].Top -= h;
            float inset = padding + dots.HalfWidth - dots.Em;
            float cx = next.Line.Right ? layout.Lyrics.Right.F() - inset : layout.Lyrics.X() + inset;
            float cy = layout.Lyrics.Y() + layout.LyricAnchor - anchor + next.Top - next.Before - h / 2;
            rest = new(gap.Start, gap.End, new(cx, cy), dots);
        }
        int above = 0;
        for (int i = 0; i < lead; i++)
        {
            var row = rows[i];
            if (!row.Collapsed && row.Cue.First == i + firstRow &&
                row.Top + row.Height + row.After >= anchor - layout.LyricAnchor) above++;
        }
        foreach (var row in rows)
            row.Delay = followMotion.Delay(above, row.Cue.Group - current.Cue.Group);
    }

    private readonly record struct Frame(float Padding, float Width, int Active, float Top, float Reveal,
        float Elapsed, bool Jump);

    private bool Prepare(ICanvasResourceCreatorWithDpi ds, Layout layout, Captions doc, Preferences prefs,
        int position, int seek, bool playing, bool clockReady, bool reduced, double now, float dt, bool retained, out Frame frame)
    {
        frame = default;
        hits.Clear(); Animating = false;
        if (doc.Lines.Length == 0)
        {
            if (rows.Length != 0) Clear();
            return false;
        }
        Rect view = layout.Lyrics;
        if (view.Width < 50 || view.Height < 30) return false;
        // Shape at the selected size in both orientations. Scaling the
        // finished row keeps word positions and line breaks stable on focus.
        int em = prefs.FontSize;
        float padding = Min(view.W() * .16f, Max(6, em * .22f) + em * .32f);
        float width = view.W() - padding * 2;
        if (width <= 0) return false;
        var newKey = (em, prefs.LineGap, view.W(), ds.Dpi, prefs.EnhancedFont, ResizingWindow);
        bool installing = !ReferenceEquals(doc, captions);
        if (installing)
        {
            timeline = new(doc.Lines);
            hasDuet = doc.Lines.Any(line => line.Right);
            revealAt = null;
        }
        int at = timeline.Index(position);
        // Width changes every frame during a preset transition. Shape only
        // nearby lines until the window settles, then restore the normal cache.
        int count = Min(ResizingWindow ? 48 : 480, doc.Lines.Length);
        int margin = count / 10;
        if (installing || newKey != key || rows.Length != count || firstRow > 0 && at < firstRow + margin ||
            firstRow + rows.Length < doc.Lines.Length && at >= firstRow + rows.Length - margin)
        {
            key = newKey;
            LayoutRows(ds, doc, width, view.Width <= 500, at, count);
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
        bool resized = previousLayout != layout;
        // A line click resets the timeline immediately, but the rows should
        // continue from their on-screen positions. Only this seek may glide.
        bool clicked = animatedSeek == seek && generation >= 0 && lead >= 0;
        animatedSeek = null;
        bool jump = waiting || reduced || resized ||
            !clicked && (reset || !retained && Abs(position - previousPosition) >= 350);
        if (clicked) elapsed = 0;
        if (reset || returning) Follow();
        bool changed = reset || active != index || position < previousPosition;
        if (changed)
        {
            var focus = timeline.Focus(firstRow, at, position, reset);
            lead = focus.Lead - firstRow;
            focusEnd = focus.End;
            latestGroup = rows[Max(0, active)].Cue.Group;
        }
        bool singing = position < focusEnd;
        var gap = Browsing || reduced ? default : timeline.Interlude(at, focusEnd, position);
        if (changed || returning || resized || rest.HasValue != (gap != default) ||
            playing != wasPlaying || singing != wasSinging || Browsing != wasBrowsing)
        {
            changedAt = now;
            followMotion = clicked ? LyricMotion.Seek :
                returning || gap != default ? LyricMotion.Return : timeline.Follow(firstRow + lead);
            Reflow(active, playing, singing, layout, padding, gap);
            wasPlaying = playing;
            wasSinging = singing;
            wasBrowsing = Browsing;
        }
        previousFrame = now;
        previousLayout = layout;
        previousPosition = position;
        generation = seek;
        index = active;
        float top = view.Y() + layout.LyricAnchor - anchor - scroll;
        frame = new(padding, width, active, top, reveal, elapsed, jump);
        return true;
    }

    public void Draw(CanvasDrawingSession ds, Layout layout, Captions doc, Preferences prefs, int position, int seek,
        bool playing, bool clockReady, bool reduced, double now, float dt, float alpha, float controls, Point cursor)
    {
        if (!Prepare(ds, layout, doc, prefs, position, seek, playing, clockReady, reduced, now, dt, false, out var frame)) return;
        Rasterize(ds, layout, prefs, position, playing, reduced, now, alpha, controls, cursor, frame, null);
    }

    // Browsing restores full size. Pausing reveals the backing vocals
    // without enlarging every surrounding main line.
    private float ScaleAt(Row row, bool playing) =>
        row.Hot || Browsing || (row.Line.Backing && !playing) ? 1 : row.Collapsed ? .6f : LyricFonts.InactiveScale;

    private float Opacity(Row row, bool hover, bool playing)
    {
        if (row.Collapsed) return 0;
        float idle = row.Line.Backing && !playing ? .4f : .44f;
        float light = row.Hot ? 1 : hover ? .92f : Browsing ? .72f : idle;
        return .96f * light * (row.Line.Backing ? .4f : 1);
    }

    private float BlurAt(Row row)
    {
        int group = row.Cue.Group;
        int first = rows[lead].Cue.Group;
        // Keep the next line readable, then soften more distant groups.
        int distance = group < first ? first - group : Max(0, group - latestGroup);
        float sigma = .28f + .56f * distance + (group < first ? .24f : 0);
        return Min(3.6f, sigma * Clamp(row.Size / 34, .65f, 1.15f));
    }

    private void Rasterize(CanvasDrawingSession ds, Layout layout, Preferences prefs, int position, bool playing,
        bool reduced, double now, float alpha, float controls, Point cursor, Frame frame, Rect? sample)
    {
        var (padding, width, _, top, reveal, elapsed, jump) = frame;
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
        rest?.Paint(ds, position);
        bool highlighted = false;
        for (int i = 0; i < rows.Length; i++)
        {
            var row = rows[i];
            bool hot = row.Hot;
            // The fallback canvas has no RowVisual to retire the cached
            // brushes and glow textures once a phrase has finished.
            if (!sample.HasValue && (!hot || !prefs.WordSync)) row.DropWords();
            float target = top + row.Top;
            float scale = ScaleAt(row, playing);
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
                if (Browsing || now - changedAt >= row.Delay || Abs(row.Velocity) > 2)
                {
                    var (offset, velocity) = motion.At(t, row.Offset - target, row.Velocity);
                    row.Offset = target + offset;
                    row.Velocity = velocity;
                }
                row.Scale += (scale - row.Scale) * (1 - MathF.Exp(-t * 11));
                row.Light += ((hot ? 1 : 0) - row.Light) * (1 - MathF.Exp(-t * 12));
                Animating |= Abs(row.Offset - target) > .15 || Abs(row.Light - (hot ? 1 : 0)) > .01;
            }
            if (row.Collapsed || alpha <= 0 || row.Offset > view.Bottom + 18 || row.Offset + row.Height < view.Y - 18)
            {
                if (row.Blur != null) row.DropBlur();
                if (!sample.HasValue) row.DropWords();
                continue;
            }
            var box = new Rect(view.X + padding, row.Offset, width, row.Height);
            RenderStats.Current?.Row(prefs.WordSync && hot && row.Line.Words.Length > 0);
            var area = row.Area(box.X(), box.Y(), width, key.Size * .32f);
            if (!sample.HasValue) hits.Add((area, row.Line.Start));
            bool hover = !highlighted && view.Contains(cursor) && area.Contains(cursor);
            if (hover)
            {
                highlighted = true;
                ds.FillRoundedRectangle(area, 12, 12, White(.08));
            }
            var before = ds.Transform;
            ds.Transform = Matrix3x2.CreateScale(row.Scale, new Vector2(row.Line.Right ? box.Right.F() : box.X(), box.MidY())) * before;
            float blur = prefs.BlurLines && !Browsing && !hover && !hot ? BlurAt(row) * (1 - row.Light) : 0;
            float a = Opacity(row, hover, playing);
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
                using (var draw = row.InactiveText.CreateDrawingSession()) DrawLine(draw, row, 1, position, false, true);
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
            DrawLine(ds, row, a, position, sweep, reduced);
        }
    }

    private static void DrawTranslation(CanvasDrawingSession ds, Row row, float opacity)
    {
        if (row.Translation == null) return;
        ds.DrawTextLayout(row.Translation, row.TranslationX, row.TextHeight, White(opacity * .56f));
    }

    private static void DrawLine(CanvasDrawingSession ds, Row row, float opacity, int ms, bool sweep, bool reduce,
        bool includeTranslation = true)
    {
        var saved = ds.Transform;
        if (row.TextX != 0) ds.Transform = Matrix3x2.CreateTranslation(row.TextX, 0) * saved;
        if (sweep && row.Line.Words.Length > 0 && row.Words(ds) is { } words)
        {
            using var layer = opacity < .96f ? ds.CreateLayer(opacity / .96f) : null;
            words.Draw(ds, ms, reduce);
        }
        else ds.DrawTextLayout(row.Text, 0, 0, White(opacity));
        if (row.TextX != 0) ds.Transform = saved;
        if (includeTranslation) DrawTranslation(ds, row, opacity);
    }

    private void Clear()
    {
        foreach (var row in rows) row.Dispose();
        rows = []; timeline = new([]); captions = null; revealAt = null;
        hits.Clear(); Follow();
    }
    public void Dispose() { ReleaseLayers(); Clear(); }
}
