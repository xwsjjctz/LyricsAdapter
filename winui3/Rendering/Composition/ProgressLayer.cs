// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.WinUI.Playback;
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using Windows.UI;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

internal readonly record struct SliderStyle(float Height, Color Fill, float HalfThumb, float Radius);

// Animate the width of a rounded shape instead of scaling its end caps.
// The thumb has its own end stops, matching the pointer-driven Win2D slider.
internal sealed class ProgressLayer : IDisposable
{
    private readonly CompositionHost host;
    private readonly ContainerVisual parent;
    private readonly ShapeVisual fill;
    private readonly CompositionRoundedRectangleGeometry shape;
    private readonly CompositionSpriteShape sprite;
    private readonly CompositionColorBrush ink;
    private readonly SurfaceLayer thumb;
    private (Rect Track, SliderStyle Style, double Duration, double? Preview, int Revision) previous;

    public ProgressLayer(CompositionHost host, ContainerVisual parent)
    {
        this.host = host;
        this.parent = parent;
        var compositor = host.Compositor;
        fill = compositor.CreateShapeVisual();
        shape = compositor.CreateRoundedRectangleGeometry();
        sprite = compositor.CreateSpriteShape(shape);
        ink = compositor.CreateColorBrush();
        sprite.FillBrush = ink;
        fill.Shapes.Add(sprite);
        parent.Children.InsertAtTop(fill);
        thumb = new(host, parent);
    }

    public void Update(Rect track, SliderStyle style, Player player, double? preview, int revision)
    {
        double time = preview ?? player.Position;
        double rate = preview.HasValue ? 0 : player.Rate;
        double duration = player.Duration;
        var next = (track, style, duration, preview, revision);
        if (previous == next) return;
        float width = track.W(), height = style.Height;
        float x = width * (float)Math.Clamp(duration > 0 ? time / duration : 0, 0, 1);
        float y = track.MidY();
        var c = host.Compositor;
        float half = style.HalfThumb, r = style.Radius;
        if (previous.Style != style || previous.Track != track)
        {
            ink.Color = style.Fill;
            shape.CornerRadius = new(height / 2);
            fill.Offset = new(track.X(), y - height / 2, 0);
            fill.Size = new(width, height);
            thumb.Visual.IsVisible = half > 0;
            if (half > 0)
            {
                using var ds = thumb.Begin(new(0, 0, half * 2 + 8, r * 2 + 8));
                Rect knob = new(4, 4, half * 2, r * 2);
                ds.Shadow(knob, r, 3, 1, .16f);
                ds.FillRoundedRectangle(knob, r, r, White());
            }
        }
        previous = next;
        Vector3 At(float center) => new(track.X() + Math.Clamp(center, half, width - half) - half - 4, y - r - 4, 0);
        shape.StopAnimation(nameof(shape.Size));
        shape.Size = new(x, height);
        if (half > 0)
        {
            thumb.Visual.StopAnimation(nameof(Visual.Offset));
            thumb.Visual.Offset = At(x);
        }
        if (rate <= 0 || width <= x || duration - time < .01) return;
        var remaining = TimeSpan.FromSeconds(Math.Clamp((duration - time) / rate, .01, 86_400));
        using var linear = c.CreateLinearEasingFunction();
        using var grow = c.CreateVector2KeyFrameAnimation();
        grow.InsertKeyFrame(0, shape.Size);
        grow.InsertKeyFrame(1, new(width, height), linear);
        grow.Duration = remaining;
        shape.StartAnimation(nameof(shape.Size), grow);
        if (half <= 0 || x >= width - half) return;
        using var move = c.CreateVector3KeyFrameAnimation();
        move.InsertKeyFrame(0, At(x));
        if (x < half) move.InsertKeyFrame((half - x) / (width - x), At(half), linear);
        move.InsertKeyFrame((width - half - x) / (width - x), At(width), linear);
        move.InsertKeyFrame(1, At(width), linear);
        move.Duration = remaining;
        thumb.Visual.StartAnimation(nameof(Visual.Offset), move);
    }

    public void Dispose()
    {
        thumb.Dispose();
        parent.Children.Remove(fill);
        fill.Dispose();
        sprite.Dispose();
        shape.Dispose();
        ink.Dispose();
    }
}
