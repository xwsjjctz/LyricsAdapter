// SPDX-License-Identifier: GPL-3.0-only
// Keep the panel templates and reading order aligned with SwiftUI WallLayout.swift.
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed class Wall
{
    private readonly record struct Tile(int X, int Y, int W, int H)
    {
        public Tile Place(int x, int y, int width, int height, bool mirrorX, bool mirrorY) =>
            new(x + (mirrorX ? width - X - W : X), y + (mirrorY ? height - Y - H : Y), W, H);
    }

    private static readonly Tile[][] Panels = [
        [new(0,0,4,4), new(4,0,2,2), new(4,2,2,2), new(0,4,3,2), new(3,4,3,2)],
        [new(0,0,3,3), new(3,0,3,3), new(0,3,2,3), new(2,3,2,3), new(4,3,2,3)],
        [new(0,0,2,2), new(2,0,2,2), new(4,0,2,2), new(0,2,3,4), new(3,2,3,4)],
        [new(0,0,4,3), new(4,0,2,3), new(0,3,2,3), new(2,3,2,3), new(4,3,2,3)]
    ];
    private static readonly Tile[][] Tail = [
        [],
        [new(0,0,6,4)],
        [new(0,0,3,3), new(3,0,3,3)],
        [new(0,0,4,4), new(4,0,2,2), new(4,2,2,2)],
        [new(0,0,3,3), new(3,0,3,3), new(0,3,3,3), new(3,3,3,3)]
    ];

    private int columns, rows;
    private int PerBand => columns / 6 * 5 + (columns % 6 == 3 ? 3 : 0);
    private double unit;
    private readonly List<Tile> tiles = [];
    private Dictionary<int, Tile> expanded = [];
    private Dictionary<int, Rect> from = [];
    private double start;
    private float progress;
    public bool Moving => from.Count != 0;
    public int Active { get; private set; } = -1;
    public double Height => rows * unit;
    public double Gap => columns == 6 ? 3 : 5;
    public double Lift => Gap * .94;

    private void Pack(int count)
    {
        tiles.Clear();
        rows = 0;
        for (int band = 0; tiles.Count < count; band++)
        {
            int first = tiles.Count;
            for (int x = 0; x < columns && tiles.Count < count; x += 6)
            {
                int left = count - tiles.Count;
                if (columns - x == 3)
                {
                    int h = left < 3 ? 3 : 2;
                    for (int i = 0; i < Min(left, 3); i++) tiles.Add(new(x, band * 6 + i * h, 3, h));
                    break;
                }
                int n = band * 3 + x / 6;
                foreach (var t in left < 5 ? Tail[left] : Panels[n % Panels.Length])
                    tiles.Add(t.Place(x, band * 6, 6, 6, left >= 5 && n % 3 == 2, left >= 5 && n % 5 >= 3));
            }
            tiles.Sort(first, tiles.Count - first, ReadingOrder);
            for (int i = first; i < tiles.Count; i++) rows = Max(rows, tiles[i].Y + tiles[i].H);
        }
    }

    private static readonly IComparer<Tile> ReadingOrder =
        Comparer<Tile>.Create((a, b) => (a.Y, a.X).CompareTo((b.Y, b.X)));

    // The array index identifies a song occurrence. Only this one panel gets
    // new positions and the enlarged cover occupies its nearest corner.
    private Dictionary<int, Tile> Expand(int index)
    {
        if (index < 0) return [];
        var active = tiles[index];
        int x = active.X / 6 * 6, y = active.Y / 6 * 6;
        int first = index / PerBand * PerBand;
        var members = Enumerable.Range(first, Min(PerBand, tiles.Count - first))
            .Where(i => tiles[i].X / 6 == active.X / 6).ToArray();
        if (members.Length < 3) return [];
        Tile[] template = members.Length switch
        {
            5 => Panels[0],
            4 => [new(0,0,4,4), new(4,0,2,4), new(0,4,3,2), new(3,4,3,2)],
            3 when active.W == 3 => [new(0,0,3,3), new(0,3,3,2), new(0,5,3,1)],
            _ => Tail[3]
        };
        int w = template.Max(t => t.X + t.W), h = template.Max(t => t.Y + t.H);
        bool right = active.X - x + active.W / 2 >= w / 2;
        bool bottom = active.Y - y + active.H / 2 >= h / 2;
        var slots = template.Select(t => t.Place(x, y, w, h, right, bottom)).ToArray();
        Array.Sort(slots, 1, slots.Length - 1, ReadingOrder);
        Dictionary<int, Tile> result = new() { [index] = slots[0] };
        int j = 1;
        foreach (int i in members) if (i != index) result[i] = slots[j++];
        return result;
    }

    public void Arrange(double width, int count, int active, double time, bool animate)
    {
        int cols = Max(6, (int)Round(width / 300, MidpointRounding.AwayFromZero) * 3);
        bool rebuild = count != tiles.Count || cols != columns;
        if (!animate || rebuild || unit != width / cols) from.Clear();
        unit = width / cols;
        if (rebuild)
        {
            columns = cols;
            Pack(count);
        }
        if (rebuild || active != Active)
        {
            var next = Expand(active);
            if (animate && !rebuild)
            {
                // If a second skip interrupts the first, retarget from the
                // displayed rectangles, including the panel still closing.
                var changed = from.Keys.Union(expanded.Keys).Union(next.Keys)
                    .Where(i => this[i] != Bounds(next.GetValueOrDefault(i, tiles[i])));
                from = changed.ToDictionary(i => i, i => this[i]);
                start = time;
            }
            expanded = next;
            Active = active;
        }
        if (!Moving) return;
        progress = Smooth(Phase((time - start) / .56));
        if (progress >= 1) from.Clear();
    }

    private Rect Bounds(Tile t) => new Rect(t.X * unit, t.Y * unit, t.W * unit, t.H * unit).Inset(Gap / 2);

    public Rect Target(int index) => Bounds(expanded.GetValueOrDefault(index, tiles[index]));

    public Rect this[int i] => from.TryGetValue(i, out var old) ? Mix(old, Target(i), progress) : Target(i);

    // Reflow can invert neighbours' Y order, but never crosses band edges.
    public (int First, int End) VisibleRange(double offset, double height) =>
        (Max(0, (int)Floor(offset / (6 * unit))) * PerBand,
         Min(tiles.Count, (int)Ceiling((offset + height) / (6 * unit)) * PerBand));
}
