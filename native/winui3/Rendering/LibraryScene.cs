// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.Geometry;
using System.Numerics;
using Windows.Foundation;
using LyricsAdapter.Core;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private readonly Wall wall = new();
    private record Flight(double Start, double Duration, double ListOffset, double WallOffset);
    private Flight? flight;
    private readonly List<(Rect Area, int Index)> songs = [];
    private readonly List<(Rect Area, Shelf Shelf)> shelves = [];
    private double sidebarOffset;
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
    public Rect LocateArea, ImportArea, SelectArea;
    public Rect Thumb;
    public double MaxScroll { get; private set; }
    private string Tr(string zh, string en) => P.English ? en : zh;
    public int SongAt(Point point)
    {
        foreach (var (r, i) in songs) if (r.Contains(point)) return i;
        return -1;
    }
    public Shelf? ShelfAt(Point point) => shelves.FirstOrDefault(x => x.Area.Contains(point)).Shelf;
    public void Refresh(bool deselect = true)
    {
        Visible = library.View.Filtered().ToArray();
        if (deselect) FinishSelection();
        songs.Clear(); shelves.Clear();
        scrollTarget = null; flight = null;
    }
    public void ToggleLayout()
    {
        int anchor = songs.Where(x => x.Area.MidY() >= (P.List ? l.RowsTop : 0)).Select(x => x.Index).DefaultIfEmpty(0).First();
        double old = library.View.Scroll;
        P.List = !P.List;
        scrollTarget = null;
        if (Visible.Count == 0 || l.Width <= 0) return;
        wall.Arrange(l.Width, Visible.Count);
        double dest = Clamp(P.List ? anchor * Layout.Row : wall[anchor].Top, 0, Range());
        library.View.Scroll = dest;
        double duration = .758 + Min(.242, Max(0, songs.Count - 1) * .022);
        flight = Reduced || Focus.Open ? null : new(now, duration, P.List ? dest : old, P.List ? old : dest);
    }
    public void Locate(int index)
    {
        if (index < 0 || index >= Visible.Count || l.Width <= 0) return;
        wall.Arrange(l.Width, Visible.Count);
        double y = P.List ? index * Layout.Row - (l.Height - l.RowsTop - Layout.Row) / 2 : wall[index].MidY() - l.Height / 2;
        scrollTarget = Clamp(y, 0, Range());
        flight = null;
    }
    public void Scroll(double amount, bool sidebar = false)
    {
        flight = null;
        if (sidebar && P.List && l.Sidebar > 0)
        {
            sidebarOffset = Clamp(sidebarOffset + amount, 0, Max(0, library.VisibleShelves.Count() * 56 + 218 - l.Height));
            return;
        }
        scrollTarget = Clamp((scrollTarget ?? library.View.Scroll) + amount, 0, MaxScroll);
    }
    public void ScrollThumb(double delta)
    {
        scrollTarget = null; flight = null;
        library.View.Scroll = Clamp(library.View.Scroll + delta * MaxScroll / Max(1, l.Height - (P.List ? l.RowsTop : 0) - Thumb.Height), 0, MaxScroll);
    }
    private double Range() => Max(0, P.List ? Visible.Count * Layout.Row + l.RowsTop + (Selecting ? 174 : 102) - l.Height : wall.Height - l.Height);
    private void DrawLibrary(CanvasDrawingSession ds)
    {
        songs.Clear(); shelves.Clear();
        ImportArea = LocateArea = Thumb = default;
        var shelf = library.View;
        wall.Arrange(l.Width, Visible.Count);
        MaxScroll = Range();
        shelf.Scroll = Clamp(shelf.Scroll, 0, MaxScroll);
        if (scrollTarget is double dest)
        {
            dest = Clamp(dest, 0, MaxScroll);
            if (Reduced || Abs(shelf.Scroll - dest) < .35) { shelf.Scroll = dest; scrollTarget = null; }
            else { shelf.Scroll = Lerp(shelf.Scroll, dest, 1 - Exp(-dt * 18)); NeedsFrame = true; }
        }
        if (flight != null && now - flight.Start >= flight.Duration) flight = null;
        float t = flight == null ? 0 : (float)(P.List ? now - flight.Start : flight.Duration - (now - flight.Start));
        if (P.List || flight != null)
        {
            using var fade = flight == null ? null : ds.CreateLayer(Smooth(Phase(t, 0, .55)));
            DrawList(ds, flight?.ListOffset ?? shelf.Scroll, t);
        }
        if (!P.List || flight != null) DrawWall(ds, flight?.WallOffset ?? shelf.Scroll, t);
        if (Visible.Count == 0)
        {
            double x = P.List ? l.Sidebar + l.Pane / 2 : l.Width / 2;
            double y = l.Height / 2;
            bool local = shelf == library.Local;
            symbols.Draw(ds, Symbols.Music, Box(x, y - 76, 80, 64), 44, Ink(P.Light, .55));
            ds.Label(shelf.Search != "" ? Tr("没有匹配的歌曲", "No matches") : local ? Tr("还没有导入曲目", "Your music library is empty") :
                Tr("这里还没有歌曲", "No songs yet"), Box(x, y - 14, 350, 36), 21, Ink(P.Light), 700, CanvasHorizontalAlignment.Center);
            ds.Label(local ? Tr("拖入 MP3、FLAC 或音乐文件夹", "Drop MP3, FLAC or a folder here") : shelf.Label(P.English),
                Box(x, y + 19, 340, 28), 14, Ink(P.Light, .6), 400, CanvasHorizontalAlignment.Center);
            ImportArea = Box(x, y + 70, 150, 38);
            ds.FillRoundedRectangle(ImportArea, 19, 19, ThemeAccent(P.Light));
            ds.Label(shelf.Search != "" ? Tr("清空搜索", "Clear search") : local ? Tr("导入音乐", "Import music") : shelf == library.Cloud ?
                Tr("连接云端", "Connect") : Tr("搜索歌曲", "Find music"), ImportArea, 14, Ink(!P.Light), 600, CanvasHorizontalAlignment.Center);
        }
        if (MaxScroll > 0 && Pointer.X >= 0)
        {
            var top = P.List ? l.RowsTop : 0;
            double h = l.Height - top, thumb = Max(24, h * h / (h + MaxScroll));
            Thumb = new(l.Width - 10, top + shelf.Scroll / MaxScroll * (h - thumb), 7, thumb);
            ds.FillRoundedRectangle(Thumb, 3.5f, 3.5f, Ink(P.Light, .36));
        }
        if (Track != null && !songs.Any(x => Visible[x.Index].Id == Track.Id && x.Area.MidY() < (Track == null ? l.Height : l.Height - 80))
            && !Selecting)
        {
            LocateArea = Box(l.Width - 38, l.Height - 119, 40, 40);
            ds.FillCircle(LocateArea.Center(), 20, Rgb(36, 36, 41, .86));
            symbols.Draw(ds, Symbols.Locate, LocateArea, 21, White());
        }
    }

    private void DrawList(CanvasDrawingSession ds, double offset, float t)
    {
        ds.FillRectangle(l.Screen, P.Light ? White() : Rgb(30, 30, 30));
        if (!l.Portrait)
        {
            ds.FillRectangle(0, 0, l.Sidebar, l.Height, Ink(P.Light, .03));
            ds.DrawLine(l.Sidebar, 0, l.Sidebar, l.Height, Ink(P.Light, .08));
            using var clip = ds.CreateLayer(1, new Rect(0, 38, l.Sidebar, l.Height - 38));
            double y = 50 - sidebarOffset;
            int index = 0;
            foreach (var s in library.VisibleShelves)
            {
                if (index == 0 || index == 3)
                {
                    if (index == 3) y += 18;
                    ds.Label(index == 0 ? Tr("音乐库", "Library") : Tr("歌单", "Playlists"), new(20, y, l.Sidebar - 30, 24), 12, Ink(P.Light, .56), 600);
                    y += 28;
                }
                index++;
                var r = new Rect(10, y, l.Sidebar - 20, 52);
                shelves.Add((r, s));
                bool active = library.View == s;
                if (active || r.Contains(Pointer))
                    ds.FillRoundedRectangle(r, 6, 6, Ink(P.Light, active ? .08 : .05));
                if (active) ds.FillRoundedRectangle(r.X(), r.MidY() - 8, 3, 16, 1.5f, 1.5f, ThemeAccent(P.Light));
                if (s.Songs.Count > 0) ds.Cover(art.Get(s.Songs[0]), new(18, y + 7, 38, 38), 6);
                else
                {
                    ds.FillRoundedRectangle(18, (float)y + 7, 38, 38, 6, 6, Ink(P.Light, .065));
                    symbols.Draw(ds, s == library.Cloud ? Symbols.Cloud : s == library.Online ? Symbols.Online : Symbols.Music,
                        new(18, y + 7, 38, 38), 22, Ink(P.Light, .56));
                }
                ds.Label(s.Label(P.English), new(65, y + 6, l.Sidebar - 84, 21), 14, Ink(P.Light, .97), active ? 650 : 500);
                ds.Label($"{s.Songs.Count} " + Tr("首", "songs"), new(65, y + 28, l.Sidebar - 84, 17), 12, Ink(P.Light, .55));
                y += 56;
            }
        }
        var left = l.Sidebar + 22;
        var title = library.View.Category.Length > 0 ? library.View.Category : library.View.Label(P.English);
        double x = l.Portrait && Visible.Count > 0 ? left + l.Sleeve + 16 : left;
        float edge = l.Sleeve;
        double w = (l.Portrait ? l.Width - 18 : l.Width - 44 - (Visible.Count >= 4 ? edge * 3.1 : edge)) - x;
        double yLabel = l.HeadingTop + (l.Portrait ? edge - 62 : (edge - l.HeadingSize * 1.35 - 24) / 2);
        ds.Label(title, new(x, yLabel, w, l.HeadingSize * 1.35), l.HeadingSize, Ink(P.Light, .97), 700);
        var count = Visible.Count;
        var duration = (int)Round(Visible.Sum(s => s.Duration) / 60);
        string summary = $"{count} " + Tr("首歌曲", "songs");
        if (duration > 0) summary += "  ·  " + (duration >= 60 ? $"{duration / 60} " + Tr("小时", "h") + " " : "") + $"{duration % 60} " + Tr("分钟", "min");
        ds.Label(summary, new(x, yLabel + l.HeadingSize * 1.35 + 4, w, 21), 13, Ink(P.Light, .55), 500);
        if (count > 0) Sleeves(ds);
        if (l.Pane > 480)
        {
            Fields(ds, new(l.Sidebar + 14, l.RowsTop - 37, l.Pane - 28, 33), null, false);
            ds.DrawLine(l.Sidebar + 14, l.RowsTop - 4, l.Width - 14, l.RowsTop - 4, Ink(P.Light, .09));
        }
        using var region = ds.CreateLayer(1, new Rect(l.Sidebar, l.RowsTop, l.Pane, Max(1, l.Height - l.RowsTop)));
        for (int i = Max(0, (int)(offset / Layout.Row)); i < count; i++)
        {
            var r = l.RowRect(i, offset);
            if (r.Top > l.Height) break;
            songs.Add((r, i));
            var s = Visible[i];
            bool current = !Selecting && s.Id == Track?.Id, selected = Selection.Contains(s.Id);
            if (current || r.Contains(Pointer)) ds.FillRoundedRectangle(r, 5, 5, Ink(P.Light, .06));
            if (current) ds.FillRoundedRectangle(r.X(), r.MidY() - 8, 3, 16, 1.5f, 1.5f, ThemeAccent(P.Light));
            using var alpha = Selection.Count > 0 && !selected ? ds.CreateLayer(.55f) : null;
            if (selected) ds.DrawRoundedRectangle(r.Inset(1), 5, 5, ThemeAccent(P.Light), 2);
            var thumb = l.Thumb(i, offset);
            if (flight == null || t > .84)
            {
                ds.Cover(art.Get(s), thumb, 6);
                if (current) Bars(ds, thumb);
            }
            Fields(ds, r, s, current);
            if (i == DropIndex) ds.DrawLine(r.X(), r.Y(), r.Right.F(), r.Y(), ThemeAccent(P.Light), 3);
        }
    }
    private void Fields(CanvasDrawingSession ds, Rect r, Song? s, bool current)
    {
        bool artist = l.Pane >= 880 && !l.Portrait, album = l.Pane >= 640 && !l.Portrait;
        float x = r.X() + 8 + (s == null && l.Portrait ? 0 : 52);
        double width = r.Right - x - (l.Pane <= 480 ? 68 : 96) - (artist ? 32 : album ? 16 : 0);
        double first = width * (artist ? 40d / 93 : album ? 1.45 / 2.45 : 1);
        float y = r.MidY();
        var muted = Ink(P.Light, s == null ? .48 : .62);
        float size = s == null ? 12 : 14;
        bool extra = !artist && s != null;
        ds.Label(s?.Title ?? Tr("标题", "Title"), new(x, y - (extra ? 18 : 10), first, 20),
            size, s == null ? muted : current ? ThemeAccent(P.Light) : Ink(P.Light, .96), current ? 600 : 500);
        if (extra) ds.Label(album ? s!.Artist : s!.Subtitle, new(x, y + 2, first, 16), 12, muted, 500);
        double col = x + first + 16;
        if (artist)
        {
            ds.Label(s?.Artist ?? Tr("艺术家", "Artist"), new(col, y - 10, width * 23 / 93, 20), size, muted, 500);
            col += width * 23 / 93 + 16;
        }
        if (album) ds.Label(s?.Album ?? Tr("专辑", "Album"), new(col, y - 10, r.Right - col - 96, 20), size, muted, 500);
        ds.Label(s == null ? Tr("时长", "Time") : s.Duration > 0 ? Clock(s.Duration) : "—", new(r.Right - 63, y - 10, 55, 20), size, muted, 500, CanvasHorizontalAlignment.Right);
    }
    private void Sleeves(CanvasDrawingSession ds)
    {
        int count = Visible.Count >= 4 ? 4 : 1;
        float edge = l.Sleeve;
        if (l.Portrait)
        {
            var r = new Rect(22, l.HeadingTop, edge, edge);
            using var path = CanvasGeometry.CreateRoundedRectangle(ds, r, 12, 12);
            using var clip = ds.CreateLayer(1, path);
            if (count == 1) ds.Cover(art.Get(Visible[0]), r);
            else for (int i = 0; i < 4; i++) ds.Cover(art.Get(Visible[i]), new(22 + i % 2 * edge / 2, l.HeadingTop + i / 2 * edge / 2, edge / 2, edge / 2));
        }
        else for (int i = 0; i < count; i++)
        {
            var box = new Rect(l.Width - 30 - edge * (count == 1 ? 1 : 3.1 - .7 * i), l.HeadingTop - (i is 1 or 2 ? edge * .05 : 0), edge, edge);
            float angle = count == 1 ? 0 : new float[] { -9, -3, 4, 10 }[i] * MathF.PI / 180;
            var save = ds.Transform;
            ds.Transform = Matrix3x2.CreateRotation(angle, box.Center()) * save;
            ds.Shadow(box, 8, 8, 3, .18f);
            ds.Cover(art.Get(Visible[i]), box, 8);
            ds.Transform = save;
        }
    }
    private void Bars(CanvasDrawingSession ds, Rect box)
    {
        ds.FillRoundedRectangle(box, 6, 6, Black(.35));
        for (int i = 0; i < 3; i++)
        {
            double h = (i == 1 ? 16 : i == 2 ? 11 : 9) * (player.Playing && !Reduced ? .8 - .45 * Cos((now + .3 * i) * PI / .9) : 1);
            ds.FillRoundedRectangle(Box(box.MidX() + 5 * (i - 1), box.MidY() + 8 - h / 2, 3.5, h), 1.5f, 1.5f, White());
        }
    }
    private void DrawWall(CanvasDrawingSession ds, double offset, float t)
    {
        int first = wall.FirstVisible(offset);
        for (int i = first; i < Visible.Count; i++)
        {
            var r = wall[i].Shift(0, -offset);
            if (r.Top > l.Height) break;
            if (r.Bottom < 0) continue;
            var song = Visible[i];
            float travel = 0;
            var image = art.Get(song, r.Width * ds.Dpi / 96 > 512 ? 896 : 512);
            if (flight != null)
            {
                double delay = Min(flight.Duration - .758, (i - first) * .022);
                travel = Smooth(Phase(t, delay, delay + .758));
                var row = l.Thumb(i, flight.ListOffset);
                if (row.Bottom < l.RowsTop || row.Top > l.Height)
                {
                    ds.Cover(image, r, 0, 1 - travel);
                    continue;
                }
                double side = Min(r.Width, r.Height), scale = Lerp(1, row.Width / side, travel);
                var rect = Mix(r, row, travel);
                r = Box(rect.MidX(), rect.MidY(), Lerp(r.Width, side, travel) * scale, Lerp(r.Height, side, travel) * scale);
            }
            else songs.Add((r, i));
            bool hover = r.Contains(Pointer), current = Track?.Id == song.Id, selected = Selection.Contains(song.Id);
            ds.Cover(image, r, travel * 6, 1, hover && !Reduced && flight == null ? 1.04f : 1);
            if (travel >= .68f) continue;
            using var clip = ds.CreateLayer(1 - Phase(travel, 0, .68), r);
            bool large = r.Width > l.Width * .28 && r.Height > 180;
            bool details = large || hover || selected || r.Height > r.Width * 1.2;
            using var gradient = Gradient(ds, new(r.X, r.Y + r.Height * .35, r.Width, r.Height * .65), Black(0), Black(details ? .74 : .5));
            ds.FillRectangle(r, gradient);
            int pad = large ? 14 : 10;
            ds.Label(song.Title, new(r.X + pad, r.Bottom - pad - (details ? 16 : 0) - (large ? 26 : 19), r.Width - pad * 2, large ? 26 : 19), large ? 19 : 13, White(), 750);
            if (details) ds.Label(song.Artist, new(r.X + pad, r.Bottom - pad - 16, r.Width - pad * 2, 16), large ? 12 : 11, White(.78), 500);
            if (Selecting && !selected) ds.FillRectangle(r, Rgb(29, 24, 38, .36));
            if (current || selected || DropIndex == i)
            {
                float power = selected || !player.Playing || Reduced ? 1 : .77f + .23f * MathF.Sin((float)now * 3.5f);
                for (int n = 1; n <= 12; n++) ds.DrawRectangle(r.Inset(n), Rgb(241, 155, 209, (n <= 3 ? .88 : .25 / n) * power), 2);
            }
            if (Selecting)
            {
                var badge = Box(r.Right - 19, r.Top + 19, 18, 18);
                ds.FillCircle(badge.Center(), 9, selected ? Blue : Black(.23));
                ds.DrawCircle(badge.Center(), 8.4f, White(.75), 1.3f);
                if (selected) symbols.Draw(ds, Symbols.Check, badge, 16, White());
            }
        }
    }
    private void DrawSelection(CanvasDrawingSession ds, CanvasRenderTarget background)
    {
        SelectArea = Box(l.Width / 2, l.Height - 141, Min(P.English ? 360 : 304, l.Width - 20), 46);
        fx.Glass(ds, background, SelectArea, 23, Material.Sheet, P.Light);
        string[] labels = [$"{Selection.Count} " + Tr("首已选中", "selected"), Tr("全选", "All"), Tr("移除所选", "Remove"), Tr("完成", "Done")];
        var remove = Selection.Count > 0 ? ThemeAccent(P.Light) : Ink(P.Light, .35);
        for (int i = 0; i < labels.Length; i++)
        {
            var slot = new Rect(SelectArea.X + i * SelectArea.Width / 4, SelectArea.Y, SelectArea.Width / 4, 46);
            if (i > 0 && (i != 2 || Selection.Count > 0) && slot.Contains(Pointer))
                ds.FillRoundedRectangle(slot.Inset(5), 14, 14, Ink(P.Light, .08));
            ds.Label(labels[i], slot, 13, i == 2 ? remove : Ink(P.Light), 600, CanvasHorizontalAlignment.Center);
        }
    }
}
