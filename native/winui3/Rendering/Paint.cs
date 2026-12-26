// SPDX-License-Identifier: GPL-3.0-only
using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.Text;

namespace LyricsAdapter.WinUI.Rendering;

internal static class Paint
{
    public static Color Rgb(byte r, byte g, byte b, double alpha = 1) =>
        Color.FromArgb((byte)Math.Clamp(Math.Round(255 * alpha), 0, 255), r, g, b);
    public static Color White(double alpha = 1) => Rgb(255, 255, 255, alpha);
    public static Color Black(double alpha = 1) => Rgb(0, 0, 0, alpha);
    public static Color Ink(bool light, double alpha = 1) => light ? Black(alpha) : White(alpha);
    public static Color Blue => Rgb(10, 132, 255);
    public static Color ThemeAccent(bool light, double alpha = 1) =>
        light ? Rgb(166, 41, 118, alpha) : Rgb(241, 155, 209, alpha);
    public static Color Pink => Rgb(250, 85, 133);
    public static FontWeight Weight(int value) => new() { Weight = (ushort)value };
    public static string Clock(double secs)
    {
        int total = (int)Math.Max(0, secs);
        return $"{total / 60}:{total % 60:00}";
    }
    public static void Cover(this CanvasDrawingSession ds, CanvasBitmap? image, Rect dest, float corner = 0, float opacity = 1, float zoom = 1)
    {
        if (dest.Width < .5 || dest.Height < .5 || opacity <= 0) return;
        using var path = corner > 0 ? CanvasGeometry.CreateRoundedRectangle(ds, dest, corner, corner) : null;
        using var clip = path != null ? ds.CreateLayer(1, path) : null;
        if (image == null)
        {
            ds.FillRectangle(dest, Rgb(62, 55, 75, opacity));
            return;
        }
        var size = image.Size;
        double scale = Math.Max(dest.Width / size.Width, dest.Height / size.Height) * zoom;
        ds.DrawImage(image, dest, Geometry.Box(size.Width / 2, size.Height / 2, dest.Width / scale, dest.Height / scale), opacity);
    }
    public static CanvasLinearGradientBrush Gradient(CanvasDrawingSession ds, Rect r, Color a, Color b, bool horizontal = false) =>
        new(ds, a, b) { StartPoint = new(r.X(), r.Y()), EndPoint = horizontal ? new(r.Right.F(), r.Y()) : new(r.X(), r.Bottom.F()) };
    public static CanvasTextFormat Format(float size, int weight = 400, CanvasHorizontalAlignment align = CanvasHorizontalAlignment.Left,
        string font = "Segoe UI Variable Text") => new()
        {
            FontFamily = font,
            FontSize = size,
            FontWeight = Weight(weight),
            WordWrapping = CanvasWordWrapping.NoWrap,
            TrimmingGranularity = CanvasTextTrimmingGranularity.Character,
            TrimmingSign = CanvasTrimmingSign.Ellipsis,
            HorizontalAlignment = align,
            VerticalAlignment = CanvasVerticalAlignment.Center,
            Options = CanvasDrawTextOptions.Clip
        };
    public static void Label(this CanvasDrawingSession ds, string value, Rect rect, float size, Color color, int weight = 400,
        CanvasHorizontalAlignment align = CanvasHorizontalAlignment.Left, string font = "Segoe UI Variable Text")
    {
        if (rect.Width <= 1 || rect.Height <= 1 || string.IsNullOrEmpty(value)) return;
        using var fmt = Format(size, weight, align, font);
        ds.DrawText(value, rect, color, fmt);
    }
    public static void Shadow(this CanvasDrawingSession ds, Rect rect, float radius, float width, float offset, float opacity)
    {
        // Spreading contours approximate a soft outer shadow without a full-window
        // blur pass. Draw before the opaque cover or refractive material.
        for (int i = 9; i >= 1; i--)
        {
            float d = width * i / 9;
            var r = rect.Shift(0, offset).Inset(-d);
            ds.FillRoundedRectangle(r, radius + d, radius + d, Black(opacity * (10 - i) / 48));
        }
    }
}
