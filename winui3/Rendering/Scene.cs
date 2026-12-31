// SPDX-License-Identifier: GPL-3.0-only
using System.Numerics;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Windows.Foundation;
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal enum SheetKind { Default, Palette, Settings }

internal sealed partial class Scene : IDisposable
{
    private readonly Library library;
    private readonly Player player;
    private readonly Materials fx;
    private readonly FocusBackdrop backdrop;
    private readonly SymbolOutlines symbols;
    private readonly Artwork art;
    private readonly LyricStage lyrics = new();
    private readonly CanvasDevice device;
    private CanvasRenderTarget? scene, composed;
    private Vector2 resizeExtent, renderSize;
    private CanvasRenderTarget CompositeTarget => composed ??= new(device, renderSize.X, renderSize.Y, scene!.Dpi);
    private CanvasTextLayout? focusTitle, focusArtist;
    private (string Title, string Artist, float Size, float Width, bool Portrait, float Dpi) metadataKey;
    private Preferences P => library.Options;
    private Song? Track => library.Current;
    private Layout l;
    private double now, previous, boot = -1;
    private float dt, zoom, controls;
    private double zoomAt;
    private bool zoomIn;
    private int lyricAdvance;
    private bool disposed;
    private Rect cover;
    // Keep the last painted pose across canvas recreations and mid-flight reversals.
    private (Rect From, float Corner, double Start)? coverMove;
    private float coverCorner;
    private const double CoverDuration = .38;
    public readonly FocusMotion Focus = new();
    public bool Reduced, Opaque, Dragging;
    public Point Pointer = new(-100, -100), PanelPointer = new(-100, -100);
    public Rect Panel;
    private Rect navigation, previousTab, nextTab;
    private double tabStart;
    private Rect ActiveTab(double time)
    {
        if (Reduced || time >= tabStart + .22) return nextTab;
        float t = Ease((time - tabStart) / .22, .2, .24, .72);
        var box = Mix(previousTab, nextTab, t);
        // Stretch in the direction of travel, settling back into the button.
        double extra = Min(12, Abs(previousTab.X - nextTab.X) * .13) * 4 * t * (1 - t);
        return new(box.X - extra / 2, box.Y, box.Width + extra, box.Height);
    }
    public void SetNavigation(Rect bar, Rect selected, double time, bool animate = false)
    {
        bool slide = animate && !Reduced && navigation == bar && nextTab.Width > 0;
        previousTab = slide ? ActiveTab(time) : selected;
        tabStart = slide ? time : time - 1;
        nextTab = selected;
        navigation = bar;
    }
    public float PanelScale = 1;
    public float PanelRadius => Switching ? 32 : 22;
    public bool Switching;
    public float PanelOpacity = 1;
    public SheetKind Sheet;
    public string Status = "";
    public double StatusUntil, ControlsUntil;
    public bool NeedsFrame { get; private set; }
    public bool Due(double time) =>
        (now < StatusUntil && time >= StatusUntil) ||
        (Focus.Open && (now < ControlsUntil && time >= ControlsUntil || lyrics.AutoFollowDue(time)));
    public bool Ready => boot >= 0 && now - boot > .35;
    public bool IsBar(Point point) => Focus.Open ? ControlOpacity > .05 && l.Footer.Contains(point) : Track != null && l.Bar.Contains(point);
    public bool OnArt(Point point) => Track != null && (Focus.Open ? cover.Contains(point) : new Rect(l.Bar.X, l.Bar.Y, l.Width < 560 ? l.Bar.Width - 120 : 184, l.Bar.Height).Contains(point));
    // The dormant portrait controls own a wake-only target. Once the
    // transport appears, shield the entire masked width, even between buttons.
    public bool InLyricShield(Point p)
    {
        if (!Focus.Open) return false;
        if (!l.Portrait) return IsBar(p);
        return l.Footer.Contains(p) || (controls > 0 || ControlsUntil > now || Dragging)
            && p.Y >= l.Footer.Y && l.Lyrics.Contains(p);
    }
    private bool LyricInput(Point p) => Focus.Open && (Focus.Glass || !Focus.Moving(now)) &&
        (coverMove == null || !cover.Contains(p)) &&
        l.Lyrics.Contains(p) && !InLyricShield(p) && lyrics.IsVisible(player.Captions);
    public void ScrollLyrics(Point origin, double amount, double time)
    {
        if (LyricInput(origin)) lyrics.Browse(amount, time);
    }
    public int? LyricAt(Point p, double time) => LyricInput(p) ? lyrics.Hit(p, time) : null;
    public void ResetLyrics() => lyrics.Synchronize();
    public void AnimateLyricSeek() => lyrics.AnimateSeek(player.SeekGeneration);
    public void SetResizeExtent(float width, float height)
    {
        resizeExtent = new(width, height);
        lyrics.ResizingWindow = resizeExtent != Vector2.Zero;
        if (!lyrics.ResizingWindow) wallResize = null;
    }
    public float ControlOpacity => Focus.Open
        ? controls * (Focus.Glass ? Phase(Focus.Fraction(now), l.Portrait ? .48 : .56, .92) : (float)Focus.Fraction(now))
        : 1 - Phase(Focus.Fraction(now), 0, .14);
    private bool LightControls => Focus.Open ? !l.Portrait && backdrop.LightControls : P.Light;
    public float StartupOpacity => boot < 0 ? 1 : Reduced ? 1 - Phase(now - boot, .35, .36) : 1 - Ease(Phase(now - boot, .417, .91), .4, .2);
    public Scene(CanvasDevice device, Library library, Player player, Action invalidate)
    {
        this.device = device; this.library = library; this.player = player;
        art = new(device, invalidate); fx = new(); backdrop = new(device); symbols = new(device);
    }

    public void Draw(CanvasDrawingSession ds, Layout layout, double time)
    {
        if (disposed || layout.Width < 250 || layout.Height < 280) return;
        if (boot < 0) boot = time;
        now = time; dt = (float)Clamp(time - previous, .001, .068); previous = time;
        if (!Focus.Open || Reduced || Track == null || Focus.Moving(now))
            coverMove = null;
        else if (scene != null && l.Portrait != layout.Portrait && cover.Width > 0)
            coverMove = (cover, coverCorner, now);
        else if (coverMove is { } move && now - move.Start >= CoverDuration)
            coverMove = null;
        // Keep the two backing textures across intermediate sizes. The canvas
        // clips to the live client area. Shrink back on the final draw.
        var size = Vector2.Max(resizeExtent, new Vector2(layout.Width, layout.Height));
        if (scene == null || layout != l || scene.Dpi != ds.Dpi)
        {
            if (scene != null && Focus.Moving(now)) Focus.Set(Focus.Open, now, Focus.Glass, true);
            if (l.Portrait != layout.Portrait) controls = 0;
            l = layout;
            flight = null;
        }
        if (scene == null || renderSize != size || scene.Dpi != ds.Dpi)
        {
            scene?.Dispose(); composed?.Dispose(); composed = null;
            renderSize = size;
            scene = new(device, size.X, size.Y, ds.Dpi);
        }
        Advance();
        double p = Track == null ? 0 : Focus.Fraction(now);
        if (p < 1)
        {
            using var baseLayer = scene.CreateDrawingSession();
            baseLayer.Clear(P.Light ? Rgb(255, 248, 252) : Rgb(21, 18, 29));
            DrawLibrary(baseLayer);
        }
        // A settled focus view needs an intermediate texture only when glass
        // controls sample it. Avoid two full-window passes on every lyric frame.
        bool direct = p >= 1 && Panel.Width <= 0 && (controls <= 0 || l.Portrait);
        // During a preset resize the bar samples the library texture directly.
        // Only overlays that sample the finished bar need a second full-size pass.
        bool directLibrary = lyrics.ResizingWindow && p <= 0 && !Focus.Open && Panel.Width <= 0 && !VolumePopup;
        if (direct)
        {
            ds.Clear(Black());
            DrawFocus(ds, p);
        }
        else
        {
            using var composite = directLibrary ? null : CompositeTarget.CreateDrawingSession();
            var draw = composite ?? ds;
            draw.Clear(Black());
            if (p < 1) draw.DrawImage(scene);
            if (Track != null)
            {
                if (p < 1 && (!Focus.Glass || p <= 0))
                {
                    fx.Glass(draw, scene, l.Bar, 22, Material.Bar, P.Light);
                    DrawBar(draw);
                }
                if (p > 0) DrawFocus(draw, p);
            }
            if (p <= 0 && wallResize == null) DrawLocate(draw, scene);
            if (Selecting && p <= 0) DrawSelection(draw, scene);
        }
        if (!direct && !directLibrary) ds.DrawImage(CompositeTarget);
        if (Track != null && Focus.Open && p > 0 && controls > 0)
        {
            float a = ControlOpacity;
            if (!l.Portrait) fx.Glass(ds, CompositeTarget, l.Footer, 24 * l.Scale, Material.Focus, LightControls, a);
            using var layer = ds.CreateLayer(a);
            DrawFocusControls(ds);
        }
        else if (VolumePopup && Track != null && p <= 0 && l.Width >= 680) DrawVolume(ds, CompositeTarget);
        else HideVolume();
        if (Panel.Width > 0)
        {
            ds.FillRectangle(l.Screen, Black(DimOpacity));
            DrawPanel(ds, CompositeTarget);
        }
        if (now < StatusUntil && Status.Length > 0) DrawStatus(ds);
        if (StartupOpacity > 0) Splash(ds);
    }
    private double DimOpacity => PanelOpacity *
        (Sheet switch { SheetKind.Settings => .18, SheetKind.Palette => .08, _ => Switching ? .26 : .19 });

    private Rect PlaceOnPanel(Rect local) => new(Panel.X + local.X * PanelScale, Panel.Y + local.Y * PanelScale,
        local.Width * PanelScale, local.Height * PanelScale);

    private void DrawPanel(CanvasDrawingSession ds, CanvasRenderTarget output)
    {
        NeedsFrame |= PanelOpacity < 1;
        if (!Reduced && host == null) fx.Pointer = PanelPointer;
        fx.Glass(ds, output, Panel, PanelRadius * PanelScale, Switching ? Material.Switcher : Material.Sheet, P.Light, PanelOpacity);
        if (Sheet == SheetKind.Settings && navigation.Width > 0)
        {
            // Keep the segmented lens locked to the moving XAML header.
            NeedsFrame |= !Reduced && now < tabStart + .22;
            fx.Glass(ds, output, PlaceOnPanel(navigation), 14 * PanelScale, Material.Navigation, P.Light,
                PanelOpacity, segment: PlaceOnPanel(ActiveTab(now)));
        }
    }

    private Rect StatusRect => Box(l.Width / 2, 65, Min(l.Width - 26, Max(210, Status.Length * 14 + 42)), 42);

    private void DrawStatus(CanvasDrawingSession ds)
    {
        var badge = StatusRect;
        using var outline = PanelShape(ds, badge, 19);
        ds.FillGeometry(outline, Rgb(30, 30, 35, .96));
        ds.Label(Status, badge.Inset(6), 13, White(), 550, CanvasHorizontalAlignment.Center);
    }

    private void Advance()
    {
        fx.Opaque = Opaque;
        fx.Pointer = Reduced ? new(-1, -1) : Pointer;
        if (!Focus.Open || !l.Portrait) iconMotion.Clear();
        bool show = Focus.Open && (ControlsUntil > now || Dragging);
        controls = Reduced ? (show ? 1 : 0) : Clamp(controls + (show ? 1 : -1) * dt * 6, 0, 1);
        float step = (float)Max(0, (now - zoomAt) / 6);
        zoom = Reduced ? 0 : Clamp(zoom + (zoomIn ? step : -step), 0, 1);
        zoomAt = now;
        zoomIn = player.Playing && !Reduced;
        NeedsFrame = Focus.Moving(now) || coverMove != null || StartupOpacity > 0 || controls is > 0 and < 1 || flight != null;
    }
    private void Splash(CanvasDrawingSession ds)
    {
        var t = now - boot;
        float size = Clamp(Min(l.Width, l.Height) * .12f, 88, 112);
        using (var layer = ds.CreateLayer(StartupOpacity))
        {
            using var g = Gradient(ds, l.Screen, Rgb(255, 197, 209), Rgb(124, 198, 252));
            ds.FillRectangle(l.Screen, g);
            if (art.FileImage(Artwork.Asset("wall-background.jpg"), 640) is { } bg) ds.Cover(bg, l.Screen);
        }
        float progress = Reduced ? 0 : Ease(Phase(t, .35, .91), .2, .3, .7);
        size *= 1 + .85f * progress;
        using var iconAlpha = ds.CreateLayer(1 - progress);
        var box = Box(l.Width / 2, l.Height / 2, size, size);
        ds.Shadow(box, size * .23f, 24, 18, .15f);
        ds.Cover(art.Get(null), box, size * .23f);
    }

    private void DrawFocus(CanvasDrawingSession ds, double p)
    {
        var song = Track!;
        var image = art.Get(song, 1024);
        bool glass = Focus.Glass;
        var aperture = glass ? Mix(l.Bar, l.Screen, Ease(p, .28, .42)) : l.Screen;
        float travel = glass ? Ease(p, .45, .32) : 1;
        float radius = glass ? 22 * (1 - Ease(Phase(p, .30, 1), .55, .35)) : 0;
        var matrix = ds.Transform;
        if (!glass) ds.Transform = Matrix3x2.CreateTranslation(0, l.Height * (1 - Ease(p, .4, .2)));
        if (glass && p < .94)
            fx.Glass(ds, scene!, aperture, radius, Material.Bar, P.Light, 1 - Phase(p, .90, .94),
                1 - Ease(Phase(p, .25, .90), .4, .6), Ease(Phase(p, 0, .9), .30, .45));
        float opacity = glass ? MathF.Pow(Phase(p, .14, .90), 2.2f) : .5f + .5f * Smooth((float)p);
        if (p >= 1)
            backdrop.Draw(ds, l.Screen, song.Id, art.Backdrop(song), art.Brightness(song), P, now, dt, player.Playing, Reduced,
                P.Flow && !Reduced ? player.Level(dt) : 0, 1);
        else if (opacity > 0)
        {
            using var shape = PanelShape(ds, aperture, radius);
            using var clip = ds.CreateLayer(opacity, shape);
            backdrop.Draw(ds, l.Screen, song.Id, art.Backdrop(song), art.Brightness(song), P, now, dt, player.Playing, Reduced,
                P.Flow && !Reduced ? player.Level(dt) : 0, opacity);
        }
        NeedsFrame |= backdrop.Animating || Abs(zoom - (player.Playing && !Reduced ? 1 : 0)) > .002;
        CheckLyricOffset(song);
        float lyricOpacity = glass ? Phase(p, l.Portrait ? .68 : .58, .92) : (float)p;
        // The landscape sleeve crosses the portrait lyric column on its way up.
        if (l.Portrait && coverMove is { } move)
            lyricOpacity *= Smooth(Phase((now - move.Start) / CoverDuration, .24, .72));
        lyrics.Draw(ds, l, player.Captions, P, player.CaptionMs, player.SeekGeneration, player.Playing, !player.Pending,
            Reduced, now, dt, lyricOpacity,
            controls, Focus.Open && !InLyricShield(Pointer) ? Pointer : new(-100, -100));
        NeedsFrame |= lyrics.Animating;
        PaintArtwork(ds, song, p, travel, glass);
        ds.Cover(image, cover, coverCorner, 1, 1 + .10f * Smooth(zoom));
        ds.Transform = matrix;
    }

    private void CheckLyricOffset(Song song)
    {
        if (lyricAdvance != song.AdvanceMs)
        {
            lyricAdvance = song.AdvanceMs;
            ResetLyrics();
        }
    }

    private float ArtworkCorner(float travel) => (float)Lerp(12, l.Portrait ? 12 : 16 * l.Scale, travel);

    private static CanvasTextLayout MetadataText(CanvasDrawingSession ds, string text, float size, int weight,
        CanvasHorizontalAlignment align, float width, int lines)
    {
        using var format = Format(size, weight, align, LyricFonts.Primary);
        format.WordWrapping = lines > 1 ? CanvasWordWrapping.Wrap : CanvasWordWrapping.NoWrap;
        format.VerticalAlignment = CanvasVerticalAlignment.Top;
        format.LineSpacingMode = CanvasLineSpacingMode.Uniform;
        format.LineSpacing = size * 1.3f;
        format.LineSpacingBaseline = size * 1.01f;
        var layout = new CanvasTextLayout(ds, text, format, width, lines * format.LineSpacing);
        LyricFonts.ApplyFallback(layout, text);
        if (text.Length > 0) layout.SetPairKerning(0, text.Length, true);
        return layout;
    }

    private void PaintArtwork(CanvasDrawingSession ds, Song song, double p, float travel, bool glass)
    {
        float labelWidth = l.MetadataWidth;
        var align = l.Portrait ? CanvasHorizontalAlignment.Left : CanvasHorizontalAlignment.Center;
        var key = (song.Title, song.Artist, l.Title, labelWidth, l.Portrait, ds.Dpi);
        if (focusTitle == null || focusArtist == null || metadataKey != key)
        {
            focusTitle?.Dispose();
            focusArtist?.Dispose();
            focusTitle = MetadataText(ds, song.Title, l.Title, 750, align, labelWidth, 2);
            // In portrait, allow one of the two labels to wrap beside the cover.
            int lines = l.Portrait && focusTitle.LineCount > 1 ? 1 : 2;
            focusArtist = MetadataText(ds, song.Artist, l.Artist, 600, align, labelWidth, lines);
            metadataKey = key;
        }
        var title = focusTitle;
        float titleHeight = Min(title.LayoutBounds.H(), (float)title.RequestedSize.Height);
        float artistH = song.Artist.Length == 0 ? 0 : Min(focusArtist.LayoutBounds.H(), (float)focusArtist.RequestedSize.Height);
        float albumH = song.Album.Length == 0 ? 0 : l.Portrait ? 17 : 24 * l.Scale;
        // Keep the extra space for single-line credits. Only tighten a
        // wrapped header if it would extend beyond the portrait sleeve.
        float gap = l.Portrait ? Clamp((88 - titleHeight - artistH - albumH) / 2, 1, 4) : 4;
        float artistY = titleHeight + (artistH == 0 ? 0 : l.Portrait ? gap : 8 * l.Scale);
        float albumY = artistY + artistH + (albumH > 0 ? gap : 0);
        float height = albumY + albumH;
        var target = l.Artwork(height, player.Captions.Lines.Length > 0 || player.CaptionsLoading);
        cover = Mix(l.Source, target, travel);
        coverCorner = ArtworkCorner(travel);
        float metadataOpacity = glass ? Phase(p, 0, .14) : (float)p;
        if (coverMove is { } move)
        {
            // The destination follows the live window as it continues resizing.
            float t = Ease((now - move.Start) / CoverDuration, .26, .28);
            cover = Mix(move.From, target, t);
            coverCorner = (float)Lerp(move.Corner, coverCorner, t);
            metadataOpacity *= Smooth(Phase(t, .54, 1));
        }
        using (var alpha = ds.CreateLayer(metadataOpacity))
        {
            double x = l.Portrait ? target.Right + 14 : target.MidX() - labelWidth / 2;
            double y = l.Portrait ? target.MidY() - height / 2 : target.Bottom + l.MetadataGap;
            float scale = (float)Lerp(12.5 / l.Title, 1, travel);
            var original = ds.Transform;
            float rest = 1 - travel;
            float indent = l.Portrait ? 0 : Max(0, (labelWidth - title.LayoutBounds.W()) / 2);
            double arc = l.Portrait ? 0 : (target.Width + labelWidth) * .7 * travel * rest * rest;
            float tx = (float)Lerp(l.Bar.X + 72 - indent * scale, x, travel) + (float)arc;
            float ty = (float)Lerp(l.Bar.MidY() - 21.5, y, travel);
            ds.Transform = Matrix3x2.CreateScale(scale) * Matrix3x2.CreateTranslation(tx, ty) * original;
            ds.DrawTextLayout(title, 0, 0, White(.97));
            if (song.Artist.Length > 0) ds.DrawTextLayout(focusArtist, 0, artistY, White(.80));
            if (albumH > 0) ds.Label(song.Album, new(0, albumY, labelWidth, albumH), l.Portrait ? 12 : 14 * l.Scale,
                White(.58 * Phase(p, .68, .93)), 500, align, LyricFonts.Primary);
            ds.Transform = original;
        }
        float shadowScale = Math.Clamp(cover.W() / 340, .42f, 1.35f);
        using var coverShape = PanelShape(ds, cover, coverCorner);
        ds.SoftShadow(coverShape, cover, 12 * shadowScale, 6 * shadowScale, (l.Portrait ? .16f : .21f) * travel);
    }

    public void Dispose()
    {
        disposed = true;
        ReleaseLayers();
        ClearMovingCaptions();
        lyrics.Dispose(); fx.Dispose(); backdrop.Dispose(); symbols.Dispose(); art.Dispose();
        focusTitle?.Dispose(); focusArtist?.Dispose(); composed?.Dispose(); scene?.Dispose();
    }
}
