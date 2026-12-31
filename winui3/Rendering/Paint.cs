// SPDX-License-Identifier: GPL-3.0-only
using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Effects;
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
        using var path = corner > 0 ? PanelShape(ds, dest, corner) : null;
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
    // Match the diagonal inset of the old circular radius. Glass.hlsl uses
    // the same extent for the x³ + y³ = 1 corner and its optical normal.
    public static float CornerExtent(Rect box, float radius) =>
        Math.Min(1.419748f * radius, Math.Min(box.W(), box.H()) * .5f);

    public static CanvasGeometry PanelShape(ICanvasResourceCreator device, Rect box, float radius) =>
        PanelShape(device, box, new Vector4(radius));

    // Clockwise, starting at the top left. In a four-cover collage the
    // outer corners remain continuous while the inner edges meet squarely.
    public static CanvasGeometry PanelShape(ICanvasResourceCreator device, Rect box, Vector4 radii)
    {
        if (radii == Vector4.Zero) return CanvasGeometry.CreateRectangle(device, box);
        using var path = new CanvasPathBuilder(device);
        // Two mirrored cubics per corner. The first three points are
        // collinear at each straight edge (zero curvature). At the diagonal
        // the halves share a tangent and the same curvature by reflection.
        const float mid = .793700526f; // cube root of 1/2
        const float inner = 2 * mid - 1;
        const float outer = inner - 6 * (1 - mid) * (1 - mid) / mid;
        void Corner(Vector2 corner, Vector2 first, Vector2 last, float radius)
        {
            if (radius < .01f) { path.AddLine(corner); return; }
            float r = CornerExtent(box, radius);
            var a = first * r;
            var b = last * r;
            var origin = corner - a - b;
            path.AddLine(origin + a);
            path.AddCubicBezier(origin + a + outer * b, origin + a + inner * b, origin + mid * (a + b));
            path.AddCubicBezier(origin + b + inner * a, origin + b + outer * a, origin + b);
        }
        float left = box.X(), top = box.Y(), right = box.Right.F(), bottom = box.Bottom.F();
        Vector2 x = Vector2.UnitX, y = Vector2.UnitY;
        path.BeginFigure(new Vector2(left + CornerExtent(box, radii.X), top));
        Corner(new(right, top), -y, x, radii.Y);
        Corner(new(right, bottom), x, y, radii.Z);
        Corner(new(left, bottom), y, -x, radii.W);
        Corner(new(left, top), -x, -y, radii.X);
        path.EndFigure(CanvasFigureLoop.Closed);
        return CanvasGeometry.CreatePath(path);
    }

    public static void SoftShadow(this CanvasDrawingSession ds, CanvasGeometry shape, Rect bounds,
        float blur, float offset, float opacity)
    {
        if (opacity <= 0) return;
        using var mask = new CanvasCommandList(ds);
        using (var draw = mask.CreateDrawingSession()) draw.FillGeometry(shape, Black(opacity));
        using var soft = new GaussianBlurEffect { Source = mask, BlurAmount = blur, Optimization = EffectOptimization.Speed };
        var area = bounds.Inset(-3 * blur);
        ds.DrawImage(soft, new Vector2(area.X(), area.Y() + offset), area);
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
