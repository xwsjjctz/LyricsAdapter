// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using Microsoft.UI.Xaml;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private CompositionHost? host;
    private Song? displayed;
    private readonly PlaybackClock clock = new();
    private SurfaceLayer? libraryLayer;
    private PlayingIndicator? indicator;
    private Rect indicatorBox;
    private double meterAt, meterDue;
    private bool libraryMoving, showingFocus;
    private readonly record struct Hover(int Song, Shelf? Shelf, bool Heading);
    private Hover hover;
    public bool TargetsChanged { get; private set; }
    public double NextWake { get; private set; }
    private void WakeAt(double time) => NextWake = Min(NextWake, time);

    public bool CanCompose(Layout layout, double time, float dpi) =>
        !disposed && scene != null && layout == l && dpi == scene.Dpi && StartupOpacity == 0 &&
        (!Focus.Open || Track != null) && !Focus.Moving(time) && flight == null && coverMove == null;

    public bool CheckClock(double time) =>
        host != null && clock.Calibrate(time, player.Position, player.Rate, player.SeekGeneration);

    public void Compose(UIElement element, float dpi, double time, RenderDirty dirty)
    {
        // With animations disabled a mode change skips the transition canvas.
        if (showingFocus != Focus.Open) ReleaseLayers();
        if (host == null)
        {
            showingFocus = Focus.Open;
            host = new(element, device, dpi);
            dirty |= RenderDirty.Content;
        }
        if (displayed != Track)
        {
            displayed = Track;
            dirty |= RenderDirty.Content;
        }
        var wasVisible = ControlOpacity >= .08f;
        if (CheckClock(time)) dirty |= RenderDirty.Clock;
        now = time;
        dt = (float)Clamp(time - previous, .001, .068);
        previous = time;
        Advance();
        // In retained mode the pointer light is a movable composition brush.
        fx.Pointer = new(-1, -1);
        NextWake = double.PositiveInfinity;
        TargetsChanged = wasVisible != (ControlOpacity >= .08f);
        if (Focus.Open) ComposeFocus(host, dirty);
        else ComposeLibrary(host, dirty);
    }

    private Hover LibraryHover() => new(SongAt(Pointer), ShelfAt(Pointer), l.Grouped && HeadingArea.Contains(Pointer));

    private void ComposeLibrary(CompositionHost layers, RenderDirty dirty)
    {
        libraryLayer ??= new(layers);
        posters ??= layers.Group();
        indicator ??= new(layers);
        bool pointer = (dirty & RenderDirty.Pointer) != 0;
        var current = pointer ? LibraryHover() : hover;
        bool redraw = libraryMoving || (dirty & RenderDirty.Library) != 0 ||
            current.Shelf != hover.Shelf || current.Heading != hover.Heading;
        if (redraw)
        {
            using (var ds = scene!.CreateDrawingSession())
            {
                ds.Clear(P.Light ? Rgb(255, 248, 252) : Rgb(21, 18, 29));
                DrawLibrary(ds);
            }
            libraryMoving = NeedsFrame;
            using var target = libraryLayer.Begin(l.Screen);
            target.DrawImage(scene);
        }
        if (redraw || (dirty & (RenderDirty.Transport | RenderDirty.Clock)) != 0)
            indicator.Place(indicatorBox, P.List, P.List ? (float)ListClipTop : 0, !Reduced && player.Rate > 0);
        if (indicator.Metered)
        {
            if (now + .001 >= meterDue)
            {
                indicator.Level(player.Level((float)Clamp(now - meterAt, .001, .1)));
                meterAt = now;
                meterDue = now - meterDue >= BackdropPeriod ? now + BackdropPeriod : meterDue + BackdropPeriod;
            }
            WakeAt(meterDue);
        }
        ComposeLibraryOverlays(layers, redraw, pointer);
        ComposePosters(layers, redraw);
        ComposeTransport(layers, dirty, redraw);
        ComposeOverlays(layers, dirty, redraw, false);
    }

    public void ReleaseLayers()
    {
        if (host == null) return;
        ReleaseOverlays();
        ReleaseTransport();
        ReleaseFocus();
        ReleaseLibraryOverlays();
        ReleasePosters();
        indicator?.Dispose(); indicator = null;
        libraryLayer?.Dispose(); libraryLayer = null;
        host.Dispose(); host = null;
        displayed = null;
        libraryMoving = false;
    }
}
