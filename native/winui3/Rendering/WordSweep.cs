// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Text;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// One logical path through the shaped words, including across line breaks.
// Each cluster maps it into the reading direction of its own DirectWrite run.
internal sealed class WordSweep : IDisposable
{
    private readonly record struct SweepSpan(int Start, int End, float Left, float Right);
    private readonly Ink[] ink;
    private readonly SweepSpan[] spans;
    private readonly record struct Interval(int Start, int End);
    private readonly Interval[] animated, masks;
    private readonly float feather;
    private readonly bool backing;
    private readonly CanvasSolidColorBrush bright, dim;
    private readonly CanvasLinearGradientBrush sweep;

    private WordSweep(ICanvasResourceCreator device, Ink[] ink, SweepSpan[] spans, float lineHeight, bool backing)
    {
        this.ink = ink;
        this.spans = spans;
        this.backing = backing;
        masks = Merge(spans.Select(s => new Interval(s.Start, s.End)));
        animated = Merge(masks.Concat(ink.Select(g => new Interval(g.Motion.First, g.Motion.Last))));
        feather = lineHeight * .5f;
        bright = new(device, White(.96));
        dim = new(device, White(.384));
        sweep = new(device, bright.Color, dim.Color);
    }

    public static WordSweep? Create(ICanvasResourceCreatorWithDpi device, Line line, CanvasTextLayout layout, float size)
    {
        var tokens = Syllable.Split(line);
        if (tokens.Length == 0) return null;
        var collector = new LyricGlyphs(device.Dpi);
        layout.DrawToTextRenderer(collector, 0, 0);
        if (collector.Unsupported || collector.Pieces.Count == 0) return null;
        var ink = collector.Pieces.Where(g => g.Character < line.Text.Length && !char.IsWhiteSpace(line.Text, g.Character))
            .OrderBy(g => g.Character).ToArray();
        if (ink.Length == 0) return null;

        List<SweepSpan> spans = [];
        int piece = 0;
        float path = 0;
        for (int start = 0; start < tokens.Length;)
        {
            // Syllables of one Latin word share a long-note accent, while
            // retaining their own timings for the sweep and ordinary lift.
            int stop = start + 1;
            bool accent = false;
            int begin = tokens[start].Start, end = tokens[start].End;
            while (stop < tokens.Length && tokens[stop - 1].To == tokens[stop].From &&
                !tokens[stop - 1].Cjk && !tokens[stop].Cjk) stop++;
            int first = piece;
            for (int k = start; k < stop; k++)
            {
                var token = tokens[k];
                int boundary = k + 1 == tokens.Length ? int.MaxValue : tokens[k + 1].From;
                begin = Min(begin, token.Start);
                end = Max(end, token.End);
                accent |= token.End - token.Start >= 1000 && (token.Cjk || token.To - token.From is >= 2 and <= 7);
                float left = spans.Count == 0 ? 0 : spans[^1].Right;
                if (piece > 0 && ink[piece - 1].End > token.From)
                {
                    var joint = ink[piece - 1];
                    joint.Motion = joint.Motion with { End = Max(joint.Motion.End, token.End) };
                }
                while (piece < ink.Length && ink[piece].Character < boundary)
                {
                    var g = ink[piece++];
                    g.Motion = new(token.Start, token.End);
                    g.Path = path;
                    path += g.Width;
                }
                // If a timing boundary falls inside a ligature, let the
                // gradient travel across it in stages. The glyph stays whole.
                float right = path;
                if (piece > 0 && ink[piece - 1].End > boundary)
                {
                    var joint = ink[piece - 1];
                    right = joint.Path + joint.Width * (boundary - joint.Character) / (joint.End - joint.Character);
                }
                if (right > left) spans.Add(new(token.Start, token.End, left, right));
            }
            accent |= end - begin >= 1000 && piece - first is >= 2 and <= 7;
            if (accent)
            {
                for (int i = first; i < piece; i++)
                    ink[i].Motion = ink[i].Motion.Emphasize(begin, end, stop == tokens.Length, i - first, piece - first);
            }
            start = stop;
        }
        if (spans.Count == 0) return null;
        return new(device, ink, spans.ToArray(), layout.LineSpacing > 0 ? layout.LineSpacing : size * 1.2f, line.Backing);
    }

    private static Interval[] Merge(IEnumerable<Interval> spans)
    {
        List<Interval> windows = [];
        foreach (var span in spans.OrderBy(s => s.Start))
        {
            if (span.End <= span.Start) continue;
            if (windows.Count == 0 || windows[^1].End < span.Start) windows.Add(span);
            else if (windows[^1].End < span.End) windows[^1] = new(windows[^1].Start, span.End);
        }
        return windows.ToArray();
    }

    // The key stops changing between notes, including when another layer is
    // ticking. Under reduced motion only the actual mask spans can wake us.
    public int Sample(int ms, bool reduced, ref int due, out bool moving)
    {
        int sample = -1;
        foreach (var window in reduced ? masks : animated)
        {
            if (window.Start > ms)
            {
                due = Min(due, window.Start);
                break;
            }
            if (ms < window.End) { moving = true; return ms; }
            sample = window.End;
        }
        moving = false;
        return sample;
    }

    internal float Front(int ms)
    {
        float x = -1.5f * feather;
        for (int i = 0; i < spans.Length; i++)
        {
            var s = spans[i];
            if (ms < s.Start) break;
            float right = i + 1 == spans.Length ? s.Right + .5f * feather : s.Right;
            if (ms < s.End)
            {
                float left = i == 0 ? x : s.Left;
                return left + (right - left) * Phase(ms, s.Start, s.End);
            }
            x = right;
        }
        return x;
    }

    public void Draw(CanvasDrawingSession ds, int ms, bool reduced)
    {
        float x = Front(ms);
        foreach (var g in ink) g.Draw(ds, bright, dim, sweep, x, feather, ms, backing, reduced);
    }

    public void Dispose()
    {
        foreach (var g in ink) g.Dispose();
        sweep.Dispose();
        dim.Dispose();
        bright.Dispose();
    }
}
