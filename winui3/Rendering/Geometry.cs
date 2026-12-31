// SPDX-License-Identifier: GPL-3.0-only
// Layout and timing ported from swiftui/Sources/LyricsAdapter/{FocusMotion,LibraryStyle,CollectionArtwork}.swift.
using System.Numerics;
using Windows.Foundation;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal static class Geometry
{
    public static float F(this double v) => (float)v;
    public static float X(this Rect r) => (float)r.X;
    public static float Y(this Rect r) => (float)r.Y;
    public static float W(this Rect r) => (float)r.Width;
    public static float H(this Rect r) => (float)r.Height;
    public static float MidX(this Rect r) => (float)(r.X + r.Width * .5);
    public static float MidY(this Rect r) => (float)(r.Y + r.Height * .5);
    public static Vector2 Center(this Rect r) => new(r.MidX(), r.MidY());
    public static Rect Shift(this Rect r, double dx, double dy) => new(r.X + dx, r.Y + dy, r.Width, r.Height);
    public static Rect Inset(this Rect r, double d) => new(r.X + d, r.Y + d, Max(0, r.Width - 2 * d), Max(0, r.Height - 2 * d));
    public static Rect Box(double x, double y, double w, double h) => new(x - w / 2, y - h / 2, w, h);
    public static double Lerp(double a, double b, double t) => a + (b - a) * t;
    public static Rect Mix(Rect a, Rect b, double t) => new(Lerp(a.X, b.X, t), Lerp(a.Y, b.Y, t),
        Lerp(a.Width, b.Width, t), Lerp(a.Height, b.Height, t));
    public static float Phase(double t, double a = 0, double b = 1) => (float)Clamp((t - a) / (b - a), 0, 1);
    public static float Smooth(float t) => t * t * t * (10 + t * (-15 + 6 * t));

    // Cubic bezier timing functions take a time coordinate, not the curve parameter.
    public static float Ease(double time, double x1, double x2, double y1 = 0, double y2 = 1)
    {
        if (time <= 0 || time >= 1) return Phase(time);
        static double Sample(double t, double a, double b) => 3 * (1 - t) * t * ((1 - t) * a + t * b) + t * t * t;
        double lo = 0, hi = 1;
        for (int i = 0; i < 16; i++)
        {
            double t = (lo + hi) * .5;
            if (Sample(t, x1, x2) < time) lo = t;
            else hi = t;
        }
        return (float)Sample((lo + hi) * .5, y1, y2);
    }
}

internal readonly record struct Layout(float Width, float Height, bool Grouped = false)
{
    public bool Portrait => Width <= Height;
    public bool Narrow => Width < 1080;
    public float Scale => Portrait ? 1 : MathF.Round(Clamp(Min(Width / 1200, Height / 800), 1, 1.35f), 3);
    public Rect Screen => new(0, 0, Width, Height);
    public Rect Bar => Geometry.Box(Width / 2, Height - 50, Min(720, Width - 40), 72);
    public Rect Source => new(Bar.X + 14, Bar.MidY() - 22.5, 44, 44);
    public Rect Footer => Portrait ? Geometry.Box(Width / 2, Height - 129, Min(480, Width - 40), 210)
        : Geometry.Box(Width / 2, Height - 72 * Scale, 350 * Scale, 96 * Scale);

    private float Content => Min(Width, 1280 * Scale);
    private float Gap => Narrow ? Clamp(Width * .04f, 20, 48) : 64 * Scale;
    private float Left => (Width - Content) / 2 + 24 * Scale;
    private float First => (Content - 48 * Scale - Gap) * (Narrow ? .44f : .47f);
    public Rect Lyrics => Portrait ? new(20, 156, Width - 40, Height - 156)
        : new(Left + First + Gap, 48 * Scale, Content - 48 * Scale - First - Gap, Height - 48 * Scale);
    public float LyricAnchor => Portrait ? .1f * Lyrics.H() : .46f * Max(0, Height - 144 * Scale);
    public float Title => Portrait ? 20 : Narrow ? 24 : 30 * Scale;
    public float Artist => Portrait ? 14 : Narrow ? 16 : 18 * Scale;
    public float MetadataGap => Narrow ? 20 : 28 * Scale;
    public float MetadataWidth => Portrait ? Width - 142 : Min(380 * Scale, Width * .40f);
    public Rect Artwork(float metadataHeight, bool lyrics)
    {
        if (Portrait) return new(20, 56, 88, 88);
        float edge = Narrow ? Clamp(Max(Width * .27f, Width * .75f - 470), 140, 340) : 340 * Scale;
        edge = Min(edge, Max(108, Height - metadataHeight - MetadataGap - 120));
        return Geometry.Box(lyrics ? Left + First / 2 : Width / 2,
            48 * Scale + (Height - 144 * Scale - metadataHeight - MetadataGap) / 2, edge, edge);
    }

    public float Sidebar => Portrait ? 0 : Clamp(Width * .19f, 160, 232);
    public float Pane => Width - Sidebar;
    public bool WidePortrait => Portrait && !Grouped && Pane >= 900;
    public float HeaderColumn => WidePortrait ? Clamp(Pane * .28f, 260, 340) : 0;
    public float Sleeve => WidePortrait ? HeaderColumn - 48 : Portrait ? Clamp(Pane * .26f, 112, 220) : Clamp(Min(Pane * .076f, Height * .11f), 52, 88);
    public float HeadingSize => WidePortrait ? 26 : Portrait ? Clamp(Pane * .0675f, 24, 32) : Clamp(Min(Pane * .032f, Height * .046f), 22, 34);
    public float HeadingTop => 38 + (Portrait ? 20 : Clamp(Height * .02f, 10, 22));
    public float HeadingEnd => HeadingTop + Sleeve + (Portrait ? 24 : Clamp(Height * .03f, 14, 30));
    // Cap the banner and rows together. The locate button tracks the
    // leading edge of the duration column, including on wide monitors.
    public float ListMargin => Portrait || Grouped ? 0 : Max(0, Pane - 1200) / 2 + Clamp(Pane * .04f - 22, 0, 36);
    public float DurationWidth => Pane <= 480 ? 52 : 72;
    public float ColumnGap => Pane <= 480 ? 8 : 16;
    public float LocateInset => ListMargin + 22 + DurationWidth;
    public float RowsTop => (Grouped ? 84 : WidePortrait ? 38 : HeadingEnd) + (Pane <= 480 ? 16 : 37);
    public const int Row = 53;
    public Rect RowRect(int i, double scroll) => new(Sidebar + ListMargin + HeaderColumn + 14,
        RowsTop + i * Row - scroll, Pane - 2 * ListMargin - HeaderColumn - 28, Row);
    public Rect Thumb(int i, double scroll) => new(RowRect(i, scroll).X + 8, RowsTop + i * Row + 6.5 - scroll, 40, 40);
}

internal sealed class FocusMotion
{
    public bool Open { get; private set; }
    public bool Glass { get; private set; } = true;
    private double start, from;
    public double Fraction(double now) => Math.Clamp(from + (Open ? 1 : -1) * Max(0, now - start) / (Glass ? .45 : .6), 0, 1);
    public bool Moving(double now) => Fraction(now) != (Open ? 1 : 0);
    public void Set(bool open, double now, bool glass, bool instant)
    {
        from = instant ? (open ? 1 : 0) : Fraction(now);
        Open = open;
        Glass = glass;
        start = now;
    }
}
