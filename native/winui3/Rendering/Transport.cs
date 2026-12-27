// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal sealed partial class Scene
{
    public bool VolumePopup { get; private set; }
    private double volumeStart;
    public void RevealVolume(double time)
    {
        if (!VolumePopup) volumeStart = time;
        VolumePopup = true;
    }
    public void HideVolume() => VolumePopup = false;
    // Measure from the input event, including when the two events fall
    // between draws. A reversal starts at the current thickness.
    private readonly record struct SliderPress(double Start, double Release, float From)
    {
        private const double Duration = .16;
        public bool Down => double.IsPositiveInfinity(Release);
        public bool Moving(double time) => time < (Down ? Start : Release) + Duration;
        private static float Curve(double elapsed) => Ease(elapsed / Duration, .25, .25, .1);
        public float At(double time)
        {
            float growth = Curve(Min(time, Release) - Start);
            float height = From + (1 - From) * growth;
            return time <= Release ? height : height * (1 - Curve(time - Release));
        }
        public SliderPress Press(double time) => new(time, double.PositiveInfinity, At(time));
        // Give even a short tap a visible rise. Only the drawing is delayed.
        public SliderPress Lift(double time) => Down ? this with { Release = Max(time, Start + .07) } : this;
    }
    private SliderPress seekPress, volumePress;
    public bool EditingVolume => volumePress.Down;
    public double? Preview { get; private set; }
    public void BeginSlider(bool volume, double time)
    {
        if (volume) volumePress = volumePress.Press(time);
        else seekPress = seekPress.Press(time);
    }
    public void PreviewSeek(Point p) => Preview = FractionAt(p, SeekTrack) * player.Duration;
    public void EndSlider(double time)
    {
        volumePress = volumePress.Lift(time);
        seekPress = seekPress.Lift(time);
        Preview = null;
    }
    private float VolumeProgress => Reduced ? 1 : Ease((now - volumeStart) / .18, .2, .2, .8);
    public Rect VolumeRect => new(l.Bar.Right - 82, l.Bar.Top - 157 + 6 * (1 - VolumeProgress), 44, 149);
    public Rect VolumeTrack => Focus.Open ? l.Portrait
        ? new(l.Footer.X + 52, l.Footer.Bottom - 44, l.Footer.Width - 140, 44)
        : Box(l.Footer.X + 300 * l.Scale, l.Footer.Y + 64 * l.Scale, 68 * l.Scale, 20 * l.Scale)
        : new(VolumeRect.X + 10, VolumeRect.Y + 31, 24, 108);
    public double VolumeAt(Point p) => Focus.Open ? (l.Portrait
        ? Round(FractionAt(p, VolumeTrack), 2, MidpointRounding.AwayFromZero)
        : FractionAt(p, VolumeTrack))
        : Clamp((VolumeTrack.Bottom - p.Y) / VolumeTrack.Height, 0, 1);
    private void DrawVolume(CanvasDrawingSession ds, CanvasRenderTarget output)
    {
        float progress = VolumeProgress;
        NeedsFrame |= progress < 1;
        using var fade = ds.CreateLayer(progress);
        var panel = VolumeRect;
        var track = VolumeTrack;
        fx.Glass(ds, output, panel, 22, Material.Volume, P.Light);
        double fraction = P.Muted ? 0 : Clamp(P.Volume, 0, 1);
        ds.Label($"{Round(fraction * 100)}%", new(panel.X, panel.Y + 10, panel.Width, 16),
            11, Ink(P.Light, .60), 600, CanvasHorizontalAlignment.Center);
        using var pill = CanvasGeometry.CreateRoundedRectangle(ds, track, 12, 12);
        using var clip = ds.CreateLayer(1, pill);
        ds.FillRectangle(track, Ink(P.Light, .13));
        double height = track.Height * fraction;
        if (height > 0) ds.FillRectangle(new Rect(track.X, track.Bottom - height, track.Width, height), Ink(P.Light, .89));
    }
    public Rect SeekTrack
    {
        get
        {
            if (Focus.Open) return l.Portrait ? new(l.Footer.X, l.Footer.Y, l.Footer.Width, 44)
                : Box(l.Footer.MidX(), l.Footer.Y + 22 * l.Scale, 238 * l.Scale, 18 * l.Scale);
            return l.Width < 560 ? default : new(l.Bar.X + 338, l.Bar.MidY() - 12, Max(22, l.Bar.Width - (l.Width >= 680 ? 460 : 394)), 24);
        }
    }
    public bool SeekHit(Point p) => Track != null && player.Duration > 0 && ControlOpacity > .12f && SeekTrack.Width > 0 && SeekTrack.Contains(p);
    public bool VolumeHit(Point p) => Track != null && (Focus.Open ? ControlOpacity > .12f : VolumePopup) &&
        (Focus.Open && l.Portrait ? VolumeTrack : VolumeTrack.Inset(-5)).Contains(p);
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
            double y = l.Footer.Y + 114;
            double step = (l.Footer.Width + 58) / 4;
            yield return ("previous", Box(l.Footer.MidX() - step, y, 44, 44));
            yield return ("play", Box(l.Footer.MidX(), y, 58, 58));
            yield return ("next", Box(l.Footer.MidX() + step, y, 44, 44));
            yield return ("mute", Box(l.Footer.X + 22, l.Footer.Bottom - 22, 44, 44));
            yield return ("mode", Box(l.Footer.Right - 22, l.Footer.Bottom - 22, 44, 44));
        }
        else
        {
            Rect At(int x, int side) => Box(l.Footer.X + x * l.Scale, l.Footer.Y + 64 * l.Scale, side * l.Scale, (side == 44 ? 44 : 36) * l.Scale);
            yield return ("mode", At(32, 32));
            yield return ("previous", At(90, 36));
            yield return ("play", At(138, 44));
            yield return ("next", At(186, 36));
            yield return ("mute", At(240, 32));
        }
    }
    private void DrawBar(CanvasDrawingSession ds)
    {
        ds.Cover(art.Get(Track), l.Source, 12);
        float w = l.Width < 560 ? Max(22, l.Bar.W() - 200) : 116;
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
    // The native Button retains its full hit area. One press amount drives
    // both opacity and scale, including an interrupted spring on a second tap.
    private readonly record struct IconMotion(double Start, double Release, float From)
    {
        public bool Held => double.IsPositiveInfinity(Release);
        public bool Moving(double time) => Held ? time < Start + .1 : time < Release + .42;
        public IconMotion Lift(double time) => this with { Release = Max(time, Start + .065) };
        public float Amount(double time)
        {
            float t = Ease((Min(time, Release) - Start) / .1, 0, .58);
            float pressed = (float)Lerp(From, 1, t);
            if (time <= Release) return pressed;
            // SwiftUI's 0.42 s spring, with 0.42 bounce and zero initial velocity.
            const double damping = 1 - .42;
            double phase = (time - Release) * 2 * PI / .42;
            double frequency = Sqrt(1 - damping * damping);
            double spring = Exp(-damping * phase) * (Cos(frequency * phase) + damping / frequency * Sin(frequency * phase));
            return (float)(pressed * spring);
        }
    }
    private readonly Dictionary<string, IconMotion> iconMotion = [];
    public void AnimateIcon(string key, bool? pressed, double time)
    {
        bool exists = iconMotion.TryGetValue(key, out var motion);
        if (Reduced)
        {
            if (pressed == true) iconMotion[key] = new(time, double.PositiveInfinity, 1);
            if (pressed == false) iconMotion.Remove(key);
            return;
        }
        if (pressed == false)
        {
            if (exists && motion.Held) iconMotion[key] = motion.Lift(time);
            return;
        }
        // Keyboard commands and automation can activate without IsPressed.
        // A native click already accompanied by a release needs no second pulse.
        if (pressed == null && exists && (motion.Held || time - motion.Release < .04)) return;
        var start = new IconMotion(time, double.PositiveInfinity, exists ? motion.Amount(time) : 0);
        iconMotion[key] = pressed == true ? start : start.Lift(time);
    }
    private float IconPress(string key)
    {
        if (!iconMotion.TryGetValue(key, out var motion)) return 0;
        if (Reduced) return motion.Held ? 1 : 0;
        if (motion.Moving(now)) NeedsFrame = true;
        else if (!motion.Held) { iconMotion.Remove(key); return 0; }
        return motion.Amount(now);
    }
    private const float PortraitSpeakerSize = 18.5f;
    private void DrawFocusControls(CanvasDrawingSession ds)
    {
        DrawSeek(ds);
        DrawButtons(ds);
        DrawVolumeSlider(ds);
    }
    private void DrawVolumeSlider(CanvasDrawingSession ds)
    {
        Slider(ds, VolumeTrack, P.Muted ? 0 : P.Volume, true, l.Portrait, true);
        if (l.Portrait)
            symbols.Draw(ds, Symbols.VolumeUp, new(VolumeTrack.Right + 8, VolumeTrack.Top, 28, 44),
                PortraitSpeakerSize, White(.93));
    }
    private readonly record struct ButtonStyle(string Glyph, float Size, Windows.UI.Color Color);
    private ButtonStyle StyleForButton(string key)
    {
        bool light = LightControls;
        bool big = Focus.Open && l.Portrait;
        bool lens = Focus.Open && !big;
        var color = !big && key == "mode" ? P.Mode == PlaybackMode.Order ?
            Ink(light, .64) : Blue : Ink(light, .93);
        string glyph = key switch
        {
            "mode" => P.Mode switch
            {
                PlaybackMode.Random => Symbols.Shuffle,
                PlaybackMode.Repeat => Symbols.RepeatOne,
                _ => Symbols.Repeat
            },
            "mute" => P.Muted || P.Volume <= 0 ? Symbols.Muted : big ? Symbols.VolumeDown : Symbols.VolumeUp,
            "previous" => big ? Symbols.Rewind : Symbols.Previous,
            "next" => big ? Symbols.Forward : Symbols.Next,
            _ => player.ShowLoading ? Symbols.Working : player.Playing || player.Pending ? Symbols.Pause : Symbols.Play
        };
        float size = key switch
        {
            "mode" => big ? 17 : lens ? 18 * l.Scale : 15,
            "mute" => big ? PortraitSpeakerSize : lens ? 19 * l.Scale : 17,
            "play" => big ? 47 : lens ? 20 * l.Scale : 16,
            _ => big ? 34 : lens ? 16 * l.Scale : 15
        };
        if (glyph == Symbols.Working) size *= 1.15f;
        return new(glyph, size, color);
    }

    private void DrawButtons(CanvasDrawingSession ds)
    {
        foreach (var (key, r) in Buttons())
        {
            float x = r.MidX(), y = r.MidY();
            var (glyph, size, color) = StyleForButton(key);
            if (Focus.Open && l.Portrait)
            {
                float press = IconPress(key);
                if (!Reduced) size *= 1 - .07f * press;
                color = Ink(LightControls, .93 * (1 - .28 * Max(0, press)));
            }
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
        DrawTimes(ds, r, duration, time);
    }
    private void DrawTimes(CanvasDrawingSession ds, Rect r, double duration, double time)
    {
        RenderStats.Current?.Labels();
        bool under = Focus.Open && l.Portrait;
        if (Focus.Open && !under)
        {
            float scale = l.Scale;
            var ink = Ink(LightControls, .7);
            ds.Label(Clock(time), Box(r.Left - 24 * scale, r.MidY(), 40 * scale, 14 * scale),
                10 * scale, ink, 500, CanvasHorizontalAlignment.Center);
            ds.Label(Clock(duration), Box(r.Right + 24 * scale, r.MidY(), 40 * scale, 14 * scale),
                10 * scale, ink, 500, CanvasHorizontalAlignment.Center);
            return;
        }
        float font = under ? 12 : 10.5f;
        var color = Ink(LightControls, under ? .65 : .64);
        const double pad = 7;
        ds.Label(Clock(time), under ? new Rect(r.X, r.Bottom, 50, 18) : new Rect(r.Left - pad - 36, r.MidY() - 10, 36, 20),
            font, color, under ? 600 : 500, under ? CanvasHorizontalAlignment.Left : CanvasHorizontalAlignment.Right);
        ds.Label(under ? "−" + Clock(Max(0, duration - time)) : Clock(duration), under ? new Rect(r.Right - 50, r.Bottom, 50, 18) : new Rect(r.Right + pad, r.MidY() - 10, 36, 20),
            font, color, under ? 600 : 500, under ? CanvasHorizontalAlignment.Right : CanvasHorizontalAlignment.Left);
    }
    private SliderStyle SliderAppearance(Rect rect, bool focus, bool portrait, bool volume)
    {
        var press = volume ? volumePress : seekPress;
        bool active = press.Down;
        bool hover = rect.Contains(Pointer);
        bool animating = portrait && !Reduced && press.Moving(now);
        NeedsFrame |= animating;
        float amount = animating ? press.At(now) : active ? 1 : 0;
        float h = portrait ? 5 + 5 * amount : focus && (active || hover) ? 6 : 4;
        return new(h, portrait ? White(.86 + .14 * amount) : Blue,
            portrait ? 0 : Min(focus ? 9f * l.Scale : 9f, rect.W() / 2), (active ? 7.5f : 6.5f) * (focus ? l.Scale : 1));
    }
    private void SliderBase(CanvasDrawingSession ds, Rect rect, float h, bool focus)
    {
        ds.FillRoundedRectangle(rect.X(), rect.MidY() - h / 2, rect.W(), h, h / 2, h / 2, Ink(LightControls, focus ? .24 : .18));
    }
    private void Slider(CanvasDrawingSession ds, Rect rect, double progress, bool focus, bool portrait, bool volume)
    {
        var (h, fill, half, radius) = SliderAppearance(rect, focus, portrait, volume);
        float x = rect.X(), y = rect.MidY();
        float w = rect.W() * (float)Clamp(progress, 0, 1);
        SliderBase(ds, rect, h, focus);
        if (w > 0) ds.FillRoundedRectangle(x, y - h / 2, w, h, h / 2, h / 2, fill);
        if (!portrait && rect.W() > 0)
        {
            float center = x + Clamp(w, half, rect.W() - half);
            var thumb = Box(center, y, half * 2, radius * 2);
            ds.Shadow(thumb, radius, 3, 1, .16f);
            ds.FillRoundedRectangle(thumb, radius, radius, White());
        }
    }
}
