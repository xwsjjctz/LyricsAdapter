// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Effects;
using Microsoft.Graphics.Canvas.Text;
using System.Numerics;
using Windows.Foundation;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// DirectWrite has already applied fallback faces, text shaping, bidi ordering,
// kerning and wrapping. Collect that output once, keeping entire glyph clusters
// together. This renderer is used only for our plain, horizontal lyric layouts.
internal sealed partial class LyricGlyphs(float dpi) : ICanvasTextRenderer
{
    public float Dpi => dpi;
    public bool PixelSnappingDisabled => true;
    public Matrix3x2 Transform => Matrix3x2.Identity;
    public List<Ink> Pieces { get; } = [];
    public bool Unsupported { get; private set; }

    public void DrawGlyphRun(Vector2 point, CanvasFontFace fontFace, float fontSize, CanvasGlyph[] glyphs,
        bool isSideways, uint bidiLevel, object brush, CanvasTextMeasuringMode measuringMode,
        string localeName, string textString, int[] clusterMapIndices, uint characterIndex,
        CanvasGlyphOrientation glyphOrientation)
    {
        if (glyphs.Length == 0) return;
        if (glyphOrientation != CanvasGlyphOrientation.Upright || isSideways ||
            clusterMapIndices is not { Length: > 0 } || characterIndex > int.MaxValue)
        {
            Unsupported = true;
            return;
        }
        // Index by glyph, not UTF-16 offset. A combining sequence can have
        // several glyphs, while a ligature can have several text positions.
        int[] owners = new int[glyphs.Length];
        int[] ends = new int[glyphs.Length];
        Array.Fill(owners, -1);
        for (int i = clusterMapIndices.Length - 1; i >= 0; i--)
        {
            int g = clusterMapIndices[i];
            if ((uint)g >= glyphs.Length) { Unsupported = true; return; }
            if (owners[g] < 0) ends[g] = (int)characterIndex + i + 1;
            owners[g] = (int)characterIndex + i;
        }
        if (owners[0] < 0) { Unsupported = true; return; }
        float direction = (bidiLevel & 1) == 0 ? 1 : -1;
        for (int first = 0; first < glyphs.Length;)
        {
            int last = first + 1;
            float advance = glyphs[first].Advance;
            while (last < owners.Length && owners[last] < 0) advance += glyphs[last++].Advance;
            Pieces.Add(new Ink(owners[first], ends[first], point, fontFace, fontSize, glyphs[first..last],
                bidiLevel, measuringMode, advance));
            point.X += direction * advance;
            first = last;
        }
    }

    public void DrawInlineObject(Vector2 point, ICanvasTextInlineObject inlineObject, bool isSideways,
        bool isRightToLeft, object brush, CanvasGlyphOrientation glyphOrientation) => Unsupported = true;
    public void DrawUnderline(Vector2 point, float underlineWidth, float underlineThickness, float underlineOffset,
        float runHeight, CanvasTextDirection textDirection, object brush, CanvasTextMeasuringMode textMeasuringMode,
        string localeName, CanvasGlyphOrientation glyphOrientation) => Unsupported = true;
    public void DrawStrikethrough(Vector2 point, float strikethroughWidth, float strikethroughThickness,
        float strikethroughOffset, CanvasTextDirection textDirection, object brush, CanvasTextMeasuringMode textMeasuringMode,
        string localeName, CanvasGlyphOrientation glyphOrientation) => Unsupported = true;
}

internal sealed class Ink(int character, int end, Vector2 origin, CanvasFontFace face, float size,
    CanvasGlyph[] glyphs, uint bidi, CanvasTextMeasuringMode mode, float width) : IDisposable
{
    public int Character => character;
    public int End => end;
    public float Width => width;
    public float Path;
    public WordMotion Motion;
    private CanvasCommandList? silhouette;
    private GaussianBlurEffect? halo;
    private Rect glowBounds;

    public void Draw(CanvasDrawingSession ds, CanvasSolidColorBrush bright, CanvasSolidColorBrush dim,
        CanvasLinearGradientBrush sweep, float front, float feather, int time, bool backing, bool reduced)
    {
        float distance = front - Path;
        float sign = (bidi & 1) == 0 ? 1 : -1;
        ICanvasBrush brush;
        if (distance <= -feather * .5f) brush = dim;
        else if (distance >= width + feather * .5f) brush = bright;
        else
        {
            float center = origin.X + distance * sign;
            sweep.StartPoint = new(center - sign * feather * .5f, 0);
            sweep.EndPoint = new(center + sign * feather * .5f, 0);
            brush = sweep;
        }

        var pose = Motion.At(time, backing, reduced);
        var p = origin + new Vector2(size * pose.X, size * pose.Y);
        // Scaling around the ink center keeps the baseline stable. Draw the
        // glyphs directly, so italic overhangs and descenders are never clipped.
        if (pose.Scale != 1) p += new Vector2(sign * width * -.5f, size * .38f) * (pose.Scale - 1);
        if (pose.Glow > .002f)
        {
            // The mask also dims the glow ahead of the singing edge. Sample
            // its coverage rather than allocating a second per-frame mask.
            float cover = Phase(distance, -.5f * feather, width + .5f * feather);
            DrawGlow(ds, bright, p, pose with { Glow = pose.Glow * (.4f + .6f * cover) });
        }
        ds.DrawGlyphRun(p, face, size * pose.Scale, glyphs, false, bidi, brush, mode);
    }

    private void DrawGlow(CanvasDrawingSession ds, CanvasSolidColorBrush brush, Vector2 p, WordPose pose)
    {
        if (halo == null)
        {
            float sigma = Max(.5f, Motion.Bloom * .15f * size);
            silhouette = new(ds);
            using (var s = silhouette.CreateDrawingSession())
                s.DrawGlyphRun(Vector2.Zero, face, size, glyphs, false, bidi, brush, mode);
            glowBounds = silhouette.GetBounds(ds).Inset(-Ceiling(sigma * 3 + 1));
            halo = new() { Source = silhouette, BlurAmount = sigma, CacheOutput = true };
        }
        var transform = ds.Transform;
        ds.Transform = Matrix3x2.CreateScale(pose.Scale) * Matrix3x2.CreateTranslation(p) * transform;
        ds.DrawImage(halo, glowBounds.X(), glowBounds.Y(), glowBounds, pose.Glow);
        ds.Transform = transform;
    }

    public void Dispose()
    {
        halo?.Dispose();
        silhouette?.Dispose();
    }
}
