// SPDX-License-Identifier: GPL-3.0-only
using System.Security.Cryptography;
using System.Text;

namespace LyricsAdapter.Core;

public static class Metadata
{
    private static ATL.Track Open(string file) => new(file, new ATL.ReadWriteOptions
    { ReadAllMetaFrames = true, LoadPicturesOnDemand = true, UseFileNameWhenNoTitle = false });

    public static Song Read(string file, Song? existing = null)
    {
        var info = new FileInfo(file);
        var time = new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeMilliseconds();
        string id = existing?.Id ?? "local:" + Guid.NewGuid().ToString("N");
        var meta = Open(file);
        if (meta.DurationMs <= 0 && existing == null) throw new InvalidDataException("Audio");
        string? cover = existing?.Cover;
        if (!File.Exists(cover) && meta.EmbeddedPictures.FirstOrDefault()?.PictureData is { Length: > 0 and < 33554432 } bytes)
            cover = Artwork(bytes);
        return new Song(id, file, string.IsNullOrWhiteSpace(meta.Title) ? existing?.Title ?? Path.GetFileNameWithoutExtension(file) : meta.Title,
            string.IsNullOrWhiteSpace(meta.Artist) ? existing?.Artist ?? "" : meta.Artist,
            string.IsNullOrWhiteSpace(meta.Album) ? existing?.Album ?? "" : meta.Album,
            meta.DurationMs > 0 ? meta.DurationMs / 1000d : existing?.Duration ?? 0, cover)
        { Size = info.Length, Modified = time, CaptionFile = existing?.CaptionFile, AdvanceMs = existing?.AdvanceMs ?? 0, CachedLyrics = existing?.CachedLyrics };
    }

    public static string? Artwork(byte[] bytes)
    {
        string path = Paths.Cache(Convert.ToHexString(SHA256.HashData(bytes)) + ".cover");
        if (File.Exists(path)) return path;
        if (Paths.Preview) return null;
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string temp = path + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temp, bytes);
            File.Move(temp, path);
        }
        catch (IOException) when (File.Exists(path)) { }
        finally { if (File.Exists(temp)) File.Delete(temp); }
        return path;
    }

    internal static Captions Captions(Song song)
    {
        try
        {
            var track = Open(song.FilePath);
            foreach (var format in new[] { "TTML", "QRC", "YRC", "LRC", "LYRICS", "LYRIC", "UNSYNCEDLYRICS" })
            {
                var raw = track.AdditionalFields.FirstOrDefault(p => p.Key.Split(':').Last().Equals(format, StringComparison.OrdinalIgnoreCase)).Value;
                var lines = Lyrics.Parse(raw, format, song.Duration);
                if (lines.Length > 0) return new(format, lines);
            }
            foreach (var tag in track.Lyrics)
            {
                if (tag.SynchronizedLyrics is { Count: > 0 } sync)
                    return new("SYLT", Lyrics.Normalize(sync.Select(l => new Line(l.TimestampStart, l.TimestampEnd, l.Text, [])), song.Duration));
                var lines = Lyrics.Parse(tag.UnsynchronizedLyrics, "lrc", song.Duration);
                if (lines.Length > 0) return new("USLT", lines);
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException) { Paths.Log("embedded lyrics", ex); }
        return Core.Captions.Empty;
    }

    // Never hand the original file (or a pre-existing destination) to a tag writer.
    public static async Task ExportAsync(Song source, string destination, string title, string artist, string album)
    {
        string ext = Path.GetExtension(source.FilePath);
        if (source.Source != Origin.Local || !ext.Equals(Path.GetExtension(destination), StringComparison.OrdinalIgnoreCase)
            || File.Exists(destination)) throw new IOException("Destination");
        string temp = Path.Combine(Path.GetDirectoryName(destination)!, $".la-{Guid.NewGuid():N}{ext}");
        File.Copy(source.FilePath, temp, false);
        try
        {
            var t = Open(temp);
            t.Title = title; t.Artist = artist; t.Album = album;
            if (!await t.SaveAsync()) throw new InvalidDataException("Tag");
            var verify = Open(temp);
            if (verify.Title != title || verify.Artist != artist || verify.Album != album ||
                Math.Abs(verify.DurationMs - source.Duration * 1000) > 1500 && source.Duration > 0)
                throw new InvalidDataException("Tag verification");
            File.Move(temp, destination, false);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }

    public static List<Song> Scan(IEnumerable<string> roots, IEnumerable<string> known, CancellationToken stop)
    {
        var seen = new HashSet<string>(known, StringComparer.OrdinalIgnoreCase);
        var stack = new Stack<string>(roots.Reverse());
        List<Song> result = [];
        int folders = 0;
        var natural = StringComparer.Create(System.Globalization.CultureInfo.CurrentCulture,
            System.Globalization.CompareOptions.NumericOrdering | System.Globalization.CompareOptions.IgnoreCase);
        while (stack.TryPop(out string? path) && result.Count < 20000)
        {
            stop.ThrowIfCancellationRequested();
            try
            {
                path = Path.GetFullPath(path);
                var attr = File.GetAttributes(path);
                if ((attr & (FileAttributes.Hidden | FileAttributes.ReparsePoint)) != 0 || !seen.Add(path)) continue;
                if ((attr & FileAttributes.Directory) != 0)
                {
                    if (++folders > 50000) break;
                    var dir = new DirectoryInfo(path);
                    foreach (var child in dir.EnumerateFileSystemInfos().OrderByDescending(f => f is DirectoryInfo).ThenByDescending(f => f.Name, natural))
                        stack.Push(child.FullName);
                }
                else if (Path.GetExtension(path).ToLowerInvariant() is ".mp3" or ".flac") result.Add(Read(path));
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not OutOfMemoryException) { Paths.Log("scan", ex); }
        }
        return result;
    }
}
