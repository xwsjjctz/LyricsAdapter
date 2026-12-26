// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;
using System.Security.Cryptography;
using System.Text;

namespace LyricsAdapter.Core;

public record OnlineList(string Key, string Name, int SongCount, string? CoverUrl);
public sealed class OnlineProvider(PluginManager plugins)
{
    private static bool Https(string address) => address.Length <= 8192 && Uri.TryCreate(address, UriKind.Absolute, out var url) &&
        url.Scheme == "https" && RemoteHttp.Safe(url);
    private static string Hash(string value) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    internal static string CoverPath(string url) => Paths.Cache("online-" + Hash(url) + ".cover");
    private static RemoteSource Descriptor(Song track) => track.Remote is { Connection: not null } source
        ? source : throw new InvalidDataException("Online track");
    public async Task<OnlineList[]> Playlists(string id, CancellationToken ct)
    {
        var result = await plugins.Call(id, "getPlaylists", [], ct).ConfigureAwait(false);
        if (result.ValueKind != JsonValueKind.Array) throw new InvalidDataException("Playlists");
        var lists = new List<OnlineList>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var row in result.EnumerateArray())
        {
            string key = row.Str("id"), name = row.Str("name"), cover = row.Str("coverUrl");
            if (string.IsNullOrWhiteSpace(key) || Encoding.UTF8.GetByteCount(key) > 4096 ||
                string.IsNullOrWhiteSpace(name) || name.Length > 2048 ||
                row.Field("songCount") is not { ValueKind: JsonValueKind.Number } count ||
                !count.TryGetInt32(out int total) || total < 0 || !seen.Add(key)) continue;
            lists.Add(new(key, name, total, Https(cover) ? cover : null));
            if (lists.Count == 500) break;
        }
        return [.. lists];
    }
    public async Task<List<Song>> PlaylistSongs(string id, OnlineList list, CancellationToken ct)
    {
        const int pageSize = 30, maxSongs = 20000;
        string session = plugins.Session(id);
        int offset = 0;
        var songs = new List<Song>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        do
        {
            ct.ThrowIfCancellationRequested();
            var page = await plugins.Call(id, "getPlaylistSongs", [list.Key, offset, pageSize], ct, session).ConfigureAwait(false);
            int before = songs.Count;
            foreach (var song in ReadSongs(id, session, page, pageSize))
                if (seen.Add(song.Id) && songs.Count < maxSongs) songs.Add(song);
            // Advance by raw rows, not by distinct songs. Stop if the source
            // ignores offsets or returns only previously seen songs.
            int rows = page.GetArrayLength();
            if (before == songs.Count || rows < pageSize) break;
            offset += rows;
        } while (offset < Math.Min(list.SongCount, maxSongs));
        return songs;
    }
    public async Task<List<Song>> Search(string id, string query, CancellationToken ct)
    {
        if (Encoding.UTF8.GetByteCount(query) > 4096) throw new InvalidDataException("Query");
        string method = query.Length == 0 ? "getRecommendedSongs" : "searchMusic";
        object[] args = query.Length == 0 ? [] : [query, 60];
        string session = plugins.Session(id);
        var result = await plugins.Call(id, method, args, ct, session).ConfigureAwait(false);
        return ReadSongs(id, session, result, 100);
    }
    private static List<Song> ReadSongs(string id, string session, JsonElement result, int limit)
    {
        if (result.ValueKind != JsonValueKind.Array || result.GetArrayLength() > limit)
            throw new InvalidDataException("Song page");
        var songs = new List<Song>();
        foreach (var item in result.EnumerateArray())
        {
            string key = item.Str("songmid"), title = item.Str("songname");
            if (string.IsNullOrWhiteSpace(key) || Encoding.UTF8.GetByteCount(key) > 4096 ||
                string.IsNullOrWhiteSpace(title) || title.Length > 2048)
                throw new InvalidDataException("Song record");
            string artist = item.TryGetProperty("singer", out var people) && people.ValueKind == JsonValueKind.Array
                ? string.Join(" / ", people.EnumerateArray().Take(32).Select(p => p.Str("name")).Where(s => s.Length > 0)) : "";
            double length = 0;
            if (item.Field("interval") is { ValueKind: not (JsonValueKind.Null or JsonValueKind.Undefined) } value &&
                (value.ValueKind != JsonValueKind.Number || !value.TryGetDouble(out length) || length is < 0 or > 86400))
                throw new InvalidDataException("Song duration");
            string? art = new[] { item.Str("coverUrlFullSize"), item.Str("coverUrl") }.FirstOrDefault(Https);
            string? path = art != null ? CoverPath(art) : null;
            songs.Add(new Song("online:" + id + ":" + key, "", title, artist, item.Str("albumname"), length, path, Origin.Online)
            { Remote = new(id, key, art, item.Str("mediaMid"), Connection: session) });
        }
        return songs.DistinctBy(x => x.Id).ToList();
    }
    public static async Task CacheArtwork(string address, string path, CancellationToken ct)
    {
        if (Paths.Preview) return;
        if (!Https(address) || CoverPath(address) != path) throw new InvalidDataException("Artwork");
        using var res = await RemoteHttp.Get(new(new Uri(address), "image/jpeg", AllowRedirect: true), null, ct).ConfigureAwait(false);
        if (res.Content.Headers.ContentType?.MediaType?.StartsWith("image/", StringComparison.OrdinalIgnoreCase) != true)
            throw new InvalidDataException("Artwork");
        var bytes = await RemoteHttp.Bytes(res, 12 * 1024 * 1024, ct).ConfigureAwait(false);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            await File.WriteAllBytesAsync(temp, bytes, ct);
            File.Move(temp, path);
        }
        catch (IOException) when (File.Exists(path)) { }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
    public async Task<MediaRequest> Resolve(Song song, string quality, CancellationToken ct)
    {
        var track = Descriptor(song);
        if (quality is not ("128" or "320" or "flac" or "m4a")) quality = "320";
        object[] args = track.Details is { Length: > 0 } mediaId ? [track.Key, quality, mediaId] : [track.Key, quality];
        var result = await plugins.Call(track.Provider, "stream", args, ct, track.Connection).ConfigureAwait(false);
        string url = result.Str("url");
        if (!Https(url)) throw new InvalidDataException("Stream URL");
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (result.TryGetProperty("headers", out var fields))
            foreach (var pair in fields.EnumerateObject())
            {
                string name = pair.Name.ToLowerInvariant();
                var value = pair.Value.GetString() ?? "";
                if (name is not ("referer" or "origin" or "accept" or "user-agent" or "accept-language" or "cookie") ||
                   name == "cookie" && !plugins.HasSecret(track.Provider, "cookie") && value.Length > 0 ||
                   value.Length > 4096 || value.Any(c => c is < ' ' or > '~') || !headers.TryAdd(name, value))
                    throw new InvalidDataException("Stream headers");
            }
        string mime = result.Str("quality") switch
        {
            "flac" => "audio/flac",
            "128" or "320" => "audio/mpeg",
            "m4a" => "audio/mp4",
            _ => throw new InvalidDataException("Quality")
        };
        return new(new Uri(url), mime, headers, AllowRedirect: true);
    }
    public async Task<Captions> CaptionsFor(Song song, CancellationToken ct)
    {
        var track = Descriptor(song);
        if (!plugins.Installed.Any(p => p.Id == track.Provider && p.Enabled && p.Capabilities.Contains("lyrics"))) return Captions.Empty;
        var result = await plugins.Call(track.Provider, "getLyrics", [track.Key], ct, track.Connection).ConfigureAwait(false);
        var format = result.Str("wordLyricsFormat");
        if (format is "qrc" or "yrc" or "ttml")
        {
            var timed = Lyrics.Parse(result.Str("wordLyrics"), format, song.Duration);
            if (timed.Length > 0) return new(format.ToUpperInvariant(), timed);
        }
        return new("LRC", Lyrics.Parse(result.Str("lyrics"), "lrc", song.Duration));
    }
    public async Task<Captions> Translate(PluginInfo plugin, string translator, Song song, Captions original, string language, CancellationToken ct)
    {
        if (!plugin.Translators.Contains(translator) || original.Lines.Length == 0) throw new InvalidDataException("Translation");
        var lines = original.Lines.Select((line, i) => new TranslationLine("line" + i, line.Text, line.Start, line.End)).ToArray();
        string trackId = Hash(song.Id), revision = Hash(JsonSerializer.Serialize(lines, PluginJson.Default.TranslationLineArray));
        var document = new TranslationDocument(trackId, trackId, revision, lines);
        var result = await plugins.Call(plugin.Id, "translate", [translator, new TranslationRequest(document, language)], ct).ConfigureAwait(false);
        var translated = result.GetProperty("lines").EnumerateArray().ToDictionary(x => x.Str("lineId"), x => x.Str("text"));
        return new(original.Source, original.Lines.Select((l, i) => l with { Translation = translated.TryGetValue("line" + i, out var text) ? text : l.Translation }).ToArray());
    }
}
