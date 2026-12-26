// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Windows.Graphics.DirectX;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI.Rendering;

/// <summary>
/// A small, low-frequency colour field and a bicubic map of the surface
/// coordinates. Both are generated just once per artwork. The GPU animates
/// the field under that map, without recomputing the mesh on every frame.
/// </summary>
internal sealed class ArtworkMesh : IDisposable
{
    private const int PaletteSize = 32, MapSize = 128;
    public CanvasBitmap Palette { get; }
    public CanvasBitmap Coordinates { get; }

    public ArtworkMesh(CanvasDevice device, CanvasBitmap cover, string key)
    {
        using var sample = new CanvasRenderTarget(device, PaletteSize, PaletteSize, 96);
        using (var draw = sample.CreateDrawingSession())
        {
            draw.Clear(Black());
            draw.DrawImage(cover, sample.Bounds, cover.Bounds, 1, CanvasImageInterpolation.HighQualityCubic);
        }
        var colors = sample.GetPixelColors();
        var field = new Vector3[colors.Length];
        for (int i = 0; i < colors.Length; i++)
        {
            var c = colors[i];
            Vector3 rgb = new(c.R, c.G, c.B);
            // Match the Electron mesh's sRGB grading before low-pass filtering:
            // contrast .4, saturation 3, contrast 1.7, brightness .75.
            float luma = Vector3.Dot(rgb, new(.30f, .59f, .11f));
            var graded = .51f * (3 * rgb - new Vector3(2 * luma)) + new Vector3(30.72f);
            field[i] = Vector3.Clamp(graded, Vector3.Zero, new Vector3(255));
        }
        var scratch = new Vector3[colors.Length];
        for (int pass = 0; pass < 4; pass++)
        {
            BlurAndTranspose(field, scratch);
            BlurAndTranspose(scratch, field);
        }
        for (int i = 0; i < colors.Length; i++)
            colors[i] = Rgb((byte)MathF.Round(field[i].X), (byte)MathF.Round(field[i].Y), (byte)MathF.Round(field[i].Z));
        Palette = CanvasBitmap.CreateFromColors(device, colors, PaletteSize, PaletteSize, 96);
        Coordinates = MakeMap(device, key);
    }

    private static void BlurAndTranspose(Vector3[] input, Vector3[] output)
    {
        for (int y = 0; y < PaletteSize; y++)
            for (int x = 0; x < PaletteSize; x++)
            {
                var total = Vector3.Zero;
                for (int d = -2; d <= 2; d++) total += input[y * PaletteSize + Math.Clamp(x + d, 0, PaletteSize - 1)];
                output[x * PaletteSize + y] = total / 5;
            }
    }

    private static Vector2 Curve(Vector2 a, Vector2 b, Vector2 c, Vector2 d, float t)
    {
        // Hermite with centred tangents. Position and first derivative agree
        // along the seams of the adjacent patches.
        var tangentB = (c - a) * .5f;
        var tangentC = (d - b) * .5f;
        return b + t * (tangentB + t * (3 * (c - b) - 2 * tangentB - tangentC + t * (2 * (b - c) + tangentB + tangentC)));
    }
    private static CanvasBitmap MakeMap(CanvasDevice device, string key)
    {
        const int cells = 5;
        var seed = SHA256.HashData(Encoding.UTF8.GetBytes(key));
        var random = new Random(BitConverter.ToInt32(seed));
        var nodes = new Vector2[cells + 1, cells + 1];
        for (int y = 0; y <= cells; y++)
            for (int x = 0; x <= cells; x++)
            {
                float u = (float)x / cells, v = (float)y / cells;
                float angle = random.NextSingle() * MathF.Tau;
                var bend = new Vector2(MathF.Cos(angle), MathF.Sin(angle)) * (.075f + .11f * random.NextSingle());
                nodes[x, y] = new(x == 0 || x == cells ? 0 : bend.X, v is 0 or 1 ? 0 : bend.Y);
                nodes[x, y] += new Vector2(.04f * MathF.Sin(MathF.PI * u) * MathF.Cos(MathF.Tau * v),
                                       -.05f * MathF.Cos(MathF.Tau * u) * MathF.Sin(MathF.PI * v));
            }

        var data = new Half[MapSize * MapSize * 4];
        Span<Vector2> strip = stackalloc Vector2[cells + 1];
        for (int y = 0; y < MapSize; y++)
        {
            float v = (y + .5f) / MapSize;
            int row = (int)(v * cells);
            for (int i = 0; i <= cells; i++)
                strip[i] = Curve(nodes[i, Math.Max(0, row - 1)], nodes[i, row], nodes[i, row + 1],
                    nodes[i, Math.Min(cells, row + 2)], v * cells - row);
            for (int x = 0; x < MapSize; x++)
            {
                float u = (x + .5f) / MapSize;
                int col = (int)(u * cells);
                var uv = new Vector2(u, v) + Curve(strip[Math.Max(0, col - 1)], strip[col], strip[col + 1],
                    strip[Math.Min(cells, col + 2)], u * cells - col);
                int n = (y * MapSize + x) * 4;
                data[n] = (Half)uv.X; data[n + 1] = (Half)uv.Y; data[n + 3] = (Half)1;
            }
        }
        return CanvasBitmap.CreateFromBytes(device, MemoryMarshal.AsBytes(data.AsSpan()).ToArray(),
            MapSize, MapSize, DirectXPixelFormat.R16G16B16A16Float, 96);
    }
    public void Dispose() { Palette.Dispose(); Coordinates.Dispose(); }
}
