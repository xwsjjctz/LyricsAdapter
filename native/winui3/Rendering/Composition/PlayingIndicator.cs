// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed class PlayingIndicator(CompositionHost host) : IDisposable
{
    private readonly ContainerVisual group = host.Group();
    private readonly List<ShapeVisual> shapes = [];
    private InsetClip? clip;
    private (Rect Box, bool List, bool Moving) key;
    private float level = -1;

    public void Place(Rect box, bool list, float top, bool moving)
    {
        float insetTop = Math.Max(0, top - box.Y());
        if (key == (box, list, moving) && (clip == null || clip.TopInset == insetTop)) return;
        bool reuse = clip != null && key.List == list && key.Moving == moving &&
            key.Box.Width == box.Width && key.Box.Height == box.Height;
        key = (box, list, moving);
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
        if (list)
        {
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
        else if (moving)
        {
            // The always-visible inner strokes are already on the poster.
            // Keep the audio-responsive contours, varying only their opacity.
            for (int n = 1; n <= 29; n = n == 1 ? 9 : n + 2)
            {
                var glow = Shape();
                glow.Size = new(box.W(), box.H());
                glow.Opacity = 0;
                var rect = c.CreateRectangleGeometry();
                var inset = n == 1 ? 1.5f : n;
                rect.Offset = new(inset);
                rect.Size = Vector2.Max(Vector2.Zero, glow.Size - new Vector2(2 * inset));
                var stroke = c.CreateSpriteShape(rect);
                stroke.StrokeBrush = c.CreateColorBrush(Rgb(247, 158, 214, n == 1 ? 1 : .6 / n));
                stroke.StrokeThickness = n == 1 ? 3 : 2;
                glow.Shapes.Add(stroke);
            }
        }
    }

    private ShapeVisual Shape()
    {
        var shape = host.Compositor.CreateShapeVisual();
        group.Children.InsertAtTop(shape);
        shapes.Add(shape);
        return shape;
    }

    public bool Metered => !key.List && shapes.Count > 0;

    public void Level(float value)
    {
        if (!Metered || Math.Abs(level - value) < .002f) return;
        level = value;
        shapes[0].Opacity = value;
        for (int i = 1; i < shapes.Count; i++)
            shapes[i].Opacity = 7 + 2 * i <= 8 + value * 22 ? 1 : 0;
    }

    private void Clear()
    {
        group.Children.RemoveAll();
        group.Clip = null;
        clip?.Dispose();
        clip = null;
        foreach (var shape in shapes) shape.Dispose();
        shapes.Clear();
        level = -1;
    }

    public void Dispose()
    {
        Clear();
        host.Root.Children.Remove(group);
        group.Dispose();
    }
}
