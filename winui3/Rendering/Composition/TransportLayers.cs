// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private ContainerVisual? transportGroup;
    private SurfaceLayer? lensLayer, buttonsLayer, timesLayer, popupLayer;
    private ProgressLayer? progressLayer;
    private MarqueeLayer? titleLayer, artistLayer;
    private (int Elapsed, int Other, bool Light)? timeKey;
    private (string Id, string Title, string Artist, bool Light, bool Reduced)? marqueeKey;
    private bool buttonsMoving, volumeHovered;
    private SliderStyle? lastStyle;

    private void ComposeTransport(CompositionHost layers, RenderDirty dirty, bool sourceChanged)
    {
        if (Track == null || Focus.Open && ControlOpacity <= 0)
        {
            ReleaseTransport();
            return;
        }
        bool focus = Focus.Open, portrait = focus && l.Portrait;
        bool repaint = transportGroup == null || TargetsChanged || (dirty & RenderDirty.Transport) != 0;
        transportGroup ??= layers.Group(layers.Controls);
        transportGroup.Opacity = ControlOpacity;
        var box = focus ? l.Footer : l.Bar;
        if (!portrait)
        {
            float radius = focus ? 24 * l.Scale : 22;
            var kind = focus ? Material.Focus : Material.Bar;
            if (lensLayer == null || sourceChanged)
            {
                lensLayer ??= new(layers, transportGroup);
                using var ds = lensLayer.Begin(box.Inset(-24));
                fx.Glass(ds, scene!, box, radius, kind, LightControls);
            }
            lensLayer.Light(fx, scene!, box, radius, kind, Pointer, Reduced);
        }
        if (!focus) ComposeMarquee(layers, transportGroup);
        var seek = SeekTrack;
        var style = SliderAppearance(seek, focus, portrait, false);
        bool overVolume = focus && !portrait && VolumeTrack.Contains(Pointer);
        if (repaint || buttonsMoving || style != lastStyle || overVolume != volumeHovered)
        {
            lastStyle = style;
            volumeHovered = overVolume;
            buttonsLayer ??= new(layers, transportGroup);
            bool animating = NeedsFrame;
            NeedsFrame = false;
            using (var ds = buttonsLayer.Begin(box.Inset(-8)))
            {
                if (!focus) ds.Cover(art.Get(Track), l.Source, 12);
                if (seek.Width > 0) SliderBase(ds, seek, style.Height, focus);
                if (focus) DrawVolumeSlider(ds);
            }
            ComposeButtons(layers, transportGroup);
            buttonsMoving = NeedsFrame;
            NeedsFrame |= animating;
        }
        if (seek.Width > 0)
        {
            progressLayer ??= new(layers, transportGroup);
            progressLayer.Update(seek, style, player, Preview, clock.Revision);
            double elapsed = Preview ?? player.Position, duration = player.Duration;
            var key = ((int)elapsed, (int)(portrait ? Max(0, duration - elapsed) : duration), LightControls);
            if (timeKey != key)
            {
                timeKey = key;
                timesLayer ??= new(layers, transportGroup);
                using var ds = timesLayer.Begin(new(seek.X - 64, seek.Y, seek.Width + 128, seek.Height + (portrait ? 20 : 0)));
                DrawTimes(ds, seek, duration, elapsed);
            }
            if (player.Rate > 0 && Preview == null)
            {
                double delay = 1 - (elapsed - Floor(elapsed));
                if (portrait && duration > elapsed)
                {
                    var remaining = duration - elapsed;
                    delay = Min(delay, remaining - Floor(remaining) + .001);
                }
                WakeAt(now + delay / player.Rate);
            }
        }
        if (!focus && VolumePopup && l.Width >= 680)
        {
            if (popupLayer == null || repaint || sourceChanged || VolumeProgress < 1 || popupMoving)
            {
                popupLayer ??= new(layers, transportGroup);
                using var ds = popupLayer.Begin(VolumeRect.Inset(-24));
                DrawVolume(ds, scene!);
                popupMoving = VolumeProgress < 1;
            }
            popupLayer.Light(fx, scene!, VolumeRect, 22, Material.Volume, Pointer, Reduced || popupMoving);
        }
        else
        {
            HideVolume();
            popupLayer?.Dispose(); popupLayer = null;
        }
    }

    private bool popupMoving;
    private void ComposeMarquee(CompositionHost layers, ContainerVisual group)
    {
        var song = Track!;
        var key = (song.Id, song.Title, song.Artist, P.Light, Reduced);
        if (marqueeKey == key) return;
        marqueeKey = key;
        float w = l.Width < 560 ? Max(22, l.Bar.W() - 200) : 116;
        float x = l.Bar.X() + 70, y = l.Bar.MidY();
        titleLayer?.Dispose(); artistLayer?.Dispose();
        titleLayer = new(layers, group, device, song.Title, new(x, y - 20, w, 18), 12.5f, 600, Ink(P.Light), Reduced);
        artistLayer = new(layers, group, device, song.Artist, new(x, y + 2, w, 16), 10.5f, 400, Ink(P.Light, .68), Reduced);
    }

    private void ReleaseTransport()
    {
        if (transportGroup == null) return;
        titleLayer?.Dispose(); titleLayer = null;
        artistLayer?.Dispose(); artistLayer = null;
        progressLayer?.Dispose(); progressLayer = null;
        foreach (var button in buttonLayers.Values) button.Dispose();
        buttonLayers.Clear();
        lensLayer?.Dispose(); lensLayer = null;
        buttonsLayer?.Dispose(); buttonsLayer = null;
        timesLayer?.Dispose(); timesLayer = null;
        popupLayer?.Dispose(); popupLayer = null;
        host!.Controls.Children.Remove(transportGroup);
        transportGroup.Dispose(); transportGroup = null;
        marqueeKey = null; timeKey = null; lastStyle = null;
        buttonsMoving = popupMoving = false;
    }
}
