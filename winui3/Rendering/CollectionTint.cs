// SPDX-License-Identifier: GPL-3.0-only
// Same two-hue histogram as SwiftUI CollectionTint, on decoded BGRA bytes.
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Windows.UI;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal readonly record struct CollectionTint(Color Main, Color Secondary)
{
    public Color PosterStart { get; private init; }
    public Color PosterEnd { get; private init; }
    public static readonly CollectionTint PosterDefault = new(Tone(33), Tone(61))
    {
        PosterStart = Tone(-118, .46, .32), PosterEnd = Tone(-83, .48, .16)
    };
    public static CollectionTint? Sample(byte[] pixels, int width, int height)
    {
        var buckets = new (double Weight, double X, double Y)[12];
        for (int y = 0; y < 24; y++)
        for (int x = 0; x < 24; x++)
        {
            int i = ((2 * y + 1) * height / 48 * width + (2 * x + 1) * width / 48) * 4;
            if (pixels[i + 3] < 128) continue;
            double b = pixels[i], g = pixels[i + 1], r = pixels[i + 2];
            double high = Max(r, Max(g, b)), delta = high - Min(r, Min(g, b)), value = high / pixels[i + 3];
            if (value < .12 || delta / high < .18) continue;
            double sector = high == r ? (g - b) / delta : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4;
            double hue = (sector + 6) % 6, weight = delta / high * Sqrt(value);
            ref var bin = ref buckets[(int)(hue * 2) % 12];
            bin.Weight += weight;
            bin.X += Cos(hue * PI / 3) * weight;
            bin.Y += Sin(hue * PI / 3) * weight;
        }
        Array.Sort(buckets, (a, b) => b.Weight.CompareTo(a.Weight));
        if (buckets[0].Weight == 0) return null;
        double Hue(int i) => Atan2(buckets[i].Y, buckets[i].X) * 180 / PI;
        double main = Hue(0), second = buckets[1].Weight >= buckets[0].Weight * .12 ? Hue(1) : main + 28;
        return new(Tone(main), Tone(second))
        {
            PosterStart = Tone(main, .46, .32), PosterEnd = Tone(second, .48, .16)
        };
    }

    // The collection accent is HSL(hue, 88%, 64%) expressed as HSV.
    private static Color Tone(double hue, double saturation = .6336 / .9568, double brightness = .9568)
    {
        byte Channel(int n)
        {
            double k = (n + (Round(hue) + 360) / 30) % 12;
            double mix = (1 + Clamp(Min(k - 3, 9 - k), -1, 1)) / 2;
            return (byte)Round(255 * brightness * (1 - saturation * mix));
        }
        return Paint.Rgb(Channel(0), Channel(8), Channel(4));
    }

    public void Draw(CanvasDrawingSession ds, Layout layout)
    {
        float height = layout.Sleeve + layout.Height * .1f + 50;
        void Glow(Color color, float center, float width, float radius)
        {
            var transparent = color;
            transparent.A = 0;
            using var brush = new CanvasRadialGradientBrush(ds, color, transparent)
            {
                Center = new(layout.Sidebar + layout.Pane * center, 0),
                RadiusX = layout.Pane * width, RadiusY = height * radius
            };
            ds.FillRectangle(layout.Sidebar, 0, layout.Pane, height, brush);
        }
        using var layer = ds.CreateLayer(.13f);
        Glow(Secondary, .04f, .58f, .92f);
        Glow(Main, .95f, .72f, .98f);
    }
}
