// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Graphics.Canvas;
using Windows.Graphics.Imaging;
using Windows.Graphics.DirectX;

namespace LyricsAdapter.WinUI.Rendering;

// Decode at the size requested by the surface. Never retain an entire library
// worth of full resolution covers. All cache ownership stays on the UI thread.
internal sealed class Artwork(CanvasDevice device, Action invalidate) : IDisposable
{
    private readonly record struct Decoded(CanvasBitmap Image, long Age, CollectionTint? Tint, double Brightness);
    private readonly Dictionary<(string, int), Decoded> cache = [];
    private readonly HashSet<(string, int)> pending = [], failed = [];
    private readonly SemaphoreSlim readers = new(4);
    private readonly CancellationTokenSource lifetime = new();
    private bool disposed;
    private long age;
    public static string Asset(string name) => Path.Combine(AppContext.BaseDirectory, "Assets", name);
    public static readonly string Icon = Asset("icon.ico");
    public CollectionTint? Tint(Song song) => song.Cover is { Length: > 0 } file &&
        cache.TryGetValue((file, 128), out var entry) ? entry.Tint : null;
    public double Brightness(Song song)
    {
        if (song.Cover is { Length: > 0 } file)
        {
            if (cache.TryGetValue((file, 320), out var image)) return image.Brightness;
            if (cache.TryGetValue((file, 128), out var thumb)) return thumb.Brightness;
        }
        return .12;
    }
    // Match CoverTint's neutral-inclusive mean on the decoder thread, before
    // the premultiplied BGRA pixels move to the GPU.
    private static double MeanBrightness(byte[] pixels)
    {
        double total = 0;
        int count = 0;
        for (int i = 0; i < pixels.Length; i += 4)
        {
            byte alpha = pixels[i + 3];
            if (alpha < 128) continue;
            total += (.1424 * (pixels[i] + pixels[i + 2]) + .7152 * pixels[i + 1]) / alpha;
            count++;
        }
        return count > 0 ? total / count : .12;
    }
    // Hold the painted background until the actual next cover is ready.
    // A temporary icon during decoding would cause two consecutive fades.
    public CanvasBitmap? Backdrop(Song song)
    {
        if (song.Cover is not { Length: > 0 } file || failed.Contains((file, 320))) return Get(null);
        return FileImage(file, 320, song.Remote?.Art);
    }
    public CanvasBitmap? Get(Song? song, int edge = 320)
    {
        var src = song?.Cover;
        if (string.IsNullOrEmpty(src)) return FileImage(Asset("default.webp"), 320) ?? FileImage(Icon, 320);
        var image = FileImage(src, edge, song?.Remote?.Art);
        if (image != null) return image;
        // Keep the previous poster visible while its new resolution decodes.
        if (edge is 512 or 896 && cache.TryGetValue((src, edge == 512 ? 896 : 512), out var poster))
            return poster.Image;
        return (edge > 320 ? FileImage(src, 320, song?.Remote?.Art) : null) ?? FileImage(Asset("default.webp"), 320);
    }
    public CanvasBitmap? FileImage(string file, int edge, string? url = null)
    {
        var key = (file, edge);
        if (cache.TryGetValue(key, out var val))
        {
            cache[key] = val with { Age = ++age };
            return val.Image;
        }
        if (!disposed && !failed.Contains(key) && pending.Count < 72 && pending.Add(key)) Decode(file, edge, url);
        return null;
    }
    private async void Decode(string file, int edge, string? url)
    {
        var key = (file, edge);
        await readers.WaitAsync();
        try
        {
            if (disposed) return;
            if (url != null && !File.Exists(file)) await OnlineProvider.CacheArtwork(url, file, lifetime.Token);
            if (disposed) return;
            var data = await Task.Run(async () =>
            {
                using var stream = File.OpenRead(file);
                using var input = stream.AsRandomAccessStream();
                var decoder = await BitmapDecoder.CreateAsync(input);
                // The bundled Windows icon already contains a 256px PNG as its last frame.
                IBitmapFrame frame = file == Icon && decoder.FrameCount > 1
                    ? await decoder.GetFrameAsync(decoder.FrameCount - 1) : decoder;
                if ((long)frame.PixelWidth * frame.PixelHeight > 100_000_000) throw new InvalidDataException("Cover dimensions");
                double scale = Math.Min(1d, edge / (double)Math.Max(frame.PixelWidth, frame.PixelHeight));
                uint w = Math.Max(1, (uint)(frame.PixelWidth * scale)), h = Math.Max(1, (uint)(frame.PixelHeight * scale));
                var pixels = await frame.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied,
                    new BitmapTransform { ScaledWidth = w, ScaledHeight = h, InterpolationMode = BitmapInterpolationMode.Fant },
                    ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.ColorManageToSRgb);
                var bytes = pixels.DetachPixelData();
                CollectionTint? tint = edge == 128 ? CollectionTint.Sample(bytes, (int)w, (int)h) : null;
                double brightness = edge is 128 or 320 ? MeanBrightness(bytes) : .12;
                return (w, h, bytes, tint, brightness);
            });
            if (disposed) return;
            var bitmap = CanvasBitmap.CreateFromBytes(device, data.bytes, (int)data.w, (int)data.h, DirectXPixelFormat.B8G8R8A8UIntNormalized);
            cache[key] = new(bitmap, ++age, data.tint, data.brightness);
            if (cache.Count > 100)
            {
                var oldest = cache.MinBy(x => x.Value.Age);
                cache.Remove(oldest.Key);
                oldest.Value.Image.Dispose();
            }
        }
        catch (OperationCanceledException) when (disposed) { }
        catch (Exception ex)
        {
            failed.Add(key);
            Paths.Log("artwork", ex);
        }
        finally
        {
            readers.Release();
            pending.Remove(key);
            if (!disposed) invalidate();
        }
    }
    public void Dispose()
    {
        disposed = true;
        lifetime.Cancel(); lifetime.Dispose();
        foreach (var x in cache.Values) x.Image.Dispose();
        cache.Clear();
    }
}
