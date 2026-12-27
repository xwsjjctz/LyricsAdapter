// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private ContainerVisual? posters;
    private PosterLayer? overPoster, exitingPoster;
    private double exitUntil;

    private void ComposePosters(CompositionHost layers, bool redraw)
    {
        int index = P.List || libraryMoving ? -1 : hover.Song;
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
                exitUntil = now + .42;
            }
            overPoster = null;
        }
        if (exitingPoster != null) WakeAt(exitUntil);
        if (index < 0) return;
        if (overPoster == null)
        {
            overPoster = new(layers, posters!, index);
            overPoster.Refresh(this);
            overPoster.SetHover(this, true);
        }
        else if (redraw)
        {
            overPoster.Refresh(this);
            overPoster.DrawCaption(this, true);
        }
    }

    private void ReleasePosters()
    {
        overPoster?.Dispose(); overPoster = null;
        exitingPoster?.Dispose(); exitingPoster = null;
        if (posters == null) return;
        host!.Root.Children.Remove(posters);
        posters.Dispose(); posters = null;
    }

    // Only two posters can animate at once. The art zooms inside the tile
    // while the caption, selection and audio-responsive outlines stay fixed.
    private sealed class PosterLayer : IDisposable
    {
        public int Index { get; }
        private readonly ContainerVisual parent, tile;
        private readonly InsetClip clip;
        private readonly SurfaceLayer image, caption;
        private Rect bounds;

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
            image.Visual.CenterPoint = new(tile.Size / 2, 0);
            var art = owner.art.Get(owner.Visible[Index], Max(r.Width, r.Height) * ds.Dpi / 96 > 512 ? 896 : 512);
            ds.Cover(art, bounds);
            if (owner.Reduced)
            {
                image.Visual.StopAnimation(nameof(Visual.Scale));
                image.Visual.Scale = System.Numerics.Vector3.One;
            }
        }

        public void DrawCaption(Scene owner, bool hover)
        {
            using var ds = caption.Begin(bounds);
            owner.DrawPosterDetails(ds, bounds, Index, hover);
        }

        public void SetHover(Scene owner, bool hover)
        {
            DrawCaption(owner, hover);
            if (owner.Reduced) return;
            float scale = hover ? 1.04f : 1;
            using var zoom = tile.Compositor.CreateVector3KeyFrameAnimation();
            using var ease = tile.Compositor.CreateCubicBezierEasingFunction(new(0, 0), new(.58f, 1));
            zoom.InsertKeyFrame(1, new(scale, scale, 1), ease);
            zoom.Duration = TimeSpan.FromSeconds(.42);
            image.Visual.StartAnimation(nameof(Visual.Scale), zoom);
        }

        public void Dispose()
        {
            caption.Dispose(); image.Dispose();
            parent.Children.Remove(tile);
            tile.Dispose(); clip.Dispose();
        }
    }
}
