// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class SurfaceLayer
{
    private const float LightRange = 416;
    private SurfaceLayer? rim;
    private CompositionRadialGradientBrush? spot;
    private CompositionMaskBrush? light;
    private (Rect Box, float Radius, Material Kind, Rect Navigation) lightKey;
    private Point lastPointer = new(-1, -1);

    public void Light(Materials fx, CanvasRenderTarget source, Rect box, float radius, Material kind,
        Point pointer, bool disabled, Rect navigation = default)
    {
        if (disabled || !fx.HasLens || pointer.X < 0 || !box.Inset(-LightRange).Contains(pointer))
        {
            if (rim != null && rim.Visual.IsVisible) rim.Visual.IsVisible = false;
            return;
        }
        if (rim == null)
        {
            var c = host.Compositor;
            rim = new(host, Visual);
            spot = c.CreateRadialGradientBrush();
            spot.MappingMode = CompositionMappingMode.Absolute;
            spot.EllipseRadius = new(LightRange);
            // Sample the same falloff as Glass.hlsl. Tint the highlight with
            // white at reduced opacity so the material below supplies its hue.
            for (int i = 0; i <= 24; i++)
            {
                float t = i / 24f;
                double opacity = i == 24 ? 0 : .78 * Pow(2, -Pow(t * LightRange, 2) / 16500);
                spot.ColorStops.Add(c.CreateColorGradientStop(t, White(opacity)));
            }
            light = c.CreateMaskBrush();
            light.Mask = rim.Brush;
            light.Source = spot;
            rim.Visual.Brush = light;
        }
        var key = (box, radius, kind, navigation);
        if (lightKey != key)
        {
            using var ds = rim.Begin(box);
            var offset = rim.Visual.Offset - Visual.Offset;
            rim.Visual.Offset = offset;
            fx.LightMask(ds, source, box, radius, kind);
            if (navigation.Width > 0)
                fx.LightMask(ds, source, navigation, 14, Material.Navigation);
            lightKey = key;
            lastPointer = new(-1, -1);
        }
        if (!rim.Visual.IsVisible) rim.Visual.IsVisible = true;
        if (lastPointer == pointer) return;
        lastPointer = pointer;
        var origin = Visual.Offset + rim.Visual.Offset;
        spot!.EllipseCenter = new Vector2((float)pointer.X - origin.X, (float)pointer.Y - origin.Y);
    }

    private void ReleaseLight()
    {
        rim?.Dispose();
        light?.Dispose();
        spot?.Dispose();
    }
}
