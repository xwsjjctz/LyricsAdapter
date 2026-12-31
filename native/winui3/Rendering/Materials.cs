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

internal enum Material { Bar, Volume, Focus, Sheet, Switcher, Navigation }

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
    public Point Pointer { get; set; }
    public bool HasLens => !Opaque && glass != null;

    // Negative light intensity selects only the original continuous corner
    // and rim falloff. No blur, refraction or scene colour is evaluated here.
    public void LightMask(CanvasDrawingSession ds, CanvasRenderTarget source, Rect rect, float radius, Material kind)
    {
        if (!HasLens) return;
        RenderStats.Current?.Rim();
        float dpi = source.Dpi / 96;
        float width = kind is Material.Sheet or Material.Switcher ? 10 : kind is Material.Navigation ? 6 : 9;
        glass!.Source1 = glass.Source2 = source;
        glass.Properties["Bounds"] = new Vector4(rect.Center(), rect.W() / 2, rect.H() / 2) * dpi;
        glass.Properties["Optics"] = new Vector4(CornerExtent(rect, radius) * dpi, 0, 0, 0);
        glass.Properties["Surface"] = new Vector4(source.SizeInPixels.Width, source.SizeInPixels.Height, dpi, 1);
        glass.Properties["Light"] = new Vector4(0, 0, -1, width);
        glass.Properties["Profile"] = new Vector2(0, kind is Material.Focus or Material.Navigation ? 1 : 0);
        using var shape = PanelShape(ds, rect, radius);
        using var clip = ds.CreateLayer(1, shape);
        ds.DrawImage(glass, new Vector2(rect.X(), rect.Y()), rect);
    }

    public void Glass(CanvasDrawingSession ds, CanvasRenderTarget scene, Rect rect, float radius,
        Material kind, bool light, float opacity = 1, float chrome = 1, float tintMix = 0, Rect segment = default)
    {
        if (rect.Width <= 0 || rect.Height <= 0 || opacity <= 0) return;
        RenderStats.Current?.Glass();
        bool clear = kind is Material.Focus or Material.Switcher or Material.Navigation;
        // Blur standard deviations and optical depth are DIPs. Regular glass
        // keeps large shapes visible. Clear glass has a steeper, narrower lip.
        (float frost, float edge, float depth, float saturation, float width) = kind switch
        {
            Material.Focus => (3.2f, 1.5f, 12f, 1.06f, 9f),
            Material.Sheet => (9f, 2.6f, 13f, 1.32f, 10f),
            Material.Switcher => (4.5f, 1.9f, 13f, 1.12f, 10f),
            Material.Navigation => (7f, 3f, 6f, 1.20f, 6f),
            _ => (6.8f, 2.4f, 12f, 1.18f, 9f)
        };
        float dpi = scene.Dpi / 96;
        (float tint, float veil) = kind switch
        {
            Material.Focus => (.035f, .135f),
            Material.Sheet => light ? (.42f, .32f) : (.36f, .24f),
            Material.Switcher => (.30f, .12f),
            Material.Navigation => (light ? .51f : .38f, light ? .20f : .115f),
            _ => (.30f, light ? .26f : .19f)
        };
        using var alpha = opacity < 1 ? ds.CreateLayer(opacity) : null;
        using var shape = PanelShape(ds, rect, radius);
        var (blur, offset, alphaShadow) = kind switch
        {
            Material.Navigation => (2f, 1f, .12f),
            Material.Sheet => (13f, 9f, .23f),
            _ => (6f, 4f, .17f)
        };
        ds.SoftShadow(shape, rect, blur, offset, alphaShadow * chrome);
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
                    glass.MaxSamplerOffset = (int)Math.Ceiling((depth + 1) * dpi + 2);
                    glass.Properties["Finish"] = new Vector4(light ? 1 : 0, tint, veil, tintMix);
                    glass.Properties["Light"] = new Vector4((float)Pointer.X * dpi, (float)Pointer.Y * dpi,
                        Pointer.X >= 0 ? 1 : 0, width);
                    glass.Properties["Profile"] = new Vector2(kind is Material.Bar or Material.Volume ? 1 : 0,
                        kind is Material.Focus or Material.Navigation ? 1 : 0);
                    glass.Properties["Segment"] = new Vector4(segment.Center(), segment.W() / 2, segment.H() / 2) * dpi;
                    glass.Properties["Bounds"] = new Vector4(rect.Center(), rect.W() / 2, rect.H() / 2) * dpi;
                    glass.Properties["Optics"] = new Vector4(CornerExtent(rect, radius) * dpi, depth * dpi, saturation, clear ? 1 : 0);
                    glass.Properties["Surface"] = new Vector4(scene.SizeInPixels.Width, scene.SizeInPixels.Height, dpi, chrome);
                    ds.DrawImage(glass, new Vector2(rect.X(), rect.Y()), rect);
                }
                catch (Exception ex)
                {
                    Paths.Log("glass shader", ex);
                    glass.Dispose(); glass = null;
                }
            }
            if (glass != null) return;
            // If the GPU rejects a custom effect, keep a legible frosted panel.
            ds.DrawImage(body, new Vector2(rect.X(), rect.Y()), rect);
            ds.FillRectangle(rect, light ? White(tint) : Black(tint));
            ds.FillRectangle(rect, light || kind is Material.Focus or Material.Navigation ? White(veil) : Rgb(65, 65, 74, veil));
            if (tintMix > 0) ds.FillRectangle(rect, Black(tintMix * .24));
        }
        if (segment.Width > 0)
        {
            using var tab = PanelShape(ds, segment, segment.H() / 2);
            ds.FillGeometry(tab, Ink(light, .16));
        }
        using var shine = Gradient(ds, rect, White(.17 * chrome), Black(.045 * chrome));
        ds.DrawGeometry(shape, shine, 1.5f);
    }

    public void ReleaseSample()
    {
        if (glass != null) glass.Source1 = glass.Source2 = null;
        body.Source = rim.Source = null;
    }

    public void Dispose()
    {
        glass?.Dispose();
        body.Dispose(); rim.Dispose();
    }
}
