// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed class PlayingIndicator(CompositionHost host) : IDisposable
{
    private readonly ContainerVisual group = host.Group();
    private readonly List<ShapeVisual> shapes = [];
    private InsetClip? clip;
    private (Rect Box, bool Moving) key;

    public void Place(Rect box, float top, bool moving)
    {
        float insetTop = Math.Max(0, top - box.Y());
        if (key == (box, moving) && (clip == null || clip.TopInset == insetTop)) return;
        bool reuse = clip != null && key.Moving == moving &&
            key.Box.Width == box.Width && key.Box.Height == box.Height;
        key = (box, moving);
        group.Offset = new(box.X(), box.Y(), 0);
        if (reuse)
        {
            // Scrolling moves the container without restarting the bar waves.
            clip!.TopInset = insetTop;
            return;
        }
        Clear();
        if (box.Width <= 0) return;
        var c = host.Compositor;
        group.Size = new(box.W(), box.H());
        group.Clip = clip = c.CreateInsetClip(0, insetTop, 0, 0);
        for (int i = 0; i < 3; i++)
        {
            float height = i == 1 ? 16 : i == 2 ? 11 : 9;
            var bar = Shape();
            var pill = c.CreateRoundedRectangleGeometry();
            bar.Size = pill.Size = new(3.5f, height);
            pill.CornerRadius = new(1.5f);
            bar.Offset = new(box.W() / 2 + 5.5f * (i - 1) - 1.75f, box.H() / 2 + 8 - height, 0);
            bar.CenterPoint = new(0, height, 0);
            var part = c.CreateSpriteShape(pill);
            part.FillBrush = c.CreateColorBrush(White());
            bar.Shapes.Add(part);
            if (!moving) continue;
            using var wave = c.CreateScalarKeyFrameAnimation();
            using var linear = c.CreateLinearEasingFunction();
            for (int j = 0; j <= 36; j++)
            {
                float t = j / 36f;
                wave.InsertKeyFrame(t, .8f - .45f * MathF.Cos((t + i / 6f) * MathF.Tau), linear);
            }
            wave.Duration = TimeSpan.FromSeconds(1.8);
            wave.IterationBehavior = AnimationIterationBehavior.Forever;
            bar.StartAnimation("Scale.Y", wave);
        }
    }

    private ShapeVisual Shape()
    {
        var shape = host.Compositor.CreateShapeVisual();
        group.Children.InsertAtTop(shape);
        shapes.Add(shape);
        return shape;
    }

    private void Clear()
    {
        group.Children.RemoveAll();
        group.Clip = null;
        clip?.Dispose();
        clip = null;
        foreach (var shape in shapes) shape.Dispose();
        shapes.Clear();
    }

    public void Dispose()
    {
        Clear();
        host.Root.Children.Remove(group);
        group.Dispose();
    }
}
