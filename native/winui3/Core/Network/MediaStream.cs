// SPDX-License-Identifier: GPL-3.0-only
using System.Net;
using System.Net.Http.Headers;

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
                await ranges.Insert(res, 0, ct).ConfigureAwait(false);
                return (ranges, mime);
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
            temp.Position = 0; return (temp, mime);
        }
        catch { await temp.DisposeAsync(); throw; }
    }
    private async Task<byte[]> Insert(HttpResponseMessage res, long start, CancellationToken ct)
    {
        long end = Math.Min(start + Block - 1, size - 1);
        var range = res.Content.Headers.ContentRange;
        if (res.StatusCode != HttpStatusCode.PartialContent || range?.Unit != "bytes" || range.From != start ||
            range.To != end || range.Length != size || etag != null && res.Headers.ETag?.Tag != etag)
            throw new InvalidDataException("Inconsistent media range");
        byte[] block = await RemoteHttp.Bytes(res, Block, ct).ConfigureAwait(false);
        if (block.Length != end - start + 1) throw new EndOfStreamException();
        cache.AddFirst((start, block));
        if (cache.Count > 6) cache.RemoveLast();
        return block;
    }
    private async Task<byte[]> Fetch(long start, CancellationToken ct)
    {
        for (var n = cache.First; n != null; n = n.Next)
            if (n.Value.Start == start) { cache.Remove(n); cache.AddFirst(n); return n.Value.Data; }
        using var res = await RemoteHttp.Get(request, new RangeHeaderValue(start, Math.Min(start + Block - 1, size - 1)), ct).ConfigureAwait(false);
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
