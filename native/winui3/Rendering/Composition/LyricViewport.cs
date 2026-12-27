// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// SourceVisual is detached. The visible sprite composites the rows through
// one narrow alpha ramp, including the portrait footer's wake/sleep mask.
internal sealed class LyricViewport : IDisposable
{
    private readonly CompositionHost host;
    private readonly ContainerVisual source;
    public ContainerVisual Rows { get; }
    private readonly CompositionVisualSurface content;
    private readonly CompositionSurfaceBrush brush;
    private readonly CompositionMaskBrush masked;
    private readonly SurfaceLayer ramp;
    private readonly SpriteVisual display;
    private float previousControls = -1, previousAlpha = -1;

    public LyricViewport(CompositionHost host, Rect view)
    {
        this.host = host;
        var c = host.Compositor;
        source = c.CreateContainerVisual();
        Rows = host.Group(source);
        float scale = host.Dpi / 96;
        Rows.Scale = new(scale, scale, 1);
        Rows.Offset = new(-view.X() * scale, -view.Y() * scale, 0);
        source.Size = new(view.W() * scale, view.H() * scale);
        content = c.CreateVisualSurface();
        content.SourceVisual = source;
        content.SourceSize = source.Size;
        brush = c.CreateSurfaceBrush(content);
        brush.Stretch = CompositionStretch.Fill;
        ramp = new(host);
        ramp.Visual.IsVisible = false;
        masked = c.CreateMaskBrush();
        masked.Source = brush;
        masked.Mask = ramp.Brush;
        display = c.CreateSpriteVisual();
        display.Brush = masked;
        display.Size = new(view.W(), view.H());
        display.Offset = new(view.X(), view.Y(), 0);
        host.Root.Children.InsertAtTop(display);
    }

    public void Fade(Layout layout, float alpha, float controls)
    {
        if (alpha != previousAlpha) display.Opacity = previousAlpha = alpha;
        if (!layout.Portrait) controls = 0;
        if (previousControls == controls) return;
        previousControls = controls;
        var view = layout.Lyrics;
        float top = Min(layout.Portrait ? 24 : 72, view.H() / 4);
        float bottom = Min(layout.Portrait ? 36 : 72, view.H() / 4);
        var strip = new Rect(0, 0, 2, view.Height);
        using var ds = ramp.Begin(strip);
        using var edges = new CanvasLinearGradientBrush(ds, [
            new CanvasGradientStop { Position = 0, Color = White(0) },
            new CanvasGradientStop { Position = top / view.H(), Color = White() },
            new CanvasGradientStop { Position = 1 - bottom / view.H(), Color = White() },
            new CanvasGradientStop { Position = 1, Color = White(0) }
        ]) { StartPoint = new(0, 0), EndPoint = new(0, view.H()) };
        float footer = Max(0, layout.Footer.Y() - view.Y());
        using var shield = controls > 0 ? new CanvasLinearGradientBrush(ds, White(), White(1 - controls))
        { StartPoint = new(0, footer - Clamp(footer, 1, bottom)), EndPoint = new(0, footer) } : null;
        using var clip = shield == null ? null : ds.CreateLayer(shield);
        ds.FillRectangle(strip, edges);
    }

    public void Dispose()
    {
        host.Root.Children.Remove(display);
        display.Dispose();
        masked.Dispose();
        ramp.Dispose();
        brush.Dispose();
        content.SourceVisual = null;
        content.Dispose();
        source.Children.Remove(Rows);
        Rows.Dispose();
        source.Dispose();
    }
}
