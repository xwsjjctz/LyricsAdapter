// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Text;
using System.Numerics;
using Windows.Foundation;
using Windows.UI;
using LyricsAdapter.Core;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private readonly Wall wall = new();
    private IReadOnlyList<Song>? wallSource;
    private string? wallTrack;
    private (float Width, float Height) wallSize;
    private (int Index, double Fraction)? wallAnchor;
    public int ClickedPoster = -1;
    private CollectionTint wallTint;
    private Rect playingPoster;
    private const double PosterHover = .2;
    private int hoveredPoster = -1, leavingPoster = -1;
    private double posterChanged;
    private float leavingZoom;
    private const double PosterTravel = .6, PosterDelay = .014, MaxPosterDelay = .15;
    private const double ThumbnailFade = PosterTravel * .046, PosterFade = PosterTravel * .067;
    private record Flight(double Start, double Duration, double ListOffset, double WallOffset, int First)
    {
        public double Delay(int i) => Clamp((i - First) * PosterDelay, 0, Duration - PosterTravel);
        public float Cue(double time, double start, double span) => Smooth(Phase(time / Duration, start, start + span));
    }
    private Flight? flight;
    private readonly List<(Rect Area, int Index)> songs = [];
    private readonly List<(Rect Area, Shelf Shelf)> shelves = [];
    private double sidebarOffset, sidebarRange;
    private Shelf? sidebarSelection;
    private double? scrollTarget;
    public IReadOnlyList<Song> Visible { get; private set; } = [];
    public readonly HashSet<string> Selection = [];
    public bool MultiSelect;
    public bool Selecting => MultiSelect || Selection.Count > 0;
    public void FinishSelection()
    {
        MultiSelect = false;
        Selection.Clear();
    }
    public int DropIndex = -1;
    public Rect ImportArea, SelectArea, HeadingArea;
    public double ListClipTop { get; private set; }
    public Rect Thumb;
    public bool DraggingThumb;
    private Fade locateFade, selectionLift, scrollFade;
    private Rect locateBox;
    private bool canLocate;

    // Retarget from the last painted value, including a reversal in the
    // middle of a scroll. Never derive opacity from the frame count.
    private struct Fade
    {
        private bool target;
        private double start;
        private float from;
        public float Value { get; private set; }
        public bool Update(bool show, double time, bool reduced)
        {
            if (target != show)
            {
                from = Value;
                target = show;
                start = time;
            }
            float t = reduced ? 1 : Ease((time - start) / .18, 0, .58);
            Value = (float)Lerp(from, show ? 1 : 0, t);
            return t < 1 && from != (show ? 1 : 0);
        }
    }

    public bool LocateHit(Point p)
    {
        if (Focus.Open || wallResize != null || locateFade.Value <= .01f || !locateBox.Contains(p)) return false;
        // The same scaled cubic corner as the continuous glass contour.
        double radius = CornerExtent(locateBox, locateBox.W() * (12f / 38));
        double x = Max(0, Abs(p.X - locateBox.MidX()) - locateBox.Width * .5 + radius) / radius;
        double y = Max(0, Abs(p.Y - locateBox.MidY()) - locateBox.Height * .5 + radius) / radius;
        return x * x * x + y * y * y <= 1;
    }
    public bool CanLocate(Point p) => canLocate && LocateHit(p);
    public double MaxScroll { get; private set; }
    private string Tr(string zh, string en) => P.English ? en : zh;
    public int SongAt(Point point)
    {
        if (LocateHit(point) || P.List && point.Y < ListClipTop) return -1;
        if (!P.List && wall.Moving && songs.Any(s => s.Index == wall.Active && s.Area.Contains(point))) return wall.Active;
        foreach (var (r, i) in songs) if (r.Contains(point)) return i;
        return -1;
    }
    public Shelf? ShelfAt(Point point) => shelves.FirstOrDefault(x => x.Area.Contains(point)).Shelf;
    public void Refresh(bool deselect = true)
    {
        Visible = library.View.Filtered().ToArray();
        minutes = Visible.Count > 0 && Visible.All(s => s.Duration > 0 && double.IsFinite(s.Duration))
            ? Max(1, (int)Round(Visible.Sum(s => s.Duration) / 60, MidpointRounding.AwayFromZero)) : 0;
        if (deselect) FinishSelection();
        songs.Clear(); shelves.Clear();
        scrollTarget = null; flight = null;
        hoveredPoster = leavingPoster = ClickedPoster = -1;
        ClearMovingCaptions();
        wallSource = null;
        wallAnchor = null;
        wallResize = null;
    }
    private double WallInset => Selecting ? 150 : 90;
    private void ArrangeWall(bool followChange = false)
    {
        bool sameSource = wallSource == Visible;
        bool tapped = ClickedPoster >= 0 && ClickedPoster < Visible.Count && Visible[ClickedPoster].Id == Track?.Id;
        bool changed = wallTrack != Track?.Id || tapped;
        int index = tapped ? ClickedPoster : wall.Active;
        ClickedPoster = -1;
        wallTrack = Track?.Id;
        if (!sameSource || changed)
        {
            wallSource = Visible;
            if (wallTrack == null) index = -1;
            else if (index < 0 || index >= Visible.Count || Visible[index].Id != wallTrack)
            {
                index = -1;
                for (int i = 0; i < Visible.Count; i++)
                    if (Visible[i].Id == wallTrack) { index = i; break; }
            }
        }
        bool follow = followChange && sameSource && !Focus.Open;
        if (!follow || changed || scrollTarget != null) wallAnchor = null;
        bool resizing = follow && !changed && scrollTarget == null && wallSize != (l.Width, l.Height);
        if (resizing && wallAnchor == null && library.View.Scroll >= 1 && songs.Count > 0)
        {
            // Hold the same song through all intermediate preset widths.
            var best = songs.MinBy(s => s.Index == index ? -1 : Abs(s.Area.MidY() - wallSize.Height / 2));
            wallAnchor = (best.Index, Clamp(best.Area.MidY() / wallSize.Height, 0, 1));
        }
        wallSize = (l.Width, l.Height);
        wall.Arrange(l.Width, Visible.Count, index, now, follow && !Reduced);
        if (resizing && wallAnchor is { } anchor)
            library.View.Scroll = wall.Target(anchor.Index).MidY() - anchor.Fraction * l.Height;
        if (changed || !wall.Moving) ClearMovingCaptions();
        NeedsFrame |= wall.Moving;
        if (!follow || !changed || index < 0 || library.Active != library.View) return;
        var target = wall.Target(index);
        double offset = library.View.Scroll;
        if (target.Top < offset || target.Bottom > offset + l.Height - WallInset)
            scrollTarget = WallCenter(index);
    }

    private double WallCenter(int index) => wall.Target(index).MidY() - (l.Height - WallInset) / 2;

    public void ToggleLayout(double time)
    {
        wallResize = null;
        int anchor = songs.Where(x => x.Area.MidY() >= (P.List ? l.RowsTop : 0)).Select(x => x.Index).DefaultIfEmpty(0).First();
        double old = library.View.Scroll;
        P.List = !P.List;
        scrollTarget = null;
        if (Visible.Count == 0 || l.Width <= 0) return;
        ArrangeWall();
        double dest = Clamp(P.List ? anchor * Layout.Row : wall[anchor].Top, 0, Range());
        library.View.Scroll = dest;
        double wallOffset = P.List ? old : dest;
        var (start, end) = wall.VisibleRange(wallOffset, l.Height);
        int first = -1, count = 0;
        for (int i = start; i < end; i++)
        {
            var tile = wall[i];
            if (tile.Bottom < wallOffset || tile.Top > wallOffset + l.Height) continue;
            if (first < 0) first = i;
            count++;
        }
        double duration = PosterTravel + Min(MaxPosterDelay, Max(0, count - 1) * PosterDelay);
        flight = Reduced || Focus.Open || count == 0 ? null : new(time, duration, P.List ? dest : old, wallOffset, first);
    }
    public void Locate(int index)
    {
        if (index < 0 || index >= Visible.Count || l.Width <= 0) return;
        wallResize = null;
        if (!P.List)
        {
            ArrangeWall();
            if (wall.Active >= 0 && Visible[index].Id == wallTrack) index = wall.Active;
        }
        double y = P.List ? index * Layout.Row - (l.Height - l.RowsTop - Layout.Row) / 2 : WallCenter(index);
        scrollTarget = Clamp(y, 0, Range());
        flight = null;
    }
    public void Scroll(double amount, bool sidebar = false)
    {
        if (wallResize != null) return;
        wallAnchor = null;
        flight = null;
        if (sidebar && P.List && l.Sidebar > 0)
        {
            sidebarOffset = Clamp(sidebarOffset + amount, 0, sidebarRange);
            return;
        }
        scrollTarget = Clamp((scrollTarget ?? library.View.Scroll) + amount, 0, MaxScroll);
    }
    public void ScrollThumb(double delta)
    {
        wallAnchor = null;
        scrollTarget = null; flight = null;
        library.View.Scroll = Clamp(library.View.Scroll + delta * MaxScroll / Max(1, l.Height - (P.List ? ListClipTop : 0) - Thumb.Height), 0, MaxScroll);
    }
    private double Range() => Max(0, P.List ? Visible.Count * Layout.Row + l.RowsTop + (Selecting ? 174 : 102) - l.Height
        : wall.Height + WallInset - l.Height);
    private void DrawLibrary(CanvasDrawingSession ds)
    {
        RenderStats.Current?.Library();
        playingPoster = indicatorBox = default;
        if (wallResize != null)
        {
            if (CanResizeWall && wallTrack == Track?.Id)
            {
                songs.Clear();
                Thumb = default;
                DrawResizingWall(ds, wallResize);
                return;
            }
            wallResize = null;
        }
        if (!P.List || flight != null) ArrangeWall(flight == null);
        songs.Clear(); shelves.Clear();
        ImportArea = Thumb = HeadingArea = default;
        ListClipTop = l.RowsTop;
        var shelf = library.View;
        MaxScroll = Range();
        shelf.Scroll = Clamp(shelf.Scroll, 0, MaxScroll);
        if (scrollTarget is double dest)
        {
            dest = Clamp(dest, 0, MaxScroll);
            if (Reduced || Abs(shelf.Scroll - dest) < .35) { shelf.Scroll = dest; scrollTarget = null; }
            else { shelf.Scroll = Lerp(shelf.Scroll, dest, 1 - Exp(-dt * 18)); NeedsFrame = true; }
        }
        if (flight != null && (now - flight.Start >= flight.Duration || Reduced || Focus.Open || Panel.Width > 0)) flight = null;
        float t = flight == null ? 0 : (float)(P.List ? now - flight.Start : flight.Duration - (now - flight.Start));
        if (P.List || flight != null)
            DrawList(ds, flight?.ListOffset ?? shelf.Scroll, t);
        if (!P.List || flight != null) DrawWall(ds, flight?.WallOffset ?? shelf.Scroll, t);
        if (Visible.Count == 0)
        {
            double x = P.List ? l.Sidebar + (l.Pane + l.HeaderColumn) / 2 : l.Width / 2;
            double top = P.List && (l.Portrait || l.Grouped) ? l.RowsTop - (l.Pane <= 480 ? 16 : 37) : 38;
            double bottom = l.Height - (Track == null ? 0 : 86);
            double y = Min((bottom + top) / 2, bottom - 92);
            double width = Min(350, (P.List ? l.Pane - l.HeaderColumn : l.Width) - 28);
            bool local = shelf == library.Local;
            bool retry = shelf.ReadOnly && (shelf.Failed || !shelf.Loaded);
            if (y - top >= 104)
                symbols.Draw(ds, retry ? Symbols.Refresh : Symbols.Music, Box(x, y - 76, 80, 64), 44, Ink(P.Light, .55));
            ds.Label(shelf.Loading ? Tr("正在加载…", "Loading…") : shelf.Failed ? Tr("加载失败", "Could not load songs") :
                retry ? Tr("等待加载", "Ready to load") : shelf.Search != "" ? Tr("没有匹配的歌曲", "No matches") : local ? Tr("还没有导入曲目", "Your music library is empty") :
                Tr("这里还没有歌曲", "No songs yet"), Box(x, y - 14, width, 36), 21, Ink(P.Light), 700, CanvasHorizontalAlignment.Center);
            ds.Label(local ? Tr("拖入 MP3、FLAC、M4A 或音乐文件夹", "Drop MP3, FLAC, M4A or a folder here") : shelf.Label(P.English),
                Box(x, y + 19, width, 28), 14, Ink(P.Light, .6), 400, CanvasHorizontalAlignment.Center);
            if (!shelf.Loading)
            {
                ImportArea = Box(x, y + 70, 150, 38);
                ds.FillRoundedRectangle(ImportArea, 19, 19, ThemeAccent(P.Light));
                ds.Label(shelf.Search != "" ? Tr("清空搜索", "Clear search") : local ? Tr("导入音乐", "Import music") :
                    shelf.Failed ? Tr("重试", "Retry") : shelf.ReadOnly ? Tr("刷新", "Refresh") : Tr("搜索歌曲", "Find music"),
                    ImportArea, 14, Ink(!P.Light), 600, CanvasHorizontalAlignment.Center);
            }
        }
        if (MaxScroll > 0 && flight == null)
        {
            var top = P.List ? ListClipTop : 0;
            double h = l.Height - top, thumb = Max(24, h * h / (h + MaxScroll));
            double right = l.Width - (P.List ? l.ListMargin : 0);
            Thumb = new(right - 14, top + shelf.Scroll / MaxScroll * (h - thumb), 14, thumb);
            if (indicator == null) NeedsFrame |= DrawThumb(ds);
        }
        if (indicator == null) NeedsFrame |= UpdateLocate();
    }
    private bool DrawThumb(CanvasDrawingSession ds)
    {
        double top = P.List ? ListClipTop : 0;
        double right = l.Width - (P.List ? l.ListMargin : 0);
        bool active = Thumb.Contains(Pointer) || DraggingThumb;
        bool hovered = Pointer.Y >= top && Pointer.X >= (P.List ? l.Sidebar + l.ListMargin + l.HeaderColumn : 0) && Pointer.X <= right;
        bool moving = scrollFade.Update(active || hovered || scrollTarget != null, now, Reduced);
        float width = active ? 9 : 6;
        ds.FillRoundedRectangle(Thumb.MidX() - width / 2, Thumb.Y(), width, Thumb.H(),
            width / 2, width / 2, Ink(P.Light, .42 * scrollFade.Value));
        return moving;
    }
    private bool UpdateLocate()
    {
        // Moving tiles do not represent the visible range of either page.
        if (Track == null || Focus.Open) canLocate = false;
        else if (flight == null)
        {
            bool onscreen = library.Active == library.View && songs.Any(x =>
                (P.List ? Visible[x.Index].Id == Track?.Id : x.Index == wall.Active) &&
                x.Area.Bottom >= (P.List ? ListClipTop : 0) && x.Area.Top <= l.Height - (Selecting ? 144 : 86));
            canLocate = !onscreen;
        }
        bool moving = locateFade.Update(canLocate, now, Reduced);
        moving |= selectionLift.Update(Selecting, now, Reduced);
        double side = 38 * (.9 + .1 * locateFade.Value);
        double center = l.Width - l.LocateInset - 19;
        locateBox = Box(center, l.Height - 129 - selectionLift.Value * 58, side, side);
        return moving;
    }
    private void DrawLocate(CanvasDrawingSession ds, CanvasRenderTarget background)
    {
        if (locateFade.Value <= 0) return;
        float scale = locateBox.W() / 38;
        using var fade = ds.CreateLayer(locateFade.Value);
        fx.Glass(ds, background, locateBox, 12 * scale, Material.Bar, P.Light);
        symbols.Draw(ds, Symbols.Locate, locateBox, 20 * scale, Ink(P.Light));
    }

    private Color ListBlue(double opacity = 1) => P.Light ? Rgb(0, 122, 255, opacity) : Rgb(10, 132, 255, opacity);
    private Color ListTitle => P.Light ? Rgb(29, 29, 31) : Rgb(245, 245, 247);
    private Color ListSecondary => Ink(P.Light, P.Light ? .5 : .55);
    private Color ListHover => Ink(P.Light, P.Light ? .04 : .05);
    private void DrawSidebar(CanvasDrawingSession ds, float progress)
    {
        if (l.Portrait) return;
        ds.FillRectangle(0, 0, l.Sidebar, l.Height, Ink(P.Light, .03));
        ds.DrawLine(l.Sidebar, 0, l.Sidebar, l.Height, Ink(P.Light, .08));
        using var clip = ds.CreateLayer(1, new Rect(0, 38, l.Sidebar, l.Height - 38));
        float gutter = Clamp(l.Width * .01f, 8, 14), edge = Clamp(l.Width * .032f, 32, 38);
        var entries = library.VisibleShelves.ToArray();
        double height = edge + 16;
        double bottom = l.Height - (Track == null ? 0 : 102);
        int firstCollection = Array.FindIndex(entries, s => s.IsCollection);
        sidebarRange = Max(0, 52 + 26 + entries.Length * height + (firstCollection >= 0 ? 46 : 0) + 14 - bottom);
        if (sidebarSelection != library.View)
        {
            sidebarSelection = library.View;
            int i = Array.IndexOf(entries, sidebarSelection);
            double top = 78 + i * height + (firstCollection >= 0 && i >= firstCollection ? 46 : 0);
            if (top - sidebarOffset < 38) sidebarOffset = top - 38;
            else if (top + height - sidebarOffset > bottom) sidebarOffset = top + height - bottom;
        }
        sidebarOffset = Clamp(sidebarOffset, 0, sidebarRange);
        double y = 52 - sidebarOffset;
        bool collections = false;
        for (int i = 0; i < entries.Length; i++)
        {
            var shelf = entries[i];
            if (i == 0 || !collections && shelf.IsCollection)
            {
                collections = shelf.IsCollection;
                if (collections) y += 20;
                ds.Label(collections ? Tr("歌单", "Playlists") : Tr("音乐库", "Library"),
                    new(gutter + 8, y, l.Sidebar - 2 * gutter - 16, 20), 12, ListSecondary, 600);
                y += 26;
            }
            if (y > l.Height) break;
            var r = new Rect(gutter, y, l.Sidebar - 2 * gutter, height - 2);
            y += height;
            if (r.Bottom <= 38) continue;
            if (P.List && progress > .01f) shelves.Add((r.Shift(-18 * (1 - progress), 0), shelf));
            bool active = library.View == shelf;
            if (active || r.Contains(Pointer))
            {
                using var shape = PanelShape(ds, r, 8);
                ds.FillGeometry(shape, active ? ListBlue(P.Light ? .12 : .20) : ListHover);
            }
            var box = new Rect(r.X + 8, r.Y + 7, edge, edge);
            DrawShelfArtwork(ds, shelf, box, 6);
            double x = box.Right + 10, w = r.Right - x - 8;
            ds.Label(shelf.Label(P.English), new(x, r.MidY() - 19, w, 20), 14, ListTitle, active ? 600 : 500);
            string caption = shelf.Loading ? Tr("正在加载…", "Loading…") : shelf.Failed ? Tr("点击重试", "Click to retry") : shelf.CountLabel(P.English);
            ds.Label(caption, new(x, r.MidY() + 3, w, 16), 12, ListSecondary);
        }
    }

    private void DrawShelfArtwork(CanvasDrawingSession ds, Shelf shelf, Rect box, float corner)
    {
        if (shelf.Artwork is { } song)
            ds.Cover(art.Get(song, box.Width <= 40 ? 128 : 320), box, shelf.IsCloud ? box.W() * .23f : corner);
        else
            symbols.Draw(ds, shelf.Failed ? Symbols.Refresh : shelf.IsProvider ? Symbols.Playlist :
                shelf == library.Online ? Symbols.History : Symbols.Music, box, box.W() * .58f, ListSecondary);
    }

    private void DrawList(CanvasDrawingSession ds, double offset, float t)
    {
        float surface = flight == null ? 1 : Smooth(Phase(t, 0, .22 * PosterTravel));
        ds.FillRectangle(l.Screen, P.Light ? White(surface) : Rgb(30, 30, 30, surface));
        float sidebar = flight?.Cue(t, .26, .5) ?? 1;
        var original = ds.Transform;
        ds.Transform = Matrix3x2.CreateTranslation(-18 * (1 - sidebar), 0) * original;
        using (var fade = sidebar < 1 ? ds.CreateLayer(sidebar) : null) DrawSidebar(ds, sidebar);
        ds.Transform = original;
        if (Visible.Count == 0)
        {
            if (l.Portrait || l.Grouped) DrawHeading(ds);
            return;
        }
        float header = flight?.Cue(t, .27, .59) ?? 1;
        using (var fade = header < 1 ? ds.CreateLayer(header) : null) DrawHeading(ds, t);
        if (!P.List || header < .01f) HeadingArea = default;
        using var entrance = bannerPhase < 1 ? ds.CreateLayer(.4f + .6f * bannerPhase) : null;
        double travel = (1 - bannerPhase) * (l.Portrait ? -24 : 24);
        var firstRow = l.RowRect(0, -travel);
        ListClipTop = firstRow.Top;
        using (var fade = header < 1 ? ds.CreateLayer(header) : null)
        {
            if (l.Pane > 480)
                Fields(ds, new(firstRow.X, firstRow.Top - 37, firstRow.Width, 33), null, false);
            ds.DrawLine(firstRow.X(), firstRow.Y() - 4, firstRow.Right.F(), firstRow.Y() - 4, Ink(P.Light, .08));
        }
        using var region = ds.CreateLayer(1, new Rect(l.Sidebar, firstRow.Top, l.Pane, Max(1, l.Height - firstRow.Top)));
        for (int i = Max(0, (int)(offset / Layout.Row)); i < Visible.Count; i++)
        {
            var r = l.RowRect(i, offset - travel);
            if (r.Top > l.Height) break;
            float rowAlpha = 1, thumbAlpha = 1;
            if (flight is { } plan)
            {
                var poster = wall[i].Shift(0, -plan.WallOffset);
                if (poster.Bottom >= 0 && poster.Top <= l.Height)
                {
                    double elapsed = t - plan.Delay(i);
                    float progress = Smooth(Phase(elapsed, 0, PosterTravel));
                    double drift = Clamp(poster.Top - r.Top, r.Top - firstRow.Top < 32 ? 0 : -32, 32);
                    r = r.Shift(0, drift * (1 - progress));
                    rowAlpha = Smooth(Phase(progress, .53, 1));
                    thumbAlpha = Smooth(Phase(elapsed, PosterTravel - PosterFade - ThumbnailFade, PosterTravel - PosterFade));
                }
                else rowAlpha = plan.Cue(t, .62, .32);
            }
            if (P.List && rowAlpha > .01f) songs.Add((r, i));
            bool hovered = !SeparateRowHover && P.List && Pointer.Y >= firstRow.Top && r.Contains(Pointer) && !LocateHit(Pointer);
            DrawListRow(ds, r, i, hovered, rowAlpha, thumbAlpha);
        }
    }

    private bool SeparateRowHover => indicator != null && bannerPhase >= 1;
    private bool Marked(int j) => j >= 0 && j < Visible.Count && (Selecting ? Selection.Contains(Visible[j].Id) : Visible[j].Id == Track?.Id);

    private void DrawListRow(CanvasDrawingSession ds, Rect r, int i, bool hovered, float rowAlpha, float thumbAlpha)
    {
        var song = Visible[i];
        bool marked = Marked(i), current = !Selecting && marked;
        if (Selecting && !marked) rowAlpha *= .55f;
        using var alpha = rowAlpha < 1 ? ds.CreateLayer(rowAlpha) : null;
        if (current || hovered)
        {
            using var shape = PanelShape(ds, r, 8);
            ds.FillGeometry(shape, current ? ListBlue() : ListHover);
        }
        if (Selecting && marked)
        {
            using var outline = PanelShape(ds, r.Inset(1.5), 6.5f);
            ds.DrawGeometry(outline, Rgb(241, 155, 209), 3);
        }
        // Skip the divider on both sides of highlighted rows without
        // painting over an adjacent playing or selection outline.
        if (!marked && !hovered && !Marked(i + 1) && (i + 1 == Visible.Count || SeparateRowHover || !r.Shift(0, Layout.Row).Contains(Pointer)))
            ds.FillRectangle(r.X() + 60, r.Bottom.F() - 1, r.W() - 68, 1, Ink(P.Light, .08));
        var thumb = new Rect(r.X + 8, r.Y + 6.5, 40, 40);
        if (thumbAlpha > 0)
        {
            using var handoff = thumbAlpha < 1 ? ds.CreateLayer(thumbAlpha) : null;
            ds.Cover(art.Get(song, 128), thumb, 8);
            if (current) Bars(ds, thumb);
        }
        Fields(ds, r, song, current);
        if (i == DropIndex) ds.DrawLine(r.X(), r.Y(), r.Right.F(), r.Y(), ThemeAccent(P.Light), 3);
    }

    private void Fields(CanvasDrawingSession ds, Rect r, Song? s, bool current)
    {
        bool artist = l.Pane >= 880 && !l.Portrait, album = l.Pane >= 640 && !l.Portrait;
        float x = r.X() + 8 + (s == null && l.Portrait ? 0 : 52);
        double right = r.Right - 8, end = right - l.DurationWidth - l.ColumnGap;
        double width = Max(0, end - x - (artist ? 32 : album ? 16 : 0));
        double first = width * (artist ? 40d / 93 : album ? 1.45 / 2.45 : 1);
        float y = r.MidY();
        var muted = s == null ? Ink(P.Light, .42) : current ? White(.8) : ListSecondary;
        float size = s == null ? 12 : 14;
        bool extra = !artist && s != null;
        ds.Label(s?.Title ?? Tr("标题", "Title"), new(x, y - (extra ? 18 : 10), first, 20),
            size, s == null ? muted : current ? White() : ListTitle, 500);
        if (extra) ds.Label(album ? s!.Artist : s!.Subtitle, new(x, y + 2, first, 16), 12, muted, 500);
        double col = x + first + 16;
        if (artist)
        {
            ds.Label(s?.Artist ?? Tr("艺术家", "Artist"), new(col, y - 10, width * 23 / 93, 20), size, muted, 500);
            col += width * 23 / 93 + 16;
        }
        if (album) ds.Label(s?.Album ?? Tr("专辑", "Album"), new(col, y - 10, end - col, 20), size, muted, 500);
        if (Selecting)
        {
            if (s != null) SelectionMark(ds, Box(right - 11, y, 22, 22), Selection.Contains(s.Id));
        }
        else ds.Label(s == null ? Tr("时长", "Time") : s.Duration > 0 ? Clock(s.Duration) : "—",
            new(right - l.DurationWidth, y - 10, l.DurationWidth, 20), size, current ? White(.8) : Ink(P.Light, .42), 500, CanvasHorizontalAlignment.Right);
    }

    private void SelectionMark(CanvasDrawingSession ds, Rect box, bool selected)
    {
        // The same white 18-DIP outline in a 22-DIP slot on both surfaces.
        // A dark under-stroke preserves contrast over light artwork and white rows.
        ds.DrawCircle(box.Center(), 8.25f, Black(.55), 3.5f);
        ds.DrawCircle(box.Center(), 8.25f, White(), 1.5f);
        if (!selected) return;
        symbols.Draw(ds, Symbols.Check, box.Shift(0, 1), 15, Black(.68));
        symbols.Draw(ds, Symbols.Check, box, 15, White());
    }

    private void Bars(CanvasDrawingSession ds, Rect box)
    {
        using var shape = PanelShape(ds, box, 8);
        ds.FillGeometry(shape, Black(.35));
        if (indicator != null) { indicatorBox = box; return; }
        for (int i = 0; i < 3; i++)
        {
            double h = (i == 1 ? 16 : i == 2 ? 11 : 9) * (player.Playing && !Reduced ? .8 - .45 * Cos((now + .3 * i) * PI / .9) : 1);
            ds.FillRoundedRectangle(Box(box.MidX() + 5.5 * (i - 1), box.MidY() + 8 - h / 2, 3.5, h), 1.5f, 1.5f, White());
        }
    }
    private void DrawWall(CanvasDrawingSession ds, double offset, float t)
    {
        if (Visible.Count == 0) return;
        var source = Track ?? Visible[0];
        art.Get(source, 128);
        wallTint = art.Tint(source) ?? CollectionTint.PosterDefault;
        var (first, end) = wall.VisibleRange(offset, l.Height);
        float hoverAmount = 0;
        if (indicator == null)
        {
            int over = -1;
            if (flight == null && !wall.Moving)
                for (int i = first; i < end; i++)
                    if (wall[i].Shift(0, -offset).Contains(Pointer)) { over = i; break; }
            if (over != hoveredPoster)
            {
                leavingPoster = hoveredPoster;
                leavingZoom = Ease((now - posterChanged) / PosterHover, 0, .58);
                hoveredPoster = over;
                posterChanged = now;
            }
            hoverAmount = Ease((now - posterChanged) / PosterHover, 0, .58);
            NeedsFrame |= !Reduced && hoverAmount < 1 && (hoveredPoster >= 0 || leavingPoster >= 0);
        }
        // Keep the expanding tile above its neighbours while they trade places.
        int raised = wall.Moving && wall.Active >= first && wall.Active < end ? wall.Active : -1;
        for (int slot = first; slot < end + (raised >= 0 ? 1 : 0); slot++)
        {
            if (slot == raised) continue;
            int i = slot == end ? raised : slot;
            var r = wall[i].Shift(0, -offset);
            if (r.Top > l.Height || r.Bottom < 0) continue;
            var song = Visible[i];
            float travel = 0;
            var destination = wall.Moving ? wall.Target(i) : r;
            var image = art.Get(song, Max(destination.Width, destination.Height) * ds.Dpi / 96 > 512 ? 896 : 512);
            float posterAlpha = 1;
            if (flight != null)
            {
                double elapsed = t - flight.Delay(i);
                travel = Smooth(Phase(elapsed, 0, PosterTravel));
                var row = l.Thumb(i, flight.ListOffset);
                if (row.Bottom < l.RowsTop || row.Top > l.Height)
                {
                    float exit = Smooth(Phase(elapsed, .14 * PosterTravel, .78 * PosterTravel));
                    r = Box(r.MidX(), r.MidY(), r.W() * (1 - .2 * exit), r.H() * (1 - .2 * exit));
                    ds.Cover(image, r, 0, 1 - exit);
                    if (!P.List && exit < .99f) songs.Add((r, i));
                    continue;
                }
                posterAlpha = 1 - Smooth(Phase(elapsed, PosterTravel - PosterFade, PosterTravel));
                double side = Min(r.Width, r.Height), scale = Lerp(1, row.Width / side, travel);
                var rect = Mix(r, row, travel);
                r = Box(rect.MidX(), rect.MidY(), Lerp(r.Width, side, travel) * scale, Lerp(r.Height, side, travel) * scale);
            }
            if (!P.List && posterAlpha > .01f) songs.Add((r, i));
            bool hover = indicator == null && i == hoveredPoster;
            float amount = hover ? hoverAmount : indicator == null && i == leavingPoster ? leavingZoom * (1 - hoverAmount) : 0;
            if (!Selecting && !Reduced && flight == null && !wall.Moving) r = r.Inset(-wall.Lift * amount);
            using var handoff = posterAlpha < 1 ? ds.CreateLayer(posterAlpha) : null;
            using var shape = travel > 0 ? PanelShape(ds, r, travel * 8) : null;
            using var mask = shape == null ? null : ds.CreateLayer(1, shape);
            ds.Cover(image, r);
            if (travel * 1.72f >= 1) continue;
            if (i == wall.Active && !Selecting && indicator != null && !wall.Moving)
            {
                playingPoster = r;
                if (Min(r.Width, r.Height) >= 228) continue;
            }
            DrawPosterDetails(ds, r, i, hover, travel);
        }
    }

    private static int PosterPadding(Rect r) => Min(r.Width, r.Height) switch
    {
        < 150 => 9,
        >= 228 => 19,
        _ => 13
    };

    private string? PosterLine()
    {
        var captions = player.Captions;
        int ms = player.CaptionMs, index = captions.Index(ms);
        if (indicator != null && player.Rate > 0 && index + 1 < captions.Lines.Length)
            WakeAt(now + (captions.Lines[index + 1].Start - ms) / (1000 * player.Rate));
        if (index < 0 || captions.Lines[index].Estimated || Track is not { } track) return null;
        string text = captions.Lines[index].Text.Trim();
        if (text.Length == 0 || text == track.Title || text == track.Artist ||
            text.StartsWith(track.Title + " - ", StringComparison.Ordinal)) return null;
        return text;
    }

    private void DrawPosterDetails(CanvasDrawingSession ds, Rect r, int i, bool hover, float travel = 0, float opacity = 1)
    {
        var song = Visible[i];
        bool current = i == wall.Active, selected = Selection.Contains(song.Id);
        using var clip = ds.CreateLayer(opacity * (1 - Smooth(Phase(travel * 1.72))), r);
        if (!hover && !current)
        {
            using var tint = new CanvasLinearGradientBrush(ds, wallTint.PosterStart, wallTint.PosterEnd)
            {
                StartPoint = new(r.X(), r.Y()), EndPoint = new(r.Right.F(), r.Bottom.F()),
                Opacity = P.Light ? .18f : .29f
            };
            ds.FillRectangle(r, tint);
        }
        using var gradient = new CanvasLinearGradientBrush(ds, [
            new CanvasGradientStop { Position = 0, Color = Black(.09) },
            new CanvasGradientStop { Position = .32f, Color = Black(0) },
            new CanvasGradientStop { Position = .53f, Color = Black(current ? .26 : .17) },
            new CanvasGradientStop { Position = .76f, Color = Black(current ? .72 : .56) },
            new CanvasGradientStop { Position = 1, Color = Black(.92) }
        ]) { StartPoint = new(0, r.Y()), EndPoint = new(0, r.Bottom.F()) };
        ds.FillRectangle(r, gradient);
        bool moving = wall.Moving && wallResize == null && flight == null;
        var target = moving ? wall.Target(i) : r;
        string? line = current && Min(target.Width, target.Height) >= 228 && !Selecting
            ? (indicator == null || wall.Moving ? PosterLine() : posterLyric) : null;
        if (moving) DrawMovingCaption(ds, i, r, target, line);
        else DrawPosterText(ds, r, song, current, hover, line);

        if (current && !Selecting)
        {
            ds.DrawRectangle(r.Inset(1.5), Black(.52), 3);
            ds.DrawRectangle(r.Inset(1), wallTint.Main, 2);
            if (indicator == null || wall.Moving) DrawPosterGlow(ds, r, ReadPosterGlow());
        }
        if (DropIndex == i) ds.DrawRectangle(r.Inset(1.5), Rgb(247, 158, 214), 3);
        if (Selecting)
        {
            if (selected) ds.DrawRectangle(r.Inset(1.5), Rgb(241, 155, 209), 3);
            else ds.FillRectangle(r, Black(.4));
            SelectionMark(ds, Box(r.Right - 19, r.Top + 19, 22, 22), selected);
        }
    }

    // Record text once per visible occurrence at its final wrap width.
    // Keep only the live frame, gradients and meter on the per-frame path.
    private readonly Dictionary<int, (CanvasCommandList Drawing, string? Line)> movingCaptions = [];

    private void ClearMovingCaptions()
    {
        if (movingCaptions.Count == 0) return;
        foreach (var item in movingCaptions.Values) item.Drawing.Dispose();
        movingCaptions.Clear();
    }

    private void DrawMovingCaption(CanvasDrawingSession ds, int i, Rect r, Rect target, string? line)
    {
        var bounds = new Rect(0, 0, target.Width, target.Height);
        if (!movingCaptions.TryGetValue(i, out var caption) || caption.Line != line)
        {
            caption.Drawing?.Dispose();
            var drawing = new CanvasCommandList(ds);
            using (var draw = drawing.CreateDrawingSession())
                DrawPosterText(draw, bounds, Visible[i], i == wall.Active, false, line);
            movingCaptions[i] = caption = (drawing, line);
        }
        float scale = Min(1.25f, Min(r.W() / target.W(), r.H() / target.H()));
        var transform = ds.Transform;
        ds.Transform = Matrix3x2.CreateScale(scale) *
            Matrix3x2.CreateTranslation(r.X(), r.Bottom.F() - target.H() * scale) * transform;
        ds.DrawImage(caption.Drawing, Vector2.Zero, bounds);
        ds.Transform = transform;
    }

    private static void DrawPosterText(CanvasDrawingSession ds, Rect r, Song song, bool current, bool hover, string? line)
    {
        bool compact = Min(r.Width, r.Height) < 150, featured = Min(r.Width, r.Height) >= 228;
        int pad = PosterPadding(r), spacing = featured ? 5 : 2;
        float x = r.X() + pad, width = r.W() - 2 * pad, bottom = r.Bottom.F() - pad;
        float titleSize = Clamp(Min(r.W() * .098f, r.H() * .11f), 15, current ? 36 : 28);
        if (line != null)
        {
            using var lyric = MetadataText(ds, line, 16, 600, CanvasHorizontalAlignment.Left, width, 2);
            bottom -= Min(lyric.LayoutBounds.H(), (float)lyric.RequestedSize.Height);
            ds.DrawTextLayout(lyric, x, bottom + 1, Black(.42));
            ds.DrawTextLayout(lyric, x, bottom, White());
            bottom -= spacing + 5;
        }
        if ((!compact || current || hover) && song.Artist.Length > 0)
        {
            float size = compact ? 11 : featured ? 14 : 12;
            ds.Label(song.Artist, new(x, bottom - size * 1.35, width, size * 1.35), size, White(.82), 600);
            bottom -= size * 1.35f + spacing;
        }
        using var title = MetadataText(ds, song.Title, titleSize, 850, CanvasHorizontalAlignment.Left, width, compact ? 1 : 2);
        if (song.Title.Length > 0) title.SetCharacterSpacing(0, song.Title.Length, 0, -titleSize * .027f, 0);
        float top = bottom - Min(title.LayoutBounds.H(), (float)title.RequestedSize.Height);
        ds.DrawTextLayout(title, x, top + 1, Black(.42));
        ds.DrawTextLayout(title, x, top, White());
    }

    private Rect SelectionBox => Box(l.Width / 2, l.Height - 141, Min(P.English ? 360 : 304, l.Width - 20), 46);
    private void DrawSelection(CanvasDrawingSession ds, CanvasRenderTarget background)
    {
        SelectArea = SelectionBox;
        fx.Glass(ds, background, SelectArea, 23, Material.Sheet, P.Light);
        string[] labels = [$"{Selection.Count} " + Tr("首已选中", "selected"), Tr("全选", "All"), Tr("移除所选", "Remove"), Tr("完成", "Done")];
        var remove = Selection.Count > 0 ? ThemeAccent(P.Light) : Ink(P.Light, .35);
        for (int i = 0; i < labels.Length; i++)
        {
            var slot = new Rect(SelectArea.X + i * SelectArea.Width / 4, SelectArea.Y, SelectArea.Width / 4, 46);
            if (i > 0 && (i != 2 || Selection.Count > 0) && slot.Contains(Pointer))
            {
                using var outline = PanelShape(ds, slot.Inset(5), 14);
                ds.FillGeometry(outline, Ink(P.Light, .08));
            }
            ds.Label(labels[i], slot, 13, i == 2 ? remove : Ink(P.Light), 600, CanvasHorizontalAlignment.Center);
        }
    }
}
