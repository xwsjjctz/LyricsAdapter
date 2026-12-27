// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Composition;
using System.Numerics;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// A long instrumental break has no active glyphs. Hand its entire countdown
// to Composition once, then sleep until the upcoming line or a clock change.
internal sealed class LyricInterlude : IDisposable
{
    // Electron sets border-box on the AMLL countdown. The vertical padding
    // consumes the box before it increases its height. The dots can extend
    // past the content box and scale around the center of the wrapper.
    internal readonly record struct Dots(float Em, float Width, float WindowHeight)
    {
        private float Diameter => Clamp(WindowHeight * .01f, Em * .5f, Em * 3);
        private float Padding => Width * .05f;
        public float Height => .8f * Em + Max(Diameter, Padding);
        public float HalfWidth => Em + 1.5f * Diameter + 6;
        public float Radius => Diameter * .5f;
        public Vector2 Point(int i) => new((i - 1) * (Diameter + .25f * Em + 4) - 2, Min(Diameter, Padding) * .5f);
    }

    internal readonly record struct Cue(int Start, int End, Vector2 Center, Dots Geometry)
    {
        public float Scale(float ms)
        {
            float duration = End - Start;
            float t = ms - Start;
            float breath = 1 - .05f * MathF.Cos(2 * t * MathF.Ceiling(duration / 1500) / duration);
            float rise = 1 - MathF.Pow(2, -Min(t / 200, 10));
            float fall = Phase(ms, End - 750, End);
            float settle = 1 - .5f * fall * fall * (3.6f * fall - 2.6f);
            return .7f * breath * rise * settle;
        }
        public float Alpha(int i, float ms)
        {
            float p = (ms - Start) / (End - Start - 750);
            return Phase(ms, Start + 500, Start + 1000) * (1 - Phase(ms, End - 375, End)) *
                Clamp((3 * p - i) * .75f, .25f, 1);
        }
        public void Paint(CanvasDrawingSession ds, int ms)
        {
            float scale = Scale(ms);
            for (int i = 0; i < 3; i++)
                ds.FillCircle(Center + Geometry.Point(i) * scale, Geometry.Radius * scale, White(.96f * Alpha(i, ms)));
        }
    }

    private readonly ContainerVisual owner, group;
    private readonly SurfaceLayer[] dots = new SurfaceLayer[3];
    private readonly (Cue Cue, double Rate, int Seek) key;
    private readonly int origin;

    public bool Matches(Cue cue, double rate, int seek, int time) =>
        key == (cue, rate, seek) && (rate > 0 || origin == time);

    public LyricInterlude(CompositionHost host, ContainerVisual parent, Cue cue, int ms, double rate, int seek)
    {
        owner = parent;
        key = (cue, rate, seek);
        origin = ms;
        group = host.Group(parent);
        group.Offset = new(cue.Center, 0);
        group.Scale = new(cue.Scale(ms), cue.Scale(ms), 1);
        var c = host.Compositor;
        float r = cue.Geometry.Radius;
        for (int i = 0; i < dots.Length; i++)
        {
            var point = cue.Geometry.Point(i);
            var dot = dots[i] = new(host, group);
            using var ds = dot.Begin(new(point.X - r - 1, point.Y - r - 1, r * 2 + 2, r * 2 + 2));
            ds.FillCircle(point, r, White(.96));
            dot.Visual.Opacity = cue.Alpha(i, ms);
        }
        if (rate <= 0 || cue.End - ms < 5) return;

        using var scale = c.CreateVector3KeyFrameAnimation();
        using var opacity = c.CreateScalarKeyFrameAnimation();
        using var linear = c.CreateLinearEasingFunction();
        scale.Duration = opacity.Duration = TimeSpan.FromMilliseconds(Clamp((cue.End - ms) / rate, 5, 86400000));
        int steps = Clamp((cue.End - ms) / 55, 8, 192);
        for (int i = 0; i < dots.Length; i++)
        {
            for (int j = 0; j <= steps; j++)
            {
                float p = j / (float)steps;
                float at = ms + (cue.End - ms) * p;
                if (i == 0)
                {
                    float size = cue.Scale(at);
                    scale.InsertKeyFrame(p, new(size, size, 1), linear);
                }
                opacity.InsertKeyFrame(p, cue.Alpha(i, at), linear);
            }
            dots[i].Visual.StartAnimation(nameof(Visual.Opacity), opacity);
        }
        group.StartAnimation(nameof(Visual.Scale), scale);
    }

    public void Dispose()
    {
        foreach (var dot in dots) dot.Dispose();
        owner.Children.Remove(group);
        group.Dispose();
    }
}
