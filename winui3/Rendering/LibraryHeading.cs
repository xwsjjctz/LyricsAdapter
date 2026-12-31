// SPDX-License-Identifier: GPL-3.0-only
// CollectionArtwork.swift and CollectionsView.swift, in scene coordinates.
using Microsoft.Graphics.Canvas;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    private int minutes;
    private float bannerPhase = 1;
    private double bannerStart = double.NegativeInfinity;
    private bool? wasPortrait;
    private readonly SleevePose[] lastSleeves = new SleevePose[4], fromSleeves = new SleevePose[4];
    private int lastCount;
    private string? bannerTrack;

    private readonly record struct SleevePose(Rect Box, float Angle, float Fan)
    {
        public SleevePose Towards(SleevePose target, float t) => new(
            Mix(Box, target.Box, t), (float)Lerp(Angle, target.Angle, t), (float)Lerp(Fan, target.Fan, t));

        public Vector4 Corners(int index, int count)
        {
            if (count == 1) return new(12);
            var radius = new Vector4(8 * Fan);
            float outer = 12 * (1 - Fan);
            switch (index)
            {
                case 0: radius.X += outer; break;
                case 1: radius.Y += outer; break;
                case 2: radius.W += outer; break;
                case 3: radius.Z += outer; break;
            }
            return radius;
        }
    }

    private void DrawHeading(CanvasDrawingSession ds, double time = 0)
    {
        var shelf = library.View;
        bannerPhase = 1;
        if (l.Grouped)
        {
            wasPortrait = null;
            string groupName = shelf.Category.Length > 0 ? shelf.Category :
                shelf.Group == "artist" ? Tr("全部艺术家", "All artists") : Tr("全部专辑", "All albums");
            HeadingArea = new(l.Sidebar + 22, 43, Min(320, l.Pane - 44), 34);
            using var shape = PanelShape(ds, HeadingArea, 8);
            ds.FillGeometry(shape, Ink(P.Light, HeadingArea.Contains(Pointer) ? .10 : .06));
            ds.Label(groupName, new(HeadingArea.X + 12, HeadingArea.Y, HeadingArea.Width - 48, 34), 14, ListTitle, 600);
            symbols.Draw(ds, Symbols.ExpandMore, Box(HeadingArea.Right - 17, HeadingArea.MidY(), 22, 22), 18, ListSecondary);
            return;
        }

        // Keep a readable title even at the minimum landscape window size.
        bool roomForFan = l.Portrait || l.Pane - 2 * l.ListMargin >= 180 + l.Sleeve * 3.1;
        int count = Visible.Count >= 4 && roomForFan ? 4 : Visible.Count == 0 ? 0 : 1;
        string? first = Visible.FirstOrDefault()?.Id;
        if (Reduced || flight != null || count == 0 || count != lastCount || first != bannerTrack || wasPortrait == null)
            bannerStart = double.NegativeInfinity;
        else if (wasPortrait != l.Portrait)
        {
            // A resize may reverse mid-flight. Start from the last rendered positions.
            Array.Copy(lastSleeves, fromSleeves, count);
            bannerStart = now;
        }
        wasPortrait = l.Portrait;
        lastCount = count;
        bannerTrack = first;
        double elapsed = now - bannerStart;
        float motion = Ease(elapsed / .56, .35, .15);
        float titlePhase = Ease((elapsed - .155) / .36, 0, .58);
        bannerPhase = Ease(elapsed / .36, 0, .58);
        NeedsFrame |= motion < 1;

        if (!l.Portrait && count > 0)
        {
            // The first track supplies both the sidebar thumbnail and the
            // palette. Sample at decode time, never read GPU pixels per frame.
            var track = Visible[0];
            art.Get(track, 128);
            (art.Tint(track) ?? new CollectionTint(ListBlue(), ListBlue())).Draw(ds, l);
        }
        double edge = l.Sleeve;
        double coverWidth = !l.Portrait && count == 4 ? 3.1 * edge : edge;
        double coverLeft = l.Portrait ? l.WidePortrait ? 24 : 22 : l.Width - l.ListMargin - 28 - coverWidth;
        var covers = new Rect(coverLeft, l.HeadingTop, coverWidth, edge);
        double x = !l.Portrait ? l.Sidebar + l.ListMargin + 22 :
            l.WidePortrait ? coverLeft : covers.Right + Clamp(l.Pane * .04f, 16, 32);
        double available = l.Portrait ? l.WidePortrait ? edge : l.Width - x - 22 : covers.Left - x - 20;
        double labelHeight = l.HeadingSize * 1.35;
        double summaryHeight = count > 0 || shelf.Count > 0 ? 25 : 0;
        double y = !l.Portrait ? covers.MidY() - (labelHeight + summaryHeight) * .5 :
            l.WidePortrait ? covers.Bottom + 32 : covers.Bottom - labelHeight - summaryHeight - 4;
        y += 8 * (1 - titlePhase);
        using (var alpha = titlePhase < 1 ? ds.CreateLayer(titlePhase) : null)
        {
            string title = shelf.Label(P.English);
            double titleWidth = Max(1, available - (l.Portrait ? 24 : 0));
            ds.Label(title, new(x, y, titleWidth, labelHeight), l.HeadingSize, ListTitle, 700);
            if (l.Portrait)
            {
                HeadingArea = new(x, y, Max(1, available), labelHeight);
                symbols.Draw(ds, Symbols.ExpandMore, Box(HeadingArea.Right - 11, HeadingArea.MidY(), 22, 22), 20, ListSecondary);
            }
            if (summaryHeight > 0)
            {
                string summary = shelf.Loading || count == 0 ? shelf.CountLabel(P.English) :
                    $"{Visible.Count} " + Tr("首歌曲", Visible.Count == 1 ? "song" : "songs");
                if (minutes > 0)
                    summary += " · " + (minutes >= 60 ? $"{minutes / 60} " + Tr("小时", "h") + " " : "") + $"{minutes % 60} " + Tr("分钟", "min");
                ds.Label(summary, new(x, y + labelHeight + 5, Max(1, available), 20), 13, ListSecondary, 500);
            }
        }
        if (count == 0) DrawShelfArtwork(ds, shelf, covers, 12);
        else DrawSleeves(ds, covers, count, motion, time);
    }

    private void DrawSleeves(CanvasDrawingSession ds, Rect slot, int count, float motion, double time)
    {
        if (l.Portrait && motion >= 1)
        {
            using var outline = PanelShape(ds, slot, 12);
            ds.SoftShadow(outline, slot, 15, 10, .30f);
        }
        for (int i = 0; i < count; i++)
        {
            double edge = slot.Height;
            SleevePose target;
            if (count == 1) target = new(slot, 0, l.Portrait ? 0 : 1);
            else if (l.Portrait)
            {
                edge /= 2;
                target = new(new Rect(slot.X + i % 2 * edge, slot.Y + i / 2 * edge, edge, edge), 0, 0);
            }
            else
            {
                var box = new Rect(slot.X + edge * .7 * i, slot.Y - (i is 1 or 2 ? edge * .05 : 0), edge, edge);
                float degrees = i switch { 0 => -9, 1 => -3, 2 => 4, _ => 10 };
                target = new(box, degrees * MathF.PI / 180, 1);
            }
            var pose = motion < 1 ? fromSleeves[i].Towards(target, motion) : target;
            lastSleeves[i] = pose;
            if (flight is { } plan)
            {
                float spread = plan.Cue(time - i * PosterDelay, .28, .54);
                double size = edge * (.83 + .17 * spread);
                pose = pose with { Box = Box(pose.Box.MidX() + (1.5 - i) * .6 * edge * (1 - spread),
                    pose.Box.MidY() + .12 * edge * (1 - spread), size, size) };
            }
            var save = ds.Transform;
            ds.Transform = Matrix3x2.CreateRotation(pose.Angle, pose.Box.Center()) * save;
            using var path = PanelShape(ds, pose.Box, pose.Corners(i, count));
            if (pose.Fan > 0) ds.SoftShadow(path, pose.Box, 7, 5, .25f * pose.Fan);
            using (ds.CreateLayer(1, path))
            {
                ds.Cover(art.Get(Visible[i], count == 4 ? 256 : 512), pose.Box);
                if (pose.Fan > 0) ds.DrawGeometry(path, White(.15 * pose.Fan), 2);
            }
            ds.Transform = save;
        }
    }
}
