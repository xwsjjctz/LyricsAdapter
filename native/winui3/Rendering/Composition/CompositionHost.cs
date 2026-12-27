// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.UI.Composition;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;
using System.Numerics;
using Windows.Foundation;
using Microsoft.Graphics.DirectX;
using static LyricsAdapter.WinUI.Rendering.Geometry;

namespace LyricsAdapter.WinUI.Rendering;

// The XAML element stays between CanvasControl (input, device and fallback)
// and the native button peers. Never replace the framework's own visual.
internal sealed class CompositionHost : IDisposable
{
    private readonly UIElement element;
    private readonly ContainerVisual tree;
    public Compositor Compositor { get; }
    public ContainerVisual Root { get; }
    public ContainerVisual Controls { get; }
    public ContainerVisual Overlays { get; }
    public CompositionGraphicsDevice Graphics { get; }
    public float Dpi { get; }

    public CompositionHost(UIElement element, CanvasDevice device, float dpi)
    {
        this.element = element;
        Dpi = dpi;
        Compositor = ElementCompositionPreview.GetElementVisual(element).Compositor;
        Graphics = CanvasComposition.CreateCompositionGraphicsDevice(Compositor, device);
        tree = Compositor.CreateContainerVisual();
        Root = Group(tree);
        Controls = Group(tree);
        Overlays = Group(tree);
        ElementCompositionPreview.SetElementChildVisual(element, tree);
    }

    public ContainerVisual Group(ContainerVisual? parent = null)
    {
        var group = Compositor.CreateContainerVisual();
        (parent ?? Root).Children.InsertAtTop(group);
        return group;
    }

    public void Dispose()
    {
        ElementCompositionPreview.SetElementChildVisual(element, null);
        tree.Children.RemoveAll();
        Overlays.Dispose();
        Controls.Dispose();
        Root.Dispose();
        tree.Dispose();
        Graphics.Dispose();
    }
}

// All coordinates outside this class are DIPs. Only the Win2D surface and
// update rectangle are in pixels. The local origin is the layer's top left.
internal sealed partial class SurfaceLayer : IDisposable
{
    private readonly CompositionHost host;
    private readonly ContainerVisual parent;
    private CompositionDrawingSurface? surface;
    private Size pixels;
    public SpriteVisual Visual { get; }
    public CompositionSurfaceBrush Brush { get; }

    public SurfaceLayer(CompositionHost host, ContainerVisual? parent = null)
    {
        this.host = host;
        this.parent = parent ?? host.Root;
        Brush = host.Compositor.CreateSurfaceBrush();
        Brush.Stretch = CompositionStretch.Fill;
        Visual = host.Compositor.CreateSpriteVisual();
        Visual.Brush = Brush;
        this.parent.Children.InsertAtTop(Visual);
    }

    public CanvasDrawingSession Begin(Rect box, float? renderDpi = null)
    {
        float dpi = renderDpi ?? host.Dpi;
        double scale = dpi / 96d;
        // Snap native-resolution surfaces outwards to device pixels. Stretching
        // a rounded texture onto fractional bounds would soften text on hover.
        double x = Math.Floor(box.Left * scale), y = Math.Floor(box.Top * scale);
        var size = new Size(Math.Max(1, Math.Ceiling(box.Right * scale) - x),
            Math.Max(1, Math.Ceiling(box.Bottom * scale) - y));
        if (!renderDpi.HasValue)
            box = new(x / scale, y / scale, size.Width / scale, size.Height / scale);
        if (surface == null)
        {
            surface = host.Graphics.CreateDrawingSurface(size, DirectXPixelFormat.B8G8R8A8UIntNormalized,
                DirectXAlphaMode.Premultiplied);
            Brush.Surface = surface;
            pixels = size;
        }
        else if (size != pixels)
        {
            surface.Resize(new((int)size.Width, (int)size.Height));
            pixels = size;
        }
        Visual.Offset = new(box.X(), box.Y(), 0);
        Visual.Size = new(box.W(), box.H());
        var ds = CanvasComposition.CreateDrawingSession(surface, new Rect(0, 0, pixels.Width, pixels.Height), dpi);
        ds.Clear(Microsoft.UI.Colors.Transparent);
        ds.Transform = Matrix3x2.CreateTranslation(-box.X(), -box.Y());
        return ds;
    }

    public void Dispose()
    {
        ReleaseLight();
        parent.Children.Remove(Visual);
        Visual.Dispose();
        Brush.Dispose();
        surface?.Dispose();
    }
}
