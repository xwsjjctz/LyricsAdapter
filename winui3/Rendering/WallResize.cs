// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// Keep the outgoing and incoming grids fixed. Indices identify individual
// occurrences even when a playlist contains the same song more than once.
internal sealed class WallResize
{
    internal sealed record Grid(float Width, float Height, Dictionary<int, Rect> Tiles)
    {
        public static Grid Capture(Wall wall, float width, float height, double offset)
        {
            var (first, end) = wall.VisibleRange(offset, height);
            Dictionary<int, Rect> tiles = [];
            for (int i = first; i < end; i++)
            {
                var r = wall[i].Shift(0, -offset);
                if (r.Bottom > 0 && r.Top < height) tiles.Add(i, r);
            }
            return new(width, height, tiles);
        }

        public Rect Center(Rect rect, float width, float height) =>
            rect.Shift((width - Width) / 2, (height - Height) / 2);
    }

    public readonly Grid From, To;
    public readonly int Active;
    public readonly (int Index, double Fraction)? Anchor;

    public WallResize(Wall wall, int count, float width, float height, double scroll,
                      float targetWidth, float targetHeight, double inset)
    {
        From = Grid.Capture(wall, width, height, scroll);
        var next = new Wall();
        next.Arrange(targetWidth, count, wall.Active, 0, false);
        double offset = 0;
        bool playing = From.Tiles.ContainsKey(wall.Active);
        if (From.Tiles.Count > 0 && (scroll >= 1 || playing && next.Target(wall.Active).Top >= targetHeight))
        {
            int index = playing ? wall.Active : From.Tiles.MinBy(pair => Abs(pair.Value.MidY() - height / 2)).Key;
            double fraction = Clamp(From.Tiles[index].MidY() / height, 0, 1);
            Anchor = (index, fraction);
            offset = Clamp(next.Target(index).MidY() - fraction * targetHeight, 0, Max(0, next.Height + inset - targetHeight));
        }
        To = Grid.Capture(next, targetWidth, targetHeight, offset);
        Active = playing && To.Tiles.ContainsKey(wall.Active) ? wall.Active : -1;
    }

    public readonly record struct Frame(float Blend, float OutgoingDetails, float IncomingDetails, int Moving, Rect Cover);

    public Frame At(float width, float height)
    {
        // Match WindowPreset's smoothstep at 20% and 80%. A reversal just
        // samples the same geometry in reverse order.
        const double edge = .104;
        double p = (width - From.Width) / (To.Width - From.Width);
        float t = Phase(p, edge, 1 - edge);
        int moving = t > 0 && t < 1 ? Active : -1;
        float travel = t * t * (3 - 2 * t);
        var cover = moving < 0 ? default : Mix(From.Center(From.Tiles[moving], width, height),
            To.Center(To.Tiles[moving], width, height), travel);
        return new(Smooth(t), 1 - Smooth(Phase(p, 0, edge)), Smooth(Phase(p, 1 - edge, 1)), moving, cover);
    }
}

internal sealed partial class Scene
{
    private WallResize? wallResize;
    private bool CanResizeWall => !Reduced && !P.List && flight == null && !Focus.Open && Panel.Width <= 0 &&
        Visible.Count > 0 && wallSource == Visible && wallSize.Width > 0 && wallSize.Height > 0;

    public void PrepareWallResize(float width, float height)
    {
        if (!CanResizeWall || wallTrack != Track?.Id || width <= 0 || height <= 0)
        {
            wallResize = null;
            return;
        }
        if (wallResize is { } plan &&
            (Abs(plan.From.Width - width) < 1 || Abs(plan.To.Width - width) < 1)) return;
        wallResize = null;
        if (Abs(wallSize.Width - width) < 1) return;
        scrollTarget = null;
        hoveredPoster = leavingPoster = -1;
        wallResize = new(wall, Visible.Count, wallSize.Width, wallSize.Height, library.View.Scroll,
            width, height, WallInset);
        // ArrangeWall uses this same anchor when the real client size settles.
        wallAnchor = wallResize.Anchor;
    }

    private void DrawResizingWall(CanvasDrawingSession ds, WallResize plan)
    {
        var frame = plan.At(l.Width, l.Height);
        int Edge(Rect rect) => Max(rect.Width, rect.Height) * ds.Dpi / 96 > 512 ? 896 : 512;
        void DrawGrid(WallResize.Grid grid, float opacity, float details)
        {
            if (opacity <= 0)
            {
                // Warm the destination during the outgoing caption fade.
                if (grid == plan.To)
                    foreach (var (index, rect) in grid.Tiles) art.Get(Visible[index], Edge(rect));
                return;
            }
            using var clip = ds.CreateLayer(1, grid.Center(new Rect(0, 0, grid.Width, grid.Height), l.Width, l.Height));
            foreach (var (index, rect) in grid.Tiles)
            {
                if (index == frame.Moving) continue;
                var r = grid.Center(rect, l.Width, l.Height);
                if (r.Right <= 0 || r.Left >= l.Width || r.Bottom <= 0 || r.Top >= l.Height) continue;
                var image = art.Get(Visible[index], Edge(rect));
                ds.Cover(image, r, 0, opacity);
                if (details > 0) DrawPosterDetails(ds, r, index, false, opacity: details);
            }
        }
        DrawGrid(plan.To, frame.Blend, frame.IncomingDetails);
        DrawGrid(plan.From, 1 - frame.Blend, frame.OutgoingDetails);
        if (frame.Moving >= 0)
            ds.Cover(art.Get(Visible[frame.Moving], Edge(plan.From.Tiles[frame.Moving])), frame.Cover);
    }
}
