// SPDX-License-Identifier: GPL-3.0-only
using System.Numerics;
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Effects;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

/// <summary>Two native backdrops sharing the same crop, transition and readability mask.</summary>
internal sealed class FocusBackdrop(CanvasDevice device) : IDisposable
{
    private PixelShaderEffect? shader = Materials.Load("Fluid");
    private CanvasRenderTarget? current, previous;
    private ArtworkMesh? mesh;
    private CanvasBitmap? painted;
    private string? track;
    private bool flowing;
    private int blur;
    private double changedAt = -2, phase;
    private double brightness = .12, previousBrightness = .12, artworkBrightness = .12;
    private float energy, mean, kick, velocity;
    public bool Animating { get; private set; }
    public bool LightControls { get; private set; }

    private static float Scale(double width, double height) => (float)Math.Min(.5, Math.Sqrt(512000 / (width * height)));

    private void Classic(CanvasRenderTarget output, CanvasBitmap image, Rect window, int radius)
    {
        // Match ClassicBackdrop and FocusCanvasBackdrop: add 100 DIPs of
        // overscan on each edge and clamp the filter, then crop the centre.
        var width = window.Width + 200;
        var height = window.Height + 200;
        float scale = Scale(width, height);
        using var input = new CanvasRenderTarget(device, (float)(width * scale), (float)(height * scale), 96);
        using (var draw = input.CreateDrawingSession())
        {
            draw.Clear(Black());
            draw.Cover(image, input.Bounds);
        }
        using var edge = new BorderEffect { Source = input, ExtendX = CanvasEdgeBehavior.Clamp, ExtendY = CanvasEdgeBehavior.Clamp };
        using var soft = new GaussianBlurEffect { Source = edge, BlurAmount = radius * scale, Optimization = EffectOptimization.Quality };
        using var color = new SaturationEffect { Source = soft, Saturation = 1.5f };
        using var target = output.CreateDrawingSession();
        target.Clear(Black());
        target.DrawImage(color, output.Bounds, Box(input.Bounds.MidX(), input.Bounds.MidY(),
            window.Width * scale, window.Height * scale));
        target.FillRectangle(output.Bounds, Black(.45));
    }

    private void Flow(CanvasRenderTarget output, CanvasBitmap image, string key, bool play, bool reduced, float dt, float level)
    {
        mesh ??= new ArtworkMesh(device, image, key);
        // Separate the player's running level from short attacks. Apply the
        // pulse through a damped spring; pausing freezes the orbital phase.
        if (play && !reduced)
        {
            phase = (phase + dt * .2) % Math.Tau;
            mean += (level - mean) * (1 - MathF.Exp(-dt / 1.2f));
        }
        var pulse = play && !reduced ? Math.Clamp((level - mean) / Math.Max(.15f, 1 - mean), 0, 1) : 0;
        float step = Math.Min(dt, .0333f);
        velocity += (125 * (pulse - kick) - 18 * velocity) * step;
        kick += velocity * step;
        var goal = play && !reduced ? Math.Clamp(.18f * mean + .5f * kick, 0, .8f) : 0;
        energy += (goal - energy) * (1 - MathF.Exp(-dt * 6));
        if (reduced || !play && energy < .002f) energy = kick = velocity = 0;
        Animating |= play && !reduced || energy > 0;
        var angle = (float)phase + .2f * energy;
        var fx = shader!;
        fx.Source1 = mesh.Palette; fx.Source2 = mesh.Coordinates;
        fx.Source1Mapping = fx.Source2Mapping = SamplerCoordinateMapping.Unknown;
        fx.Properties["Size"] = new Vector2(output.Bounds.W(), output.Bounds.H());
        fx.Properties["Rotation"] = new Vector2(MathF.Cos(angle), MathF.Sin(angle));
        fx.Properties["Energy"] = energy;
        using var draw = output.CreateDrawingSession();
        draw.Clear(Black());
        draw.DrawImage(fx, Vector2.Zero, output.Bounds);
    }

    private float Blend(double now) => Phase(now - changedAt);
    private void Transition(double now)
    {
        if (current == null) return;
        if (previous != null && Blend(now) < 1)
        {
            // A third choice while still fading starts at the actual visible
            // mixture, rather than jumping back to the second cover.
            using var snapshot = previous.CreateDrawingSession();
            snapshot.DrawImage(current, previous.Bounds, current.Bounds, Blend(now));
        }
        else
        {
            previous?.Dispose(); previous = current; current = null;
        }
        changedAt = now;
    }
    public void Draw(CanvasDrawingSession ds, Rect bounds, string key, CanvasBitmap? image, double luminance, Preferences prefs,
        double now, float dt, bool playing, bool reduced, float level, float transition)
    {
        Animating = false;
        if (prefs.BackdropOpacity <= 0) { LightControls = false; ds.FillRectangle(bounds, Black()); return; }
        bool useMesh = prefs.Flow && shader != null;
        float scale = Scale(bounds.Width, bounds.Height);
        int w = Math.Max(1, (int)(bounds.Width * scale)), h = Math.Max(1, (int)(bounds.Height * scale));
        if (image != null)
        {
            bool newTrack = track != key;
            bool sourceChanged = painted != image || newTrack || flowing != useMesh;
            bool resized = current == null || current.SizeInPixels.Width != w || current.SizeInPixels.Height != h;
            if (newTrack && !reduced)
            {
                previousBrightness = brightness;
                Transition(now);
            }
            artworkBrightness = luminance;
            if (sourceChanged)
            {
                mesh?.Dispose(); mesh = null;
                if (newTrack) energy = mean = kick = velocity = 0;
            }
            if (resized) { current?.Dispose(); current = null; }
            bool needsPaint = current == null || sourceChanged || !useMesh && blur != prefs.Blur;
            current ??= new CanvasRenderTarget(device, w, h, 96);
            if (useMesh && (needsPaint || !reduced && (playing || energy > 0) || reduced && energy > 0))
            {
                try { Flow(current, image, key, playing, reduced, dt, level); }
                catch (Exception ex)
                {
                    Paths.Log("flow", ex);
                    shader?.Dispose(); shader = null; mesh?.Dispose(); mesh = null;
                    useMesh = false; needsPaint = true;
                }
            }
            if (!useMesh && needsPaint) Classic(current, image, bounds, prefs.Blur);
            track = key; painted = image; flowing = useMesh; blur = prefs.Blur;
        }
        float mix = reduced ? 1 : Blend(now);
        if (previous != null && mix >= 1) { previous.Dispose(); previous = null; }
        // Follow the actual artwork blend, including the 45% black layer
        // painted by Classic when flow is off or the shader is unavailable.
        brightness = previous != null ? Lerp(previousBrightness, artworkBrightness, mix) : artworkBrightness;
        LightControls = brightness * prefs.BackdropOpacity * (flowing ? 1 : .55) >= .5;
        ds.FillRectangle(bounds, Black());
        if (current == null) return;
        using (var alpha = prefs.BackdropOpacity < 1 ? ds.CreateLayer((float)prefs.BackdropOpacity) : null)
        {
            if (previous != null)
            {
                ds.DrawImage(previous, bounds, previous.Bounds);
                Animating = true;
            }
            ds.DrawImage(current, bounds, current.Bounds, previous != null ? mix : 1);
        }
        // 30% black at the top, clear at mid-height, 50% at the bottom.
        using var shade = new CanvasLinearGradientBrush(ds, [
            new CanvasGradientStop{Position=0,Color=Black(.30*transition)},
            new CanvasGradientStop{Position=.5f,Color=Black(0)},
            new CanvasGradientStop{Position=1,Color=Black(.50*transition)}
        ])
        { StartPoint = new(0, bounds.Y()), EndPoint = new(0, bounds.Bottom.F()) };
        ds.FillRectangle(bounds, shade);
    }
    public void Dispose()
    {
        shader?.Dispose(); mesh?.Dispose();
        current?.Dispose(); previous?.Dispose();
    }
}
