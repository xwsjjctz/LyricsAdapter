// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    public bool VolumePopup;
    public double? Preview;
    public bool EditingVolume;
    public Rect VolumeRect => new(l.Bar.Right - 184, l.Bar.Top - 60, 174, 48);
    public Rect VolumeTrack => Focus.Open ? l.Portrait
        ? new(l.Footer.X + 45, l.Footer.Bottom - 44, l.Footer.Width - 132, 44)
        : Box(l.Footer.X + 300 * l.Scale, l.Footer.Y + 64 * l.Scale, 68 * l.Scale, 24 * l.Scale)
        : VolumeRect.Inset(16);
    public Rect SeekTrack
    {
        get
        {
            if (Focus.Open) return l.Portrait ? new(l.Footer.X, l.Footer.Y, l.Footer.Width, 32)
                : Box(l.Footer.MidX(), l.Footer.Y + 22 * l.Scale, 238 * l.Scale, 18 * l.Scale);
            return l.Width < 560 ? default : new(l.Bar.X + 335, l.Bar.MidY() - 14, Max(22, l.Bar.Width - (l.Width >= 680 ? 451 : 388)), 28);
        }
    }
    public bool SeekHit(Point p) => Track != null && (!Focus.Open || controls > .12f) && SeekTrack.Width > 0 && SeekTrack.Contains(p);
    public bool VolumeHit(Point p) => Track != null && (Focus.Open ? controls > .12f : VolumePopup) && VolumeTrack.Inset(-5).Contains(p);
    public static double FractionAt(Point p, Rect r) => Clamp((p.X - r.X) / Max(1, r.Width), 0, 1);
    public IEnumerable<(string Key, Rect Area)> Buttons()
    {
        if (Track == null || !Ready || ControlOpacity < .08f) yield break;
        if (!Focus.Open)
        {
            double start = l.Width < 560 ? l.Bar.Right - 121 : l.Bar.X + 192;
            double y = l.Bar.MidY();
            yield return ("previous", Box(start + 15, y, 30, 40));
            yield return ("play", Box(start + 51, y, 38, 44));
            yield return ("next", Box(start + 88, y, 32, 40));
            if (l.Width >= 680)
            {
                yield return ("mute", Box(l.Bar.Right - 60, y, 32, 36));
                yield return ("mode", Box(l.Bar.Right - 28, y, 32, 36));
            }
        }
        else if (l.Portrait)
        {
            double y = l.Footer.Y + 104;
            yield return ("previous", Box(l.Footer.MidX() - l.Footer.Width * .29, y, 50, 54));
            yield return ("play", Box(l.Footer.MidX(), y, 68, 66));
            yield return ("next", Box(l.Footer.MidX() + l.Footer.Width * .29, y, 50, 54));
            yield return ("mute", Box(l.Footer.X + 19, l.Footer.Bottom - 22, 38, 44));
            yield return ("mode", Box(l.Footer.Right - 20, l.Footer.Bottom - 22, 40, 44));
        }
        else
        {
            Rect At(int x, int side) => Box(l.Footer.X + x * l.Scale, l.Footer.Y + 64 * l.Scale, side * l.Scale, 42 * l.Scale);
            yield return ("mode", At(32, 36));
            yield return ("previous", At(90, 36));
            yield return ("play", At(138, 44));
            yield return ("next", At(186, 36));
            yield return ("mute", At(240, 36));
        }
    }
    private void DrawBar(CanvasDrawingSession ds)
    {
        ds.Cover(art.Get(Track), l.Source, 12);
        float w = l.Width < 560 ? Max(22, l.Bar.W() - 204) : 112;
        float x = l.Bar.X() + 70, y = l.Bar.MidY();
        Marquee(ds, Track!.Title, new(x, y - 20, w, 18), 12.5f, 600, 1);
        Marquee(ds, Track.Artist, new(x, y + 2, w, 16), 10.5f, 400, .68);
        DrawButtons(ds);
        if (l.Width >= 560) DrawSeek(ds);
    }
    private string? marqueeSong;
    private double marqueeStart;
    private void Marquee(CanvasDrawingSession ds, string label, Rect r, float size, int weight, double opacity)
    {
        if (string.IsNullOrWhiteSpace(label)) return;
        if (marqueeSong != Track?.Id) { marqueeSong = Track?.Id; marqueeStart = now; }
        var color = Ink(P.Light, opacity);
        using var format = Format(size, weight);
        using var text = new CanvasTextLayout(ds, label[..Min(4096, label.Length)], format, 65536, r.H());
        double distance = Ceiling(text.LayoutBounds.Width) + 32;
        using var clip = ds.CreateLayer(1, r);
        double offset = 0;
        if (!Reduced && distance > r.Width + 33)
        {
            double travel = Max(5, distance / 28);
            offset = Clamp(((now - marqueeStart) % (travel + 2) - 2) / travel, 0, 1) * distance;
            NeedsFrame |= offset > 0;
            ds.DrawTextLayout(text, (float)(r.X + distance - offset), r.Y(), color);
        }
        ds.DrawTextLayout(text, (float)(r.X - offset), r.Y(), color);
    }
    private void DrawFocusControls(CanvasDrawingSession ds)
    {
        DrawSeek(ds);
        DrawButtons(ds);
        Slider(ds, VolumeTrack, P.Muted ? 0 : P.Volume, true, l.Portrait, true);
        if (l.Portrait)
            symbols.Draw(ds, Symbols.VolumeUp, new(VolumeTrack.Right + 4, VolumeTrack.Top, 34, 44), 23, White(.78));
    }
    private void DrawButtons(CanvasDrawingSession ds)
    {
        bool light = !Focus.Open && P.Light;
        foreach (var (key, r) in Buttons())
        {
            float x = r.MidX(), y = r.MidY();
            bool big = Focus.Open && l.Portrait;
            bool lens = Focus.Open && !big;
            if (!lens && r.Contains(Pointer)) ds.FillCircle(x, y, Min(r.W(), r.H()) * .49f, Ink(light, .13));
            var color = lens && key == "mode" ? P.Mode == PlaybackMode.Order ?
                White(.70) : ThemeAccent(P.Light) : Ink(light, .93);
            string glyph = key switch
            {
                "mode" => P.Mode switch
                {
                    PlaybackMode.Random => Symbols.Shuffle,
                    PlaybackMode.Repeat => Symbols.RepeatOne,
                    _ => Symbols.Repeat
                },
                "mute" => P.Muted || P.Volume <= 0 ? Symbols.Muted : big ? Symbols.VolumeDown : Symbols.VolumeUp,
                "previous" => Symbols.Previous,
                "next" => Symbols.Next,
                _ => player.Pending ? Symbols.Working : player.Playing ? Symbols.Pause : Symbols.Play
            };
            float size = key switch
            {
                "mode" => big ? 24 : lens ? 22 * l.Scale : 20,
                "mute" => big ? 24 : lens ? 24 * l.Scale : 22,
                "play" => big ? 52 : lens ? 34 * l.Scale : 30,
                _ => big ? 42 : lens ? 26 * l.Scale : 24
            };
            var transform = ds.Transform;
            if (glyph == Symbols.Working && !Reduced)
            {
                NeedsFrame = true;
                ds.Transform = Matrix3x2.CreateRotation((float)(now * 5), new Vector2(x, y)) * transform;
            }
            symbols.Draw(ds, glyph, r, size, color);
            ds.Transform = transform;
        }
    }
    private void DrawSeek(CanvasDrawingSession ds)
    {
        var r = SeekTrack;
        double duration = player.Duration, time = Preview ?? player.Position;
        Slider(ds, r, duration > 0 ? time / duration : 0, Focus.Open, Focus.Open && l.Portrait, false);
        bool under = Focus.Open && l.Portrait;
        if (Focus.Open && !under)
        {
            float scale = l.Scale;
            var ink = White(.7);
            ds.Label(Clock(time), Box(r.Left - 24 * scale, r.MidY(), 40 * scale, 14 * scale),
                10 * scale, ink, 500, CanvasHorizontalAlignment.Center);
            ds.Label(Clock(duration), Box(r.Right + 24 * scale, r.MidY(), 40 * scale, 14 * scale),
                10 * scale, ink, 500, CanvasHorizontalAlignment.Center);
            return;
        }
        float font = under ? 12 : 10.5f;
        var color = Ink(!Focus.Open && P.Light, under ? .9 : .64);
        const double pad = 7;
        ds.Label(Clock(time), under ? new Rect(r.X, r.MidY() + 6, 50, 18) : new Rect(r.Left - pad - 36, r.MidY() - 10, 36, 20),
            font, color, 500, under ? CanvasHorizontalAlignment.Left : CanvasHorizontalAlignment.Right);
        ds.Label(Clock(duration), under ? new Rect(r.Right - 50, r.MidY() + 6, 50, 18) : new Rect(r.Right + pad, r.MidY() - 10, 36, 20),
            font, color, 500, under ? CanvasHorizontalAlignment.Right : CanvasHorizontalAlignment.Left);
    }
    private void Slider(CanvasDrawingSession ds, Rect rect, double progress, bool focus, bool portrait, bool volume)
    {
        bool active = volume ? EditingVolume : Preview != null;
        bool hover = rect.Contains(Pointer);
        float h = portrait ? (active ? 10 : 5) : focus ? (active || hover ? 6 : 4) : 4;
        float x = rect.X(), y = rect.MidY();
        float w = rect.W() * (float)Clamp(progress, 0, 1);
        ds.FillRoundedRectangle(x, y - h / 2, rect.W(), h, h / 2, h / 2, Ink(!focus && P.Light, focus ? .24 : .15));
        var fill = portrait ? White(.86) : ThemeAccent(P.Light);
        if (w > 0) ds.FillRoundedRectangle(x, y - h / 2, w, h, h / 2, h / 2, fill);
        if (!portrait && rect.W() > 0 && (focus || hover || active))
        {
            float half = Min(focus ? 10f * l.Scale : 5f, rect.W() / 2);
            float center = x + Clamp(w, half, rect.W() - half);
            if (focus)
            {
                float radius = 6 * l.Scale;
                ds.FillRoundedRectangle(Box(center, y + 1, half * 2, radius * 2 + 1), radius, radius, Black(.2));
                ds.FillRoundedRectangle(Box(center, y, half * 2, radius * 2), radius, radius, White());
            }
            else ds.FillCircle(center, y, half, fill);
        }
    }
}
