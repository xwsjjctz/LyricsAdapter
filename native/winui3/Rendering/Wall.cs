// SPDX-License-Identifier: GPL-3.0-only
// Same band packing and deterministic mirror choices as SwiftUI WallLayout.swift.
using Windows.Foundation;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed class Wall
{
    private record struct Tile(int X, int Y, int W, int H);
    private static readonly Tile[][] Compact = [
        [],[new(0,0,6,3)],
        [new(0,0,4,4),new(4,0,2,4)],
        [new(0,0,4,2),new(4,0,2,4),new(0,2,4,2)],
        [new(0,0,4,2),new(4,0,2,2),new(0,2,2,2),new(2,2,4,2)],
        [new(0,0,4,4),new(4,0,2,4),new(0,4,2,2),new(2,4,2,2),new(4,4,2,2)],
        [new(0,0,4,2),new(4,0,2,2),new(0,2,2,4),new(2,2,4,2),new(2,4,2,2),new(4,4,2,2)],
        [new(0,0,2,2),new(2,0,2,2),new(4,0,2,4),new(0,2,4,2),new(0,4,4,4),new(4,4,2,2),new(4,6,2,2)]
    ];

    private static double Hash(int seed)
    {
        uint x = unchecked((uint)(seed + 1) * 0x9e3779b1);
        x = unchecked((x ^ (x >> 16)) * 0x85ebca6b);
        x = unchecked((x ^ (x >> 13)) * 0xc2b2ae35);
        return (x ^ (x >> 16)) / 4294967296d;
    }

    private static Tile[] Block(int w, bool hero) => (w, hero) switch
    {
        (7, true) => [new(0, 0, 4, 4), new(4, 0, 3, 3), new(4, 3, 3, 3), new(0, 4, 2, 2), new(2, 4, 2, 2)],
        (_, true) => [new(0, 0, 4, 4), new(4, 0, 2, 2), new(4, 2, 2, 2), new(0, 4, 2, 2), new(2, 4, 2, 2), new(4, 4, 2, 2)],
        (6, _) => [new(0, 0, 3, 3), new(3, 0, 3, 3), new(0, 3, 3, 3), new(3, 3, 3, 3)],
        (2, _) => [new(0, 0, 2, 2), new(0, 2, 2, 2), new(0, 4, 2, 2)],
        _ => [new(0, 0, w, 3), new(0, 3, w, 3)]
    };
    private static int Round(double x) => (int)Math.Round(x, MidpointRounding.AwayFromZero);
    private static List<Tile> Pack(int band, int cols, int remaining)
    {
        if (cols == 6)
            return Compact[Math.Min(7, remaining)].Select(t => band % 2 == 0 ? t : t with { X = 6 - t.X - t.W }).ToList();
        int count = cols < 12 && band % 2 == 1 ? 0 : Math.Max(1, Round(cols / 11d));
        int[] heroes = Enumerable.Range(0, count).Select(i => Hash(band * 31 + i) < .5 ? 7 : 6).ToArray();
        if (cols - heroes.Sum() == 1) heroes[0] = 13 - heroes[0];
        int left = cols - heroes.Sum();
        List<(int W, bool Hero)> blocks = [];
        foreach (int w in Hash(band * 17 + 3) < .3 ? new[] { 4, 6, 3, 2 } : new[] { 6, 3, 2 })
            while (left >= w && left - w != 1)
            {
                blocks.Add((w, false)); left -= w;
                if (w == 4) break;
            }
        int rotate = (int)(Hash(band * 7) * blocks.Count);
        blocks = [.. blocks.Skip(rotate), .. blocks.Take(rotate)];
        for (int i = 0; i < count; i++)
        {
            double frac = (i + (band % 2 == 0 ? .2 : .7)) / count;
            blocks.Insert(Math.Min(Round(frac * blocks.Count) + i, blocks.Count), (heroes[i], true));
        }
        List<Tile> tiles = [];
        int origin = 0;
        for (int i = 0; i < blocks.Count; i++)
        {
            var (width, hero) = blocks[i];
            foreach (var t in Block(width, hero))
            {
                int tx = Hash(band * 101 + i) < .5 ? width - t.X - t.W : t.X;
                int ty = Hash(band * 211 + i) < .35 ? 6 - t.Y - t.H : t.Y;
                tiles.Add(new(origin + tx, ty, t.W, t.H));
            }
            origin += width;
        }
        if (tiles.Count <= remaining) return tiles;
        bool big = remaining >= 3;
        tiles.Clear();
        if (big) tiles.Add(new(0, 0, 4, 4));
        int x = big ? 4 : 0, y = 0;
        while (tiles.Count < remaining)
        {
            if (x + 2 > cols) { y += 2; x = big && y < 4 ? 4 : 0; }
            tiles.Add(new(x, y, 2, 2)); x += 2;
        }
        return tiles;
    }

    private int columns;
    private readonly List<Tile> tiles = [];
    private double unit;
    private int rows;
    public double Height => rows * unit;
    public (bool Large, bool Details) Caption(int index)
    {
        var tile = tiles[index];
        return (tile.W >= 4 && tile.H >= 3, tile.W > 2 || tile.H > 2);
    }
    public Rect this[int i]
    {
        get
        {
            var t = tiles[i];
            return new(Math.Floor(t.X * unit), Math.Floor(t.Y * unit),
                Math.Ceiling((t.X + t.W) * unit) - Math.Floor(t.X * unit), Math.Ceiling((t.Y + t.H) * unit) - Math.Floor(t.Y * unit));
        }
    }
    public int FirstVisible(double scroll)
    {
        int lo = 0, hi = tiles.Count;
        while (lo < hi)
        {
            int mid = (lo + hi) / 2;
            if ((tiles[mid].Y + 4) * unit < scroll) lo = mid + 1;
            else hi = mid;
        }
        while (lo < tiles.Count && this[lo].Bottom < scroll) lo++;
        return lo;
    }

    public void Arrange(double width, int count)
    {
        int cols = width < 720 ? 6 : Math.Max(8, Round(width / 200) * 2);
        unit = width / cols;
        if (count == tiles.Count && cols == columns) return;
        columns = cols; tiles.Clear(); rows = 0;
        for (int band = 0; tiles.Count < count; band++)
        {
            List<Tile> items = count == 1 && columns == 6 ? [new(0, 0, 2, 2)] : Pack(band, cols, count - tiles.Count);
            foreach (var t in items.OrderBy(t => t.Y).ThenBy(t => t.X)) tiles.Add(t with { Y = t.Y + rows });
            rows += items.Max(t => t.Y + t.H);
        }
    }
}
