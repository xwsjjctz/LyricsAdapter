// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private readonly Dictionary<string, ButtonLayer> buttonLayers = [];

    private void ComposeButtons(CompositionHost layers, ContainerVisual group)
    {
        foreach (var (key, area) in Buttons())
        {
            if (!buttonLayers.TryGetValue(key, out var layer))
                buttonLayers[key] = layer = new(layers, group);

            IconMotion? press = null;
            if (Focus.Open && l.Portrait && iconMotion.TryGetValue(key, out var motion))
            {
                if (motion.Held || motion.Moving(now)) press = motion;
                else iconMotion.Remove(key);
            }
            layer.Update(symbols, area, StyleForButton(key), press, Reduced, now);
        }
    }

    // The XAML button still owns input and accessibility. Only changing a
    // glyph, its colour or its bounds requires another Win2D draw.
    private sealed class ButtonLayer(CompositionHost host, ContainerVisual parent) : IDisposable
    {
        private readonly SurfaceLayer layer = new(host, parent);
        private (Rect Box, ButtonStyle Style) painted;
        private IconMotion? applied;
        private bool spinning, reduced;

        public void Update(SymbolOutlines symbols, Rect area, ButtonStyle style, IconMotion? motion,
            bool reduce, double now)
        {
            var visual = layer.Visual;
            if (painted != (area, style))
            {
                painted = (area, style);
                float side = style.Size + 12;
                using var ds = layer.Begin(Box(area.MidX(), area.MidY(), side, side));
                visual.CenterPoint = new(area.MidX() - visual.Offset.X, area.MidY() - visual.Offset.Y, 0);
                symbols.Draw(ds, style.Glyph, area, style.Size, style.Color);
            }
            bool spin = style.Glyph == Symbols.Working && !reduce;
            if (spinning != spin)
            {
                spinning = spin;
                visual.StopAnimation(nameof(Visual.RotationAngle));
                visual.RotationAngle = 0;
                if (spin)
                {
                    using var rotation = host.Compositor.CreateScalarKeyFrameAnimation();
                    using var linear = host.Compositor.CreateLinearEasingFunction();
                    rotation.InsertKeyFrame(0, 0);
                    rotation.InsertKeyFrame(1, MathF.Tau, linear);
                    rotation.Duration = TimeSpan.FromSeconds(Tau / 5);
                    rotation.IterationBehavior = AnimationIterationBehavior.Forever;
                    visual.StartAnimation(nameof(Visual.RotationAngle), rotation);
                }
            }
            if (applied == motion && reduced == reduce) return;
            applied = motion;
            reduced = reduce;
            visual.StopAnimation(nameof(Visual.Scale));
            visual.StopAnimation(nameof(Visual.Opacity));
            visual.Scale = System.Numerics.Vector3.One;
            visual.Opacity = 1;
            if (motion is not { } m) return;
            static float Opacity(float value) => 1 - .28f * Max(0, value);
            if (reduce || !m.Moving(now))
            {
                if (!reduce && m.Held) visual.Scale = new(.93f, .93f, 1);
                if (m.Held) visual.Opacity = Opacity(1);
                return;
            }

            // Sample the shared press/release curve once per input change.
            // Its minimum tap length also covers press and release in one frame.
            double length = (m.Held ? m.Start + .1 : m.Release + .42) - now;
            using var zoom = host.Compositor.CreateVector3KeyFrameAnimation();
            using var fade = host.Compositor.CreateScalarKeyFrameAnimation();
            using var easing = host.Compositor.CreateLinearEasingFunction();
            int steps = Max(2, (int)Ceiling(length * 90));
            for (int i = 0; i <= steps; i++)
            {
                float t = (float)i / steps;
                float amount = i == steps ? m.Held ? 1 : 0 : m.Amount(now + t * length);
                float scale = 1 - .07f * amount;
                zoom.InsertKeyFrame(t, new(scale, scale, 1), easing);
                fade.InsertKeyFrame(t, Opacity(amount), easing);
            }
            zoom.Duration = fade.Duration = TimeSpan.FromSeconds(Max(.001, length));
            visual.StartAnimation(nameof(Visual.Scale), zoom);
            visual.StartAnimation(nameof(Visual.Opacity), fade);
        }

        public void Dispose() => layer.Dispose();
    }
}
