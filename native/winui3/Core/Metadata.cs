// SPDX-License-Identifier: GPL-3.0-only
using System.Security.Cryptography;
using System.Text;

namespace LyricsAdapter.Core;

public static class Metadata
{
    public static IReadOnlyList<string> ImportExtensions { get; } = [".mp3", ".flac", ".m4a"];
    public static bool CanImport(string path) =>
        ImportExtensions.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);
    public static bool CanExport(Song song) => song.Source == Origin.Local &&
        Path.GetExtension(song.FilePath).ToLowerInvariant() is ".mp3" or ".flac";
    private static bool MissingTitle(Song song) => string.IsNullOrWhiteSpace(song.Title) ||
        song.Title.Trim() == Path.GetFileNameWithoutExtension(song.FilePath);
    private static bool MissingArtist(Song song) => song.Artist.Trim() is "" or "未知歌手" or "未知艺术家" or "Unknown Artist";
    private static bool MissingAlbum(Song song) => song.Album.Trim() is "" or "未知专辑" or "Unknown Album";
    public static bool NeedsRepair(Song song) => song.Source == Origin.Local &&
        (song.Duration <= 0 || MissingArtist(song) || !File.Exists(song.Cover) ||
         Path.GetExtension(song.FilePath).Equals(".m4a", StringComparison.OrdinalIgnoreCase)
            && (song.Audio == null || MissingTitle(song) || MissingAlbum(song)));

    private static ATL.Track Open(string file) => new(file, new ATL.ReadWriteOptions
    { ReadAllMetaFrames = true, LoadPicturesOnDemand = true, UseFileNameWhenNoTitle = false });

    public static Song Read(string file, Song? existing = null)
    {
        var info = new FileInfo(file);
        var time = new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeMilliseconds();
        var meta = Open(file);
        AudioInfo? audio = existing?.Audio;
        if (Path.GetExtension(file).Equals(".m4a", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                using var input = File.OpenRead(file);
                var parsed = M4AMetadata.Read(input, 0, lyrics: false).Audio;
                if (audio == null || (audio with { Tags = parsed.Tags }) != parsed ||
                    audio.Tags.Count != parsed.Tags.Count || parsed.Tags.Any(t => audio.Tags.GetValueOrDefault(t.Key) != t.Value))
                    audio = parsed;
            }
            catch (IOException ex) { Paths.Log("M4A metadata", ex); }
        }
        if (meta.DurationMs <= 0 && existing == null) throw new InvalidDataException("Audio");
        string? cover = existing?.Cover;
        if (!File.Exists(cover) && meta.EmbeddedPictures.FirstOrDefault()?.PictureData is { Length: > 0 and < 33554432 } bytes)
            cover = Artwork(bytes);
        // Keep the imported identity, playback history and lyric choices.
        var song = existing ?? new Song("local:" + Guid.NewGuid().ToString("N"), file,
            Path.GetFileNameWithoutExtension(file), "", "", 0);
        string Label(string primary, string key, string fallback) => !string.IsNullOrWhiteSpace(primary)
            ? primary : audio?.Tags.GetValueOrDefault(key) ?? fallback;
        return song with
        {
            FilePath = file, Cover = cover, Size = info.Length, Modified = time, Audio = audio,
            Title = MissingTitle(song) ? Label(meta.Title, "TITLE", song.Title) : song.Title,
            Artist = MissingArtist(song) ? Label(meta.Artist, "ARTIST", audio?.Tags.GetValueOrDefault("ALBUMARTIST") ?? song.Artist) : song.Artist,
            Album = MissingAlbum(song) ? Label(meta.Album, "ALBUM", song.Album) : song.Album,
            Duration = meta.DurationMs > 0 ? meta.DurationMs / 1000d : song.Duration
        };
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
        // Keep plain text as a last resort. A later tag can carry an actual
        // timeline even if the first LYRICS/USLT field contains only text.
        Captions? plain = null;
        if (Path.GetExtension(song.FilePath).Equals(".m4a", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                using var input = File.OpenRead(song.FilePath);
                if (M4AMetadata.Read(input, song.Duration).Captions is { Lines.Length: > 0 } embedded)
                {
                    if (embedded.Lines.Any(l => !l.Estimated)) return embedded;
                    plain = embedded;
                }
            }
            catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException)
            { Paths.Log("iTunes lyrics", ex); }
        }
        try
        {
            var track = Open(song.FilePath);
            foreach (var format in new[] { "TTML", "QRC", "YRC", "LRC", "LYRICS", "LYRIC", "UNSYNCEDLYRICS" })
            {
                var raw = track.AdditionalFields.FirstOrDefault(p => p.Key.Split(':').Last().Equals(format, StringComparison.OrdinalIgnoreCase)).Value;
                var lines = Lyrics.Parse(raw, format, song.Duration);
                if (lines.Any(l => !l.Estimated)) return new(format, lines);
                if (lines.Length > 0) plain ??= new(format, lines);
            }
            foreach (var tag in track.Lyrics)
            {
                if (tag.SynchronizedLyrics is { Count: > 0 } sync)
                {
                    var timed = Lyrics.Normalize(sync.Select(l => new Line(l.TimestampStart, l.TimestampEnd, l.Text, [])), song.Duration);
                    if (timed.Length > 0) return new("SYLT", timed);
                }
                var lines = Lyrics.Parse(tag.UnsynchronizedLyrics, "lrc", song.Duration);
                if (lines.Any(l => !l.Estimated)) return new("USLT", lines);
                if (lines.Length > 0) plain ??= new("USLT", lines);
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException) { Paths.Log("embedded lyrics", ex); }
        return plain ?? Core.Captions.Empty;
    }

    // Never hand the original file (or a pre-existing destination) to a tag writer.
    public static async Task ExportAsync(Song source, string destination, string title, string artist, string album)
    {
        string ext = Path.GetExtension(source.FilePath);
        if (!CanExport(source) || !ext.Equals(Path.GetExtension(destination), StringComparison.OrdinalIgnoreCase)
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
                else if (CanImport(path)) result.Add(Read(path));
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not OutOfMemoryException) { Paths.Log("scan", ex); }
        }
        return result;
    }
}
