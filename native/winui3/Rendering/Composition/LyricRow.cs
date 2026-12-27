// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Effects;
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class LyricStage
{
    // The compositor owns motion. Evaluate the same damped curve
    // only for hit testing, glass sampling and handoff to a transition.
    private sealed class RowVisual : IDisposable
    {
        private readonly CompositionHost host;
        private readonly ContainerVisual parent, group;
        private SurfaceLayer text;
        private SurfaceLayer? subtitle, fadingText, fadingSubtitle;
        public double FadeEnd { get; private set; }
        private Segment? note;
        private CanvasCommandList? glyph;
        private GaussianBlurEffect? glow;
        private readonly Row row;
        private readonly Rect wordBounds;
        private readonly float width, side;
        private readonly float left;
        private double start;
        private float target, from, speed;
        private LyricMotion movement;
        private float scale, opacity;
        private bool styling;
        private (float Blur, bool Hover, bool Sweep, bool Reduced, int Time)? painted;

        public RowVisual(CompositionHost host, ContainerVisual parent, Row row, float width, float side, float x)
        {
            this.host = host;
            this.parent = parent;
            this.row = row;
            this.width = width;
            left = x;
            this.side = side;
            var bounds = row.Text.LayoutBounds;
            float margin = Max(18, row.Size * .6f);
            wordBounds = new(bounds.X - margin, -margin, bounds.Width + margin * 2, row.TextHeight + margin * 2);
            group = host.Group(parent);
            group.CenterPoint = new(row.Line.Right ? width : 0, row.Height / 2, 0);
            group.Offset = new(x, row.Offset, 0);
            target = row.Offset;
            text = new(host, group);
        }

        public bool Contains(Point p, double time) => new Rect(left - side, Y(time) - row.Gap / 2,
            width + 2 * side, row.Height + row.Gap).Contains(p);
        public double MovingUntil => start + movement.SettleTime;
        public float Y(double now) => target + movement.At(now - start, from - target, speed).Offset;

        public void Move(double now, float top, bool jump, LyricMotion motion, double delay)
        {
            var (offset, velocity) = movement.At(now - start, from - target, speed);
            row.Offset = target + offset;
            row.Velocity = velocity;
            if (jump)
            {
                if (movement.Omega > 0) LyricMotion.Snap(group, nameof(group.Offset), new(left, top, 0));
                else if (target != top) group.Offset = new(left, top, 0);
                target = row.Offset = top;
                row.Velocity = 0;
                movement = LyricMotion.Idle;
                start = 0;
                return;
            }
            if (target == top) return;
            // A quick second cue or scroll wheel event inherits velocity.
            // Delaying a moving row would freeze it in the middle of a word.
            if (Abs(velocity) > 2 || Abs(offset) > .3f) delay = 0;
            from = row.Offset;
            speed = velocity;
            target = top;
            movement = motion;
            start = now + delay;
            using var spring = motion.Spring(group.Compositor, delay);
            spring.InitialValue = new Vector3(left, from, 0);
            spring.InitialVelocity = new(0, speed, 0);
            spring.FinalValue = new Vector3(left, target, 0);
            group.StartAnimation(nameof(group.Offset), spring);
        }

        public void Style(float size, float alpha, bool jump, LyricMotion motion, double delay)
        {
            if (scale == size && opacity == alpha && (!jump || !styling)) return;
            var c = group.Compositor;
            if (jump || scale == 0)
            {
                if (styling)
                {
                    LyricMotion.Snap(group, nameof(group.Scale), new(size, size, 1));
                    group.StopAnimation(nameof(Visual.Opacity));
                    styling = false;
                }
                else group.Scale = new(size, size, 1);
                group.Opacity = alpha;
            }
            else
            {
                styling = true;
                using var ease = c.CreateCubicBezierEasingFunction(new(.15f, .68f), new(.33f, 1));
                if (scale != size)
                {
                    using var animation = motion.Spring(c, delay);
                    animation.FinalValue = new Vector3(size, size, 1);
                    group.StartAnimation(nameof(group.Scale), animation);
                }
                if (opacity != alpha)
                {
                    using var fade = c.CreateScalarKeyFrameAnimation();
                    fade.InsertKeyFrame(1, alpha, ease);
                    fade.Duration = TimeSpan.FromSeconds(alpha > opacity ? .21 : .37);
                    group.StartAnimation(nameof(Visual.Opacity), fade);
                }
            }
            scale = row.Scale = size;
            opacity = alpha;
        }

        public void Draw(float blur, bool hover, bool sweep, bool reduced, int ms, double now, bool jump)
        {
            if (fadingText != null && (jump || hover || now >= FadeEnd)) EndFade();
            var key = (blur, hover, sweep, reduced, sweep ? ms : 0);
            if (painted == key) return;
            bool blend = !jump && !hover && painted is { } previous &&
                !previous.Hover && (previous.Blur == 0) != (blur == 0);
            if (blend)
            {
                EndFade();
                fadingText = text;
                fadingSubtitle = subtitle;
                text = new(host, group);
                subtitle = null;
            }
            painted = key;
            if (!sweep) ReleaseGlow();
            RenderStats.Current?.Row(sweep);
            Paint(blur, hover, sweep, reduced, ms);
            if (!blend) return;

            // Crossfade the two cached textures on the compositor. The old
            // line remains legible briefly, with no per-frame Gaussian pass.
            double hold = blur > 0 ? .16 : 0;
            double duration = blur > 0 ? .38 : .18;
            FadeEnd = now + hold + duration;
            using var easing = host.Compositor.CreateCubicBezierEasingFunction(new(.17f, .52f), new(.32f, 1));
            using var fade = host.Compositor.CreateScalarKeyFrameAnimation();
            fade.Duration = TimeSpan.FromSeconds(hold + duration);
            void Animate(SurfaceLayer? layer, float from, float to)
            {
                if (layer == null) return;
                fade.InsertKeyFrame(0, from);
                if (hold > 0) fade.InsertKeyFrame((float)(hold / (hold + duration)), from);
                fade.InsertKeyFrame(1, to, easing);
                layer.Visual.StartAnimation(nameof(Visual.Opacity), fade);
            }
            Animate(fadingText, 1, 0);
            Animate(fadingSubtitle, 1, 0);
            Animate(text, 0, 1);
            Animate(subtitle, 0, 1);
        }

        private void EndFade()
        {
            if (fadingText == null) return;
            fadingText.Dispose(); fadingText = null;
            fadingSubtitle?.Dispose(); fadingSubtitle = null;
            text.Visual.StopAnimation(nameof(Visual.Opacity));
            text.Visual.Opacity = 1;
            if (subtitle != null)
            {
                subtitle.Visual.StopAnimation(nameof(Visual.Opacity));
                subtitle.Visual.Opacity = 1;
            }
            FadeEnd = 0;
        }

        private void Paint(float blur, bool hover, bool sweep, bool reduced, int ms)
        {
            float padX = Max(18, side), padY = Max(18, row.Gap / 2);
            // Only the sung glyphs change on each frame. Keep the translation
            // on the same spring but out of the high-frequency drawing region.
            if (sweep && !hover)
            {
                if (row.Translation != null && subtitle == null)
                {
                    subtitle = new(host, group);
                    using var translation = subtitle.Begin(new(-padX, row.TextHeight - padY,
                        width + padX * 2, row.Height - row.TextHeight + padY * 2));
                    translation.DrawTextLayout(row.Translation, 0, row.TextHeight, White(.75));
                }
                using var words = text.Begin(wordBounds);
                DrawLine(words, row, width, 1, ms, true, reduced, includeTranslation: false);
                return;
            }
            subtitle?.Dispose(); subtitle = null;
            using var ds = text.Begin(new(-padX, -padY, width + padX * 2, row.Height + padY * 2));
            if (hover)
                ds.FillRoundedRectangle(new Rect(-side, -row.Gap / 2, width + side * 2, row.Height + row.Gap),
                    12, 12, White(.08));
            PaintLine(ds, row, width, 1, ms, sweep, reduced, blur);
        }

        public void DrawGlow(CanvasDrawingSession ds, Segment token, float lift, float emphasis)
        {
            float radius = row.Size * .16f;
            if (note != token)
            {
                ReleaseGlow();
                note = token;
                glyph = new(ds);
                using (var draw = glyph.CreateDrawingSession())
                using (var mask = draw.CreateLayer(1, token.Box))
                    draw.DrawTextLayout(row.Text, 0, 0, White(.87));
                glow = new() { Source = glyph, BlurAmount = radius, CacheOutput = true };
            }
            var source = token.Box.Inset(-Ceiling(radius * 3 + 1));
            ds.DrawImage(glow, source.X(), source.Y() + lift, source, emphasis);
        }

        private void ReleaseGlow()
        {
            note = null;
            glow?.Dispose(); glow = null;
            glyph?.Dispose(); glyph = null;
        }

        public void Dispose()
        {
            ReleaseGlow();
            EndFade();
            subtitle?.Dispose();
            text.Dispose();
            parent.Children.Remove(group);
            group.Dispose();
        }
    }
}
