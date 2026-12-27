// SPDX-License-Identifier: GPL-3.0-only
using System.Net;
using System.Net.Http.Headers;
using System.Buffers.Binary;

namespace LyricsAdapter.Core;

// Media Foundation can seek to the tail immediately after sniffing a header.
// Validate every range before publishing it and keep only six hot blocks.
public sealed class MediaStream : Stream
{
    private const int Block = 256 * 1024;
    private readonly MediaRequest request;
    private readonly CancellationTokenSource owner;
    private readonly SemaphoreSlim readLock = new(1, 1);
    private readonly LinkedList<(long Start, byte[] Data)> cache = new();
    private readonly long size;
    private readonly string? etag;
    private long cursor;
    private bool disposed;
    private MediaStream(MediaRequest source, long length, string? etag, CancellationToken ct)
    {
        request = source; size = length; this.etag = etag;
        owner = CancellationTokenSource.CreateLinkedTokenSource(ct);
    }
    public static async Task<(Stream Data, string Mime)> Open(MediaRequest request, CancellationToken ct)
    {
        using var res = await RemoteHttp.Get(request, new RangeHeaderValue(0, Block - 1), ct).ConfigureAwait(false);
        var type = res.Content.Headers.ContentType?.MediaType;
        if (type?.StartsWith("text/", StringComparison.OrdinalIgnoreCase) == true || type == "application/json")
            throw new InvalidDataException("Stream type");
        string mime = type?.StartsWith("audio/", StringComparison.OrdinalIgnoreCase) == true ? type : request.Mime;
        if (res.StatusCode == HttpStatusCode.PartialContent && res.Content.Headers.ContentRange?.Length is long length && length > 0)
        {
            var ranges = new MediaStream(request, length, res.Headers.ETag?.Tag, ct);
            try
            {
                var first = await ranges.Insert(res, 0, ct).ConfigureAwait(false);
                return (ranges, IsMP4(first) ? "audio/mp4" : mime);
            }
            catch { ranges.Dispose(); throw; }
        }
        if (res.StatusCode != HttpStatusCode.OK) throw new InvalidDataException("Server range response");
        // Servers without Range support: use a bounded OS temporary file, never
        // put the recording in the persistent application or Electron caches.
        var temp = new FileStream(Path.Combine(Path.GetTempPath(), Path.GetRandomFileName()),
            FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read, 65536, FileOptions.Asynchronous | FileOptions.DeleteOnClose);
        try
        {
            if (await RemoteHttp.Copy(res, temp, RemoteHttp.DownloadLimit, null, ct).ConfigureAwait(false) == 0) throw new EndOfStreamException();
            var prefix = new byte[8];
            int read = await RandomAccess.ReadAsync(temp.SafeFileHandle, prefix, 0, ct);
            temp.Position = 0; return (temp, read == 8 && IsMP4(prefix) ? "audio/mp4" : mime);
        }
        catch { await temp.DisposeAsync(); throw; }
    }
    private static bool IsMP4(byte[] data) => data.Length >= 8 && data.AsSpan(4, 4).SequenceEqual("ftyp"u8);

    // Call before handing the cursor to Media Foundation. Retain the first
    // block, then fetch only atom headers and the movie box, never the mdat.
    public static Task<M4AMetadata?> Inspect(Stream stream, double duration, CancellationToken ct)
    {
        if (stream is MediaStream ranges)
        {
            var first = ranges.cache.First!.Value.Data;
            if (!IsMP4(first)) return Task.FromResult<M4AMetadata?>(null);
            return Task.Run(() => ranges.InspectMovie(first, duration, ct), ct);
        }
        // Playback on a non-range server has already spooled the file. Read
        // through a separate positional view so seeking remains independent.
        if (stream is FileStream temp)
            return Task.Run(() => ReadMovie(temp.Length, (at, count) => ReadFile(temp, at, count, ct), duration, ct), ct);
        return Task.FromResult<M4AMetadata?>(null);
    }
    private static async Task<byte[]> ReadFile(FileStream file, long at, int count, CancellationToken ct)
    {
        var buffer = new byte[count];
        int n = 0;
        while (n < count)
        {
            int part = await RandomAccess.ReadAsync(file.SafeFileHandle, buffer.AsMemory(n), at + n, ct);
            if (part == 0) throw new EndOfStreamException();
            n += part;
        }
        return buffer;
    }
    private Task<M4AMetadata?> InspectMovie(byte[] first, double duration, CancellationToken ct)
    {
        async Task<byte[]> ReadAt(long at, int count)
        {
            if (at <= first.Length - count) return first.AsSpan((int)at, count).ToArray();
            using var res = await RemoteHttp.Get(request, new RangeHeaderValue(at, at + count - 1), ct).ConfigureAwait(false);
            return await ReadRange(res, at, count, ct).ConfigureAwait(false);
        }
        return ReadMovie(size, ReadAt, duration, ct);
    }
    private static async Task<M4AMetadata?> ReadMovie(long size, Func<long, int, Task<byte[]>> read,
        double duration, CancellationToken ct)
    {
        long at = 0;
        for (int i = 0; i < 12 && size - at >= 8; i++)
        {
            ct.ThrowIfCancellationRequested();
            var header = await read(at, (int)Math.Min(16, size - at)).ConfigureAwait(false);
            if (at == 0 && !IsMP4(header)) return null;
            ulong length = BinaryPrimitives.ReadUInt32BigEndian(header);
            int skip = length == 1 ? 16 : 8;
            if (header.Length < skip) return null;
            if (length == 1) length = BinaryPrimitives.ReadUInt64BigEndian(header.AsSpan(8));
            else if (length == 0) length = (ulong)(size - at);
            if (length < (ulong)skip || length > (ulong)(size - at)) return null;
            if (header.AsSpan(4, 4).SequenceEqual("moov"u8))
            {
                if (length > 8 * 1024 * 1024) return null;
                var data = await read(at, (int)length).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                using var movie = new MemoryStream(data, writable: false);
                return M4AMetadata.Read(movie, duration, artwork: true);
            }
            at += (long)length;
        }
        return null;
    }
    // Some CDNs cap each 206 response. Assemble only consecutive slices of
    // the same resource, with a hard limit on short-response retries.
    private async Task<byte[]> ReadRange(HttpResponseMessage first, long start, int count, CancellationToken ct)
    {
        long end = start + (count - 1);
        using var buffer = new MemoryStream(count);
        for (int i = 0; i < 32; i++)
        {
            long offset = start + buffer.Length;
            using var next = i == 0 ? null : await RemoteHttp.Get(request, new RangeHeaderValue(offset, end), ct).ConfigureAwait(false);
            var response = next ?? first;
            var range = response.Content.Headers.ContentRange;
            if (response.StatusCode != HttpStatusCode.PartialContent || range?.Unit != "bytes" || range.From != offset ||
                range.To is not long last || last < offset || last > end || range.Length != size ||
                etag != null && response.Headers.ETag?.Tag != etag)
                throw new InvalidDataException("Inconsistent media range");
            long expected = last - offset + 1;
            if (await RemoteHttp.Copy(response, buffer, expected, null, ct).ConfigureAwait(false) != expected)
                throw new EndOfStreamException();
            if (last == end) return buffer.GetBuffer();
        }
        throw new InvalidDataException("Too many short media ranges");
    }
    private async Task<byte[]> Insert(HttpResponseMessage res, long start, CancellationToken ct)
    {
        var block = await ReadRange(res, start, (int)Math.Min(Block, size - start), ct).ConfigureAwait(false);
        cache.AddFirst((start, block));
        if (cache.Count > 6) cache.RemoveLast();
        return block;
    }
    private async Task<byte[]> Fetch(long start, CancellationToken ct)
    {
        for (var n = cache.First; n != null; n = n.Next)
            if (n.Value.Start == start) { cache.Remove(n); cache.AddFirst(n); return n.Value.Data; }
        using var res = await RemoteHttp.Get(request, new RangeHeaderValue(start, start + Math.Min(Block, size - start) - 1), ct).ConfigureAwait(false);
        return await Insert(res, start, ct).ConfigureAwait(false);
    }
    public override async ValueTask<int> ReadAsync(Memory<byte> destination, CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(owner.Token, ct);
        await readLock.WaitAsync(linked.Token).ConfigureAwait(false);
        try
        {
            long position = Interlocked.Read(ref cursor);
            if (position >= size || destination.IsEmpty) return 0;
            long start = position / Block * Block;
            byte[] data = await Fetch(start, linked.Token).ConfigureAwait(false);
            int offset = (int)(position - start);
            int count = Math.Min(destination.Length, data.Length - offset);
            data.AsMemory(offset, count).CopyTo(destination);
            Interlocked.CompareExchange(ref cursor, position + count, position);
            return count;
        }
        finally { readLock.Release(); }
    }
    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct) =>
        ReadAsync(buffer.AsMemory(offset, count), ct).AsTask();
    public override int Read(byte[] buffer, int offset, int count) => ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();
    public override long Seek(long offset, SeekOrigin origin)
    {
        long pos = checked(offset + (origin switch { SeekOrigin.Begin => 0, SeekOrigin.Current => Position, SeekOrigin.End => size, _ => throw new ArgumentException() }));
        if (pos < 0) throw new IOException("Negative position");
        Interlocked.Exchange(ref cursor, pos);
        return pos;
    }
    public override long Length => size;
    public override long Position { get => Interlocked.Read(ref cursor); set => Seek(value, SeekOrigin.Begin); }
    public override bool CanSeek => !disposed;
    public override bool CanRead => !disposed;
    public override bool CanWrite => false;
    public override void Flush() { }
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();
    protected override void Dispose(bool disposing)
    {
        if (disposing && !disposed) { disposed = true; owner.Cancel(); owner.Dispose(); }
        base.Dispose(disposing);
    }
}
