// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Effects;
using Microsoft.Graphics.Canvas.Geometry;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

internal enum Material { Bar, Focus, Sheet, Switcher }

/// <summary>All inputs live on the Win2D device. Never sample the desktop,
/// the window surface, or the render target currently being written.</summary>
internal sealed class Materials : IDisposable
{
    internal static PixelShaderEffect? Load(string name)
    {
        try { return new(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Shaders", name + ".cso"))); }
        catch (Exception ex) { Paths.Log(name, ex); return null; }
    }
    private PixelShaderEffect? glass = Load("Glass");
    private readonly GaussianBlurEffect body = new() { BorderMode = EffectBorderMode.Hard, Optimization = EffectOptimization.Speed };
    private readonly GaussianBlurEffect rim = new() { BorderMode = EffectBorderMode.Hard };
    public bool Opaque { get; set; }

    public void Glass(CanvasDrawingSession ds, CanvasRenderTarget scene, Rect rect, float radius,
        Material kind, bool light, float opacity = 1, float chrome = 1, float tintMix = 0)
    {
        if (rect.Width <= 0 || rect.Height <= 0 || opacity <= 0) return;
        bool clear = kind == Material.Focus;
        (float frost, float edge, float depth, float saturation) = kind switch
        {
            Material.Focus => (3f, .75f, 18f, 1.25f),
            Material.Sheet => (20f, 2f, 7f, 1.4f),
            Material.Switcher => (6f, 1f, 7f, 1.25f),
            _ => (12f, 2f, 12f, 1.4f)
        };
        float dpi = scene.Dpi / 96;
        using var alpha = opacity < 1 ? ds.CreateLayer(opacity) : null;
        if (chrome > 0) ds.Shadow(rect, radius, kind == Material.Sheet ? 24 : 16, kind == Material.Sheet ? 12 : 6, .24f * chrome);
        using var shape = CanvasGeometry.CreateRoundedRectangle(ds, rect, radius, radius);
        using var clip = ds.CreateLayer(1, shape);
        if (Opaque)
            ds.FillRectangle(rect, light ? Rgb(244, 244, 248) : Rgb(37, 37, 41));
        else
        {
            body.Source = scene; body.BlurAmount = frost;
            rim.Source = scene; rim.BlurAmount = edge;
            if (glass != null)
            {
                try
                {
                    glass.Source1 = body; glass.Source2 = rim;
                    glass.Source1Mapping = glass.Source2Mapping = SamplerCoordinateMapping.Offset;
                    glass.MaxSamplerOffset = (int)Math.Ceiling(depth * dpi + 2);
                    glass.Properties["Bounds"] = new Vector4(rect.Center(), rect.W() / 2, rect.H() / 2) * dpi;
                    glass.Properties["Optics"] = new Vector4(radius * dpi, depth * dpi, saturation, clear ? 1 : 0);
                    glass.Properties["Surface"] = new Vector4(scene.SizeInPixels.Width, scene.SizeInPixels.Height, dpi, chrome);
                    ds.DrawImage(glass, new Vector2(rect.X(), rect.Y()), rect);
                }
                catch (Exception ex)
                {
                    Paths.Log("glass shader", ex);
                    glass.Dispose(); glass = null;
                }
            }
            if (glass == null) ds.DrawImage(body, new Vector2(rect.X(), rect.Y()), rect);
            double shade = kind switch
            {
                Material.Focus => .035,
                Material.Sheet => light ? .42 : .36,
                _ => .30
            };
            ds.FillRectangle(rect, light ? White(shade) : Black(shade));
            if (!clear && kind != Material.Switcher)
                ds.FillRectangle(rect, light ? Rgb(245, 245, 250, .45) : Rgb(55, 55, 60, .36));
            if (tintMix > 0) ds.FillRectangle(rect, Black(tintMix * .24));
            using var sheen = Gradient(ds, rect, White((light ? .19 : .062) * chrome), White(0));
            ds.FillRectangle(rect, sheen);
        }
        if (chrome > 0)
        {
            using var shine = Gradient(ds, rect, White(.46 * chrome), White(.045 * chrome));
            ds.DrawRoundedRectangle(rect.Inset(.55), radius, radius, shine, 1.05f);
            using var line = Gradient(ds, rect, White(.23 * chrome), Black(.06 * chrome));
            ds.DrawRoundedRectangle(rect.Inset(1.25), radius, radius, line, .6f);
        }
    }

    public void Dispose()
    {
        glass?.Dispose();
        body.Dispose(); rim.Dispose();
    }
}
