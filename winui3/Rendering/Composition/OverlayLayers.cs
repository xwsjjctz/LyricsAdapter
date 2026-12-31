// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private SurfaceLayer? panelLayer, noticeLayer;
    private SpriteVisual? dimmer;
    private CompositionColorBrush? dimInk;
    private string? lastNotice;
    private Rect sampledPanel;
    private double panelSampleDue;
    private bool panelMoving;

    private void ComposeOverlays(CompositionHost layers, RenderDirty dirty, bool sourceChanged, bool moving)
    {
        if (Panel.Width > 0)
        {
            if (dimmer == null)
            {
                dimmer = layers.Compositor.CreateSpriteVisual();
                dimmer.Size = new(l.Width, l.Height);
                dimmer.Brush = dimInk = layers.Compositor.CreateColorBrush(Black());
                layers.Overlays.Children.InsertAtBottom(dimmer);
                panelLayer = new(layers, layers.Overlays);
                if (noticeLayer != null)
                {
                    layers.Overlays.Children.Remove(noticeLayer.Visual);
                    layers.Overlays.Children.InsertAtTop(noticeLayer.Visual);
                }
            }
            var sample = Panel.Inset(-62);
            bool update = sourceChanged || sampledPanel.Width <= 0 || sampledPanel != sample ||
                (dirty & RenderDirty.Content) != 0 || moving && now + .001 >= panelSampleDue;
            if (update)
            {
                sampledPanel = sample;
                panelSampleDue = now + BackdropPeriod;
                if (Focus.Open) SampleFocus(CompositeTarget, sample);
                else SampleLibrary(sample);
            }
            if (moving) WakeAt(panelSampleDue);
            if (update || panelMoving)
            {
                dimmer.Opacity = (float)DimOpacity;
                using var ds = panelLayer!.Begin(Panel.Inset(-52));
                DrawPanel(ds, CompositeTarget);
                panelMoving = PanelOpacity < 1 || !Reduced && now < tabStart + .22;
            }
            panelLayer!.Light(fx, CompositeTarget, Panel, PanelRadius * PanelScale,
                Switching ? Material.Switcher : Material.Sheet, PanelPointer, Reduced || PanelOpacity < 1,
                Sheet == SheetKind.Settings ? PlaceOnPanel(navigation) : default);
        }
        else
        {
            if (dimmer != null) ReleasePanel();
            // Retained layers only need the intermediate full-size texture
            // during a transition or while a sheet samples the foreground.
            if (composed != null)
            {
                fx.ReleaseSample();
                composed.Dispose();
                composed = null;
            }
        }

        if (StatusUntil > now && Status.Length > 0)
        {
            if (lastNotice == Status) return;
            lastNotice = Status;
            noticeLayer ??= new(layers, layers.Overlays);
            using var ds = noticeLayer.Begin(StatusRect.Inset(-2));
            DrawStatus(ds);
        }
        else if (noticeLayer != null)
        {
            noticeLayer.Dispose(); noticeLayer = null;
            lastNotice = null;
        }
    }

    private void SampleLibrary(Rect region)
    {
        using var ds = CompositeTarget.CreateDrawingSession();
        using var crop = ds.CreateLayer(1, region);
        ds.DrawImage(scene);
        if (Track != null && region.Bottom > l.Bar.Top - 24)
        {
            // Only a short window puts the player underneath a sheet.
            // The live progress and marquee are animated on their own layers.
            bool animate = NeedsFrame;
            fx.Glass(ds, scene!, l.Bar, 22, Material.Bar, P.Light);
            DrawBar(ds);
            NeedsFrame = animate;
        }
        DrawLocate(ds, scene!);
        if (Selecting) DrawSelection(ds, scene!);
    }

    private void ReleasePanel()
    {
        panelLayer?.Dispose(); panelLayer = null;
        if (dimmer != null)
        {
            host!.Overlays.Children.Remove(dimmer);
            dimmer.Dispose(); dimmer = null;
        }
        dimInk?.Dispose(); dimInk = null;
        sampledPanel = default;
        panelMoving = false;
    }

    private void ReleaseOverlays()
    {
        ReleasePanel();
        noticeLayer?.Dispose(); noticeLayer = null;
        lastNotice = null;
    }
}
