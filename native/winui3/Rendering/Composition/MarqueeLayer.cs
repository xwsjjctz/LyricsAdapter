// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Composition;
using Windows.Foundation;
using Windows.UI;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

// The two-second rest is part of the compositor's repeating timeline.
// Nothing has to wake the UI thread when scrolling starts.
internal sealed class MarqueeLayer : IDisposable
{
    private readonly ContainerVisual parent, viewport, ribbon;
    private readonly InsetClip clip;
    private readonly List<SurfaceLayer> tiles = [];

    public MarqueeLayer(CompositionHost host, ContainerVisual parent, CanvasDevice device, string label,
        Rect box, float font, int weight, Color color, bool reduced)
    {
        this.parent = parent;
        viewport = host.Group(parent);
        viewport.Size = new(box.W(), box.H());
        viewport.Offset = new(box.X(), box.Y(), 0);
        viewport.Clip = clip = host.Compositor.CreateInsetClip();
        ribbon = host.Group(viewport);
        using var format = Format(font, weight);
        using var layout = new CanvasTextLayout(device, label[..Math.Min(4096, label.Length)], format, 65536, box.H());
        float distance = MathF.Ceiling(layout.LayoutBounds.W()) + 32;
        bool moves = !reduced && distance > box.Width + 33;
        float width = box.W() + (moves ? distance : 0);
        float step = MathF.Floor(4096 * 96 / host.Dpi);
        for (float x = 0; x < width; x += step)
        {
            var layer = new SurfaceLayer(host, ribbon);
            tiles.Add(layer);
            using var ds = layer.Begin(new(x, 0, Math.Min(step, width - x), box.Height));
            ds.DrawTextLayout(layout, 0, 0, color);
            if (moves) ds.DrawTextLayout(layout, distance, 0, color);
        }
        if (!moves) return;
        float period = 2 + Math.Max(5, distance / 28);
        using var animation = host.Compositor.CreateScalarKeyFrameAnimation();
        using var linear = host.Compositor.CreateLinearEasingFunction();
        animation.InsertKeyFrame(0, 0);
        animation.InsertKeyFrame(2 / period, 0, linear);
        animation.InsertKeyFrame(1, -distance, linear);
        animation.Duration = TimeSpan.FromSeconds(period);
        animation.IterationBehavior = AnimationIterationBehavior.Forever;
        ribbon.StartAnimation("Offset.X", animation);
    }

    public void Dispose()
    {
        foreach (var layer in tiles) layer.Dispose();
        parent.Children.Remove(viewport);
        viewport.Children.Remove(ribbon);
        ribbon.Dispose();
        viewport.Dispose();
        clip.Dispose();
    }
}
