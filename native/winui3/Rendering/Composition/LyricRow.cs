// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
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
        private readonly Row row;
        private readonly Rect wordBounds;
        private readonly float width, side;
        private readonly float left;
        private readonly record struct Trajectory(LyricMotion Motion, double Start, float From, float Target, float Speed)
        {
            public (float Y, float Velocity) At(double now)
            {
                var (dy, velocity) = Motion.At(now - Start, From - Target, Speed);
                return (Target + dy, velocity);
            }
            public static Trajectory Rest(float at) => new(LyricMotion.Idle, 0, at, at, 0);
        }
        private Trajectory travel, approach;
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
            wordBounds = new(row.TextX + bounds.X - margin, -margin, bounds.Width + margin * 2, row.TextHeight + margin * 2);
            group = host.Group(parent);
            group.CenterPoint = new(row.Line.Right ? width : 0, row.Height / 2, 0);
            group.Offset = new(x, row.Offset, 0);
            travel = Trajectory.Rest(row.Offset);
            text = new(host, group);
        }

        public bool Contains(Point p, double time) => new Rect(left - side, Y(time) - row.Gap / 2,
            width + 2 * side, row.Height + row.Gap).Contains(p);
        public double MovingUntil => travel.Start + travel.Motion.SettleTime;
        private Trajectory Current(double time) => time < travel.Start ? approach : travel;
        public float Y(double now) => Current(now).At(now).Y;

        public void Move(double now, float top, bool jump, LyricMotion motion, double delay)
        {
            var current = Current(now);
            (row.Offset, row.Velocity) = current.At(now);
            if (jump)
            {
                if (travel.Motion.Omega > 0) LyricMotion.Snap(group, nameof(group.Offset), new(left, top, 0));
                else if (travel.Target != top) group.Offset = new(left, top, 0);
                row.Offset = top;
                row.Velocity = 0;
                travel = Trajectory.Rest(top);
                return;
            }
            if (travel.Target == top) return;
            // Never push an already queued row further into the future when
            // several cues are shorter than the delay to the viewport bottom.
            if (travel.Start > now) delay = Min(delay, travel.Start - now);
            approach = current;
            var (from, speed) = approach.At(now + delay);
            travel = new(motion, now + delay, from, top, speed);
            if (delay > .001 && (Abs(row.Velocity) > 2 || Abs(from - row.Offset) > .25f))
            {
                ContinueMotion(now);
                return;
            }
            using var spring = motion.Spring(group.Compositor, delay);
            spring.InitialValue = new Vector3(left, from, 0);
            spring.InitialVelocity = new(0, speed, 0);
            spring.FinalValue = new Vector3(left, top, 0);
            group.StartAnimation(nameof(group.Offset), spring);
        }

        // A delayed system spring holds its initial value. When a second cue
        // interrupts a moving row, submit the outgoing and incoming paths as
        // one animation instead. Composition interpolates on the display clock.
        private void ContinueMotion(double now)
        {
            var c = group.Compositor;
            using var path = c.CreateVector3KeyFrameAnimation();
            using var linear = c.CreateLinearEasingFunction();
            double duration = MovingUntil - now;
            path.Duration = TimeSpan.FromSeconds(duration);
            void Sample(double t) => path.InsertKeyFrame((float)((t - now) / duration), new(left, Y(t), 0), linear);
            for (double t = now; t < travel.Start; t += .016) Sample(t);
            for (double t = travel.Start; t < MovingUntil; t += t - travel.Start < .3 ? .016 : .04) Sample(t);
            path.InsertKeyFrame(1, new(left, travel.Target, 0), linear);
            group.StartAnimation(nameof(group.Offset), path);
        }

        public void Style(float size, float alpha, bool jump)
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
                using var ease = c.CreateCubicBezierEasingFunction(new(.25f, .1f), new(.25f, 1));
                if (scale != size)
                {
                    using var animation = LyricMotion.Scale.Spring(c, 0);
                    animation.FinalValue = new Vector3(size, size, 1);
                    group.StartAnimation(nameof(group.Scale), animation);
                }
                if (opacity != alpha)
                {
                    using var fade = c.CreateScalarKeyFrameAnimation();
                    fade.InsertKeyFrame(1, alpha, ease);
                    fade.Duration = TimeSpan.FromSeconds(.4);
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
            bool leaving = painted is { Sweep: true } && !sweep;
            bool blend = !jump && !hover && painted is { } previous && !previous.Hover &&
                ((previous.Blur == 0) != (blur == 0) || previous.Sweep != sweep);
            if (blend)
            {
                EndFade();
                fadingText = text;
                fadingSubtitle = subtitle;
                text = new(host, group);
                subtitle = null;
            }
            painted = key;
            if (!sweep) row.DropWords();
            RenderStats.Current?.Row(sweep);
            Paint(blur, hover, sweep, reduced, ms);
            if (!blend) return;

            // Crossfade the two cached textures on the compositor. The old
            // line remains legible briefly, with no per-frame Gaussian pass.
            double hold = blur > 0 ? .06 : 0;
            double duration = blur > 0 ? .34 : .28;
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
            if (leaving && !reduced)
            {
                // The outgoing texture is frozen. Settle lifted letters back
                // to their baseline while the incoming blurred text appears.
                using var settle = host.Compositor.CreateVector3KeyFrameAnimation();
                var previousText = fadingText!.Visual;
                settle.InsertKeyFrame(1, previousText.Offset + new Vector3(0, row.Size * .05f, 0), easing);
                settle.Duration = fade.Duration;
                previousText.StartAnimation(nameof(Visual.Offset), settle);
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
                    DrawTranslation(translation, row, .96f);
                }
                using var words = text.Begin(wordBounds);
                DrawLine(words, row, 1, ms, true, reduced, includeTranslation: false);
                return;
            }
            subtitle?.Dispose(); subtitle = null;
            using var ds = text.Begin(new(-padX, -padY, width + padX * 2, row.Height + padY * 2));
            if (hover)
                ds.FillRoundedRectangle(new Rect(-side, -row.Gap / 2, width + side * 2, row.Height + row.Gap),
                    12, 12, White(.08));
            PaintLine(ds, row, width, 1, ms, sweep, reduced, blur);
        }

        public void Dispose()
        {
            EndFade();
            subtitle?.Dispose();
            text.Dispose();
            parent.Children.Remove(group);
            group.Dispose();
        }
    }
}
