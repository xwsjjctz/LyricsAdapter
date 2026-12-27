// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.UI.Composition;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private const double BackdropPeriod = 1d / 30;
    private SurfaceLayer? backgroundLayer, outgoingLayer, metadataLayer, artworkLayer;
    private ContainerVisual? sleeve;
    private CompositionGeometricClip? sleeveClip;
    private double backgroundDue, backgroundAt, sampleDue, fadeEnd;
    private bool wasPlaying, wasZooming, hadLyrics;
    private Point LyricCursor => !InLyricShield(Pointer) ? Pointer : new(-100, -100);

    private void ComposeFocus(CompositionHost layers, RenderDirty dirty)
    {
        var song = Track!;
        bool light = LightControls;
        bool paintBackground = ComposeBackground(layers, song, dirty);
        if (LightControls != light) dirty |= RenderDirty.Transport;

        CheckLyricOffset(song);
        lyrics.Compose(layers, scene!, l, player.Captions, P, player.CaptionMs, player.SeekGeneration,
            player.Playing, !player.Pending, player.Rate, Reduced, now, dt, controls, LyricCursor);
        NeedsFrame |= lyrics.Animating;
        WakeAt(lyrics.NextWake);

        bool hasLyrics = player.Captions.Lines.Length > 0 || player.CaptionsLoading;
        bool refreshCover = metadataLayer == null || hadLyrics != hasLyrics || (dirty & RenderDirty.Artwork) != 0;
        if (refreshCover)
        {
            hadLyrics = hasLyrics;
            var area = l.Artwork(0, hasLyrics);
            double width = Max(area.Width, 340 * l.Scale) + 128;
            var bounds = l.Portrait ? new Rect(0, 0, l.Width, 205)
                : new Rect(area.MidX() - width / 2, 0, width, l.Height);
            metadataLayer ??= new(layers);
            using (var ds = metadataLayer.Begin(bounds)) PaintArtwork(ds, song, 1, 1, Focus.Glass);
            sleeve ??= layers.Group();
            using var outline = PanelShape(device, cover, ArtworkCorner(1));
            var geometry = layers.Compositor.CreatePathGeometry(new CompositionPath(outline));
            var clip = layers.Compositor.CreateGeometricClip(geometry);
            sleeve.Clip = clip;
            sleeveClip?.Dispose();
            sleeveClip = clip;
            artworkLayer ??= new(layers, sleeve);
            using var image = artworkLayer.Begin(cover);
            image.Cover(art.Get(song, 1024), cover);
        }
        if (refreshCover || wasZooming != zoomIn)
        {
            AnimateArtwork(artworkLayer!.Visual);
            wasZooming = zoomIn;
        }

        bool lensChanged = paintBackground || refreshCover || (dirty & RenderDirty.Lyrics) != 0;
        if (!l.Portrait && ControlOpacity > 0 && !Opaque)
        {
            bool motion = backdrop.Blending || lyrics.Moving(now) || lyrics.Animating;
            if (motion && now + .001 >= sampleDue) lensChanged = true;
            if (lensLayer == null || lensChanged)
            {
                SampleFocus(scene!, l.Footer.Inset(-40));
                sampleDue = now + BackdropPeriod;
            }
            if (motion) WakeAt(sampleDue);
        }
        ComposeTransport(layers, dirty, lensChanged);
        ComposeOverlays(layers, dirty, paintBackground || refreshCover, backdrop.Blending || lyrics.Animating || lyrics.Moving(now));
    }

    private bool ComposeBackground(CompositionHost layers, Song song, RenderDirty dirty)
    {
        bool playing = player.Rate > 0;
        bool changed = backgroundLayer == null || (dirty & RenderDirty.Background) != 0 || P.Flow && playing != wasPlaying;
        bool redraw = changed || backdrop.AnimatingFlow && now + .001 >= backgroundDue;
        wasPlaying = playing;
        float dpi = 96 * FocusBackdrop.Scale(l.Width, l.Height);
        backgroundLayer ??= new(layers);
        if (redraw)
        {
            float elapsed = (float)Clamp(now - backgroundAt, .001, .1);
            float level = P.Flow && !Reduced ? player.Level(elapsed) : 0;
            backdrop.Update(l.Screen, song.Id, art.Backdrop(song), art.Brightness(song), P, now, elapsed,
                playing, Reduced, level);
            using var ds = backgroundLayer.Begin(l.Screen, dpi);
            backdrop.PaintLayer(ds, l.Screen, P.BackdropOpacity, false);
            backgroundAt = now;
            backgroundDue = changed || now - backgroundDue >= BackdropPeriod
                ? now + BackdropPeriod : backgroundDue + BackdropPeriod;
        }
        else if (backdrop.Blending) backdrop.UpdateBlend(now, P.BackdropOpacity, Reduced);
        if (backdrop.AnimatingFlow) WakeAt(backgroundDue);

        // Keep the old artwork under the incoming visual. A static cover
        // change needs no application frames between the two endpoints.
        var visual = backgroundLayer.Visual;
        if (backdrop.Blending)
        {
            bool start = outgoingLayer == null || fadeEnd != backdrop.BlendEnd;
            if (outgoingLayer == null)
            {
                outgoingLayer = new(layers);
                layers.Root.Children.Remove(outgoingLayer.Visual);
                layers.Root.Children.InsertAtBottom(outgoingLayer.Visual);
            }
            if (start || changed)
            {
                using var old = outgoingLayer.Begin(l.Screen, dpi);
                backdrop.PaintLayer(old, l.Screen, P.BackdropOpacity, true);
            }
            if (start)
            {
                fadeEnd = backdrop.BlendEnd;
                RenderStats.Current?.Crossfade();
                using var fade = layers.Compositor.CreateScalarKeyFrameAnimation();
                using var linear = layers.Compositor.CreateLinearEasingFunction();
                fade.InsertKeyFrame(0, (float)Clamp(1 + now - fadeEnd, 0, 1));
                fade.InsertKeyFrame(1, 1, linear);
                fade.Duration = TimeSpan.FromSeconds(Max(.001, fadeEnd - now));
                visual.StartAnimation(nameof(Visual.Opacity), fade);
            }
            WakeAt(fadeEnd);
        }
        else if (outgoingLayer != null)
        {
            visual.StopAnimation(nameof(Visual.Opacity));
            visual.Opacity = 1;
            outgoingLayer.Dispose(); outgoingLayer = null;
            return true;
        }
        return redraw;
    }

    // Keep the custom G2 glass shader. Reconstruct only its sampling region
    // including the blur kernel and rim displacement, never the whole window.
    private void SampleFocus(CanvasRenderTarget target, Rect region)
    {
        using var ds = target.CreateDrawingSession();
        using var crop = ds.CreateLayer(1, region);
        backdrop.Sample(ds, l.Screen, P.BackdropOpacity, now);
        lyrics.Sample(ds, region, l, P, player.CaptionMs, player.Playing, Reduced, now, controls, LyricCursor);
        if (region.Y < cover.Bottom + 240 && (l.Portrait || region.X < cover.Right + 128))
        {
            PaintArtwork(ds, Track!, 1, 1, Focus.Glass);
            ds.Cover(art.Get(Track, 1024), cover, ArtworkCorner(1), 1, 1 + .1f * Smooth(zoom));
        }
    }

    private void AnimateArtwork(SpriteVisual visual)
    {
        visual.StopAnimation(nameof(Visual.Scale));
        visual.CenterPoint = new(visual.Size / 2, 0);
        static Vector3 At(float t) => new(1 + .1f * Smooth(t), 1 + .1f * Smooth(t), 1);
        visual.Scale = At(zoom);
        float to = zoomIn ? 1 : 0;
        if (Reduced || Abs(to - zoom) < .002f) return;
        using var motion = visual.Compositor.CreateVector3KeyFrameAnimation();
        using var linear = visual.Compositor.CreateLinearEasingFunction();
        for (int i = 0; i <= 32; i++)
            motion.InsertKeyFrame(i / 32f, At((float)Lerp(zoom, to, i / 32f)), linear);
        motion.Duration = TimeSpan.FromSeconds(6 * Abs(to - zoom));
        visual.StartAnimation(nameof(Visual.Scale), motion);
    }

    private void ReleaseFocus()
    {
        lyrics.ReleaseLayers();
        outgoingLayer?.Dispose(); outgoingLayer = null;
        backgroundLayer?.Dispose(); backgroundLayer = null;
        metadataLayer?.Dispose(); metadataLayer = null;
        artworkLayer?.Dispose(); artworkLayer = null;
        if (sleeve != null)
        {
            host!.Root.Children.Remove(sleeve);
            sleeve.Dispose(); sleeve = null;
        }
        sleeveClip?.Dispose(); sleeveClip = null;
    }
}
