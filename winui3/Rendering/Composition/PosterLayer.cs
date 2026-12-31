// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using Windows.UI;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private ContainerVisual? posters;
    private PosterLayer? overPoster, exitingPoster;
    private SurfaceLayer? posterCaption, posterGlow;
    private (double Width, double Height, Color Accent) glowKey;
    private bool glowLifted;
    private double glowAt, glowDue;
    private float glowAmount;
    private string? posterLyric;
    private double exitUntil;

    private void ComposePosters(CompositionHost layers, bool redraw)
    {
        // Only the visible, enlarged poster subscribes to lyric boundaries.
        // Keep the library texture and artwork intact across line changes.
        bool featured = Min(playingPoster.Width, playingPoster.Height) >= 228;
        posterCaption!.Visual.IsVisible = featured;
        string? line = featured ? PosterLine() : null;
        bool changed = line != posterLyric;
        posterLyric = line;
        if (featured && (redraw || changed))
        {
            using var ds = posterCaption.Begin(playingPoster);
            DrawPosterDetails(ds, playingPoster, wall.Active, false);
        }

        int index = P.List || libraryMoving ? -1 : hover.Song;
        ComposePosterGlow(layers, index == wall.Active);
        if (redraw || Reduced || now >= exitUntil)
        {
            exitingPoster?.Dispose(); exitingPoster = null;
        }
        if (overPoster != null && overPoster.Index != index)
        {
            if (redraw || Reduced) overPoster.Dispose();
            else
            {
                exitingPoster?.Dispose();
                exitingPoster = overPoster;
                exitingPoster.SetHover(this, false);
                exitUntil = now + PosterHover;
            }
            overPoster = null;
        }
        if (exitingPoster != null)
        {
            if (changed && exitingPoster.Index == wall.Active) exitingPoster.DrawCaption(this, false);
            WakeAt(exitUntil);
        }
        if (index < 0) return;
        if (overPoster == null || redraw)
        {
            overPoster ??= new(layers, posters!, index);
            overPoster.Refresh(this);
            overPoster.SetHover(this, true);
        }
        else if (changed && index == wall.Active) overPoster.DrawCaption(this, true);
    }

    // DrawPosterDetails fades the glow with the caption during a layout flight.
    private bool CanGlow => !Reduced && !Selecting && !Focus.Open && player.Rate > 0 && P.Gain > 0;
    internal bool MeteringPoster => playingPoster.Width > 0 && CanGlow;

    // AudioLevel already applies fast attack and slower release to this
    // process's WASAPI session. A missing or silent session stays dark.
    internal static float PosterPulse(float sample)
    {
        if (!float.IsFinite(sample)) return 0;
        float v = Clamp((sample - .016f) / .984f, 0, 1);
        return MathF.Round(v * v * 64) / 64;
    }

    private float ReadPosterGlow()
    {
        if (!CanGlow) return 0;
        if (now + .001 >= glowDue)
        {
            glowAmount = PosterPulse(player.Level((float)Clamp(now - glowAt, .001, 1.25)));
            glowAt = now;
            glowDue = now - glowDue >= BackdropPeriod ? now + BackdropPeriod : glowDue + BackdropPeriod;
        }
        return glowAmount;
    }

    // Position and opacity are composition properties. Repaint the inward
    // falloff only when the sleeve changes size or the palette changes.
    private void ComposePosterGlow(CompositionHost layers, bool hover)
    {
        var visual = posterGlow!.Visual;
        if (!MeteringPoster)
        {
            if (visual.IsVisible) visual.IsVisible = false;
            if (glowLifted) SetPosterLift(visual, false, ref glowLifted);
            return;
        }
        var box = playingPoster;
        var key = (box.Width, box.Height, wallTint.Main);
        if (!glowKey.Equals(key))
        {
            var bounds = new Rect(0, 0, box.Width, box.Height);
            using var ds = posterGlow.Begin(bounds, layers.Dpi);
            DrawPosterGlow(ds, bounds, 1);
            visual.CenterPoint = new(visual.Size / 2, 0);
            glowKey = key;
        }
        var offset = new Vector3(box.X(), box.Y(), 0);
        if (visual.Offset != offset) visual.Offset = offset;
        SetPosterLift(visual, hover, ref glowLifted);
        float amount = ReadPosterGlow();
        if (visual.IsVisible != (amount > 0)) visual.IsVisible = amount > 0;
        if (visual.Opacity != amount) visual.Opacity = amount;
        WakeAt(glowDue);
    }

    private void DrawPosterGlow(CanvasDrawingSession ds, Rect box, float opacity)
    {
        if (opacity <= 0) return;
        var hue = wallTint.Main;
        Color Tint(double alpha) => Rgb(hue.R, hue.G, hue.B, alpha);
        float reach = Min(Min(box.W(), box.H()) * .12f, 36);
        using var fade = opacity < 1 ? ds.CreateLayer(opacity, box) : null;
        using var glow = new CanvasLinearGradientBrush(ds, [
            new CanvasGradientStop { Position = 0, Color = hue },
            new CanvasGradientStop { Position = .18f, Color = Tint(.54) },
            new CanvasGradientStop { Position = .55f, Color = Tint(.14) },
            new CanvasGradientStop { Position = 1, Color = Tint(0) }
        ]);
        void Edge(float x, float y, float dx, float dy, float width, float height)
        {
            glow.StartPoint = new(x, y);
            glow.EndPoint = new(x + dx, y + dy);
            ds.FillRectangle(x + Min(dx, 0), y + Min(dy, 0), width, height, glow);
        }
        Edge(box.X(), box.Y(), reach, 0, reach, box.H());
        Edge(box.Right.F(), box.Y(), -reach, 0, reach, box.H());
        Edge(box.X(), box.Y(), 0, reach, box.W(), reach);
        Edge(box.X(), box.Bottom.F(), 0, -reach, box.W(), reach);
        ds.DrawRectangle(box.Inset(.75), White(.74), 1.5f);
    }

    private void SetPosterLift(Visual target, bool hover, ref bool lifted)
    {
        if (Reduced || Selecting)
        {
            target.StopAnimation(nameof(Visual.Scale));
            target.Scale = Vector3.One;
            lifted = false;
            return;
        }
        if (lifted == hover) return;
        lifted = hover;
        float lift = hover ? (float)(2 * wall.Lift) : 0;
        using var zoom = target.Compositor.CreateVector3KeyFrameAnimation();
        using var ease = target.Compositor.CreateCubicBezierEasingFunction(new(0, 0), new(.58f, 1));
        zoom.InsertKeyFrame(1, new(1 + lift / target.Size.X, 1 + lift / target.Size.Y, 1), ease);
        zoom.Duration = TimeSpan.FromSeconds(PosterHover);
        target.StartAnimation(nameof(Visual.Scale), zoom);
    }

    private void ReleasePosters()
    {
        overPoster?.Dispose(); overPoster = null;
        exitingPoster?.Dispose(); exitingPoster = null;
        posterCaption?.Dispose(); posterCaption = null;
        posterGlow?.Dispose(); posterGlow = null;
        glowKey = default;
        glowLifted = false;
        posterLyric = null;
        if (posters == null) return;
        host!.Root.Children.Remove(posters);
        posters.Dispose(); posters = null;
    }

    // The image and caption lift together into the gap between posters.
    private sealed class PosterLayer : IDisposable
    {
        public int Index { get; }
        private readonly ContainerVisual parent, tile;
        private readonly InsetClip clip;
        private readonly SurfaceLayer image, caption;
        private Rect bounds;
        private bool lifted;

        public PosterLayer(CompositionHost host, ContainerVisual parent, int index)
        {
            this.parent = parent;
            Index = index;
            tile = host.Group(parent);
            tile.Clip = clip = host.Compositor.CreateInsetClip();
            image = new(host, tile);
            caption = new(host, tile);
        }

        public void Refresh(Scene owner)
        {
            var r = owner.songs.First(s => s.Index == Index).Area;
            tile.Offset = new(r.X(), r.Y(), 0);
            tile.Size = new(r.W(), r.H());
            bounds = new(0, 0, r.Width, r.Height);
            using var ds = image.Begin(bounds);
            tile.CenterPoint = new(tile.Size / 2, 0);
            var art = owner.art.Get(owner.Visible[Index], Max(r.Width, r.Height) * ds.Dpi / 96 > 512 ? 896 : 512);
            ds.Cover(art, bounds);
        }

        public void DrawCaption(Scene owner, bool hover)
        {
            using var ds = caption.Begin(bounds);
            owner.DrawPosterDetails(ds, bounds, Index, hover);
        }

        public void SetHover(Scene owner, bool hover)
        {
            DrawCaption(owner, hover);
            owner.SetPosterLift(tile, hover, ref lifted);
        }

        public void Dispose()
        {
            caption.Dispose(); image.Dispose();
            parent.Children.Remove(tile);
            tile.Dispose(); clip.Dispose();
        }
    }
}
