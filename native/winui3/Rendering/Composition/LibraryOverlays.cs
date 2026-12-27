// SPDX-License-Identifier: GPL-3.0-only
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private SurfaceLayer? hoverLayer, thumbLayer, locateLayer, selectionLayer;
    private bool thumbMoving, locateMoving;

    private void ComposeLibraryOverlays(CompositionHost layers, bool redraw, bool pointer)
    {
        if (!redraw && !pointer && !thumbMoving && !locateMoving) return;
        // Create the visuals in paint order. Hidden layers need no surface.
        hoverLayer ??= new(layers);
        thumbLayer ??= new(layers);
        locateLayer ??= new(layers);
        selectionLayer ??= new(layers);

        bool updateLocate = redraw || locateMoving;
        if (updateLocate) locateMoving = UpdateLocate();
        var current = LibraryHover();
        if (redraw || hover.Song != current.Song) DrawHoveredRow(hoverLayer, current.Song);
        hover = current;

        thumbLayer.Visual.IsVisible = Thumb.Width > 0;
        if (Thumb.Width <= 0) thumbMoving = false;
        else if (redraw || pointer || thumbMoving)
        {
            using var ds = thumbLayer.Begin(Thumb.Inset(-2));
            thumbMoving = DrawThumb(ds);
        }
        NeedsFrame |= thumbMoving || locateMoving;
        locateLayer.Visual.IsVisible = locateFade.Value > 0;
        if (locateFade.Value > 0 && updateLocate)
        {
            using var ds = locateLayer.Begin(locateBox.Inset(-24));
            DrawLocate(ds, scene!);
        }
        if (locateFade.Value > 0)
            locateLayer.Light(fx, scene!, locateBox, 12, Material.Bar, Pointer, Reduced || locateMoving);
        selectionLayer.Visual.IsVisible = Selecting;
        if (Selecting && (redraw || pointer && SelectionSlot != lastSelectionSlot))
        {
            lastSelectionSlot = SelectionSlot;
            using var ds = selectionLayer.Begin(SelectionBox.Inset(-52));
            DrawSelection(ds, scene!);
        }
        if (Selecting)
            selectionLayer.Light(fx, scene!, SelectionBox, 23, Material.Sheet, Pointer, Reduced);
    }

    private int lastSelectionSlot = -1;
    private int SelectionSlot => SelectionBox.Contains(Pointer) ? (int)(FractionAt(Pointer, SelectionBox) * 4) : -1;

    private void DrawHoveredRow(SurfaceLayer layer, int index)
    {
        bool show = P.List && SeparateRowHover && index >= 0 && (Selecting || !Marked(index));
        layer.Visual.IsVisible = show;
        if (!show) return;

        // Match the row's device-pixel grid in the underlying list. The
        // previous divider disappears with hover, but never cover a selection.
        var r = songs.First(x => x.Index == index).Area;
        var area = new Rect(r.X, r.Y - 1, r.Width, r.Height + 1);
        using var ds = layer.Begin(area);
        using var clip = ds.CreateLayer(1, new Rect(l.Sidebar, ListClipTop, l.Pane, Max(1, l.Height - ListClipTop)));
        var background = P.Light ? White() : Rgb(30, 30, 30);
        if (index > 0 && !Marked(index - 1))
            ds.FillRectangle(r.X() + 60, r.Y() - 1, r.W() - 68, 1, background);
        ds.FillRectangle(r, background);
        DrawListRow(ds, r, index, true, 1, 1);
    }

    private void ReleaseLibraryOverlays()
    {
        hoverLayer?.Dispose(); hoverLayer = null;
        thumbLayer?.Dispose(); thumbLayer = null;
        locateLayer?.Dispose(); locateLayer = null;
        selectionLayer?.Dispose(); selectionLayer = null;
        thumbMoving = locateMoving = false;
        hover = default;
    }
}
