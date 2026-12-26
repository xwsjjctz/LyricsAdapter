// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;
using System.Security.Cryptography;
using System.Text;

namespace LyricsAdapter.Core;

public record OnlineList(string Key, string Name);
public sealed class OnlineProvider(PluginManager plugins)
{
    private static bool Https(string address) => address.Length <= 8192 && Uri.TryCreate(address, UriKind.Absolute, out var url) &&
        url.Scheme == "https" && RemoteHttp.Safe(url);
    private static string Hash(string value) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    private static RemoteSource Descriptor(Song track) => track.Remote ?? throw new InvalidDataException("Online track");
    public async Task<OnlineList[]> Playlists(string id, CancellationToken ct)
    {
        var result = await plugins.Call(id, "getPlaylists", [], ct).ConfigureAwait(false);
        return result.EnumerateArray().Take(500).Select(x => new OnlineList(x.Str("id"), x.Str("name")))
            .Where(s => s.Key.Length is > 0 and <= 4096 && s.Name.Length is > 0 and <= 2048).ToArray();
    }
    public async Task<List<Song>> Search(string id, string query, string? playlist, CancellationToken ct)
    {
        if (Encoding.UTF8.GetByteCount(query) > 4096) throw new InvalidDataException("Query");
        string method = playlist != null ? "getPlaylistSongs" : query.Length == 0 ? "getRecommendedSongs" : "searchMusic";
        object[] args = playlist != null ? [playlist, 0, 100] : query.Length == 0 ? [] : [query, 60];
        var result = await plugins.Call(id, method, args, ct).ConfigureAwait(false);
        var songs = new List<Song>();
        foreach (var item in result.EnumerateArray().Take(100))
        {
            string key = item.Str("songmid"), title = item.Str("songname");
            if (key.Length is 0 or > 4096 || title.Length is 0 or > 2048) continue;
            string artist = item.TryGetProperty("singer", out var people) && people.ValueKind == JsonValueKind.Array
                ? string.Join(" / ", people.EnumerateArray().Take(32).Select(p => p.Str("name")).Where(s => s.Length > 0)) : "";
            double length = item.TryGetProperty("interval", out var value) && value.ValueKind == JsonValueKind.Number &&
                value.TryGetDouble(out double n) && n is >= 0 and <= 86400 ? n : 0;
            string? art = new[] { item.Str("coverUrlFullSize"), item.Str("coverUrl") }.FirstOrDefault(Https);
            string? path = art != null ? Paths.Cache("online-" + Hash(art) + ".cover") : null;
            songs.Add(new Song("online:" + id + ":" + key, "", title, artist, item.Str("albumname"), length, path, Origin.Online)
            { Remote = new(id, key, art, item.Str("mediaMid")) });
        }
        return songs.DistinctBy(x => x.Id).ToList();
    }
    public static async Task CacheArtwork(string address, string path, CancellationToken ct)
    {
        if (!Https(address) || Paths.Cache("online-" + Hash(address) + ".cover") != path) throw new InvalidDataException("Artwork");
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
        var result = await plugins.Call(track.Provider, "stream", args, ct).ConfigureAwait(false);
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
        var result = await plugins.Call(track.Provider, "getLyrics", [track.Key], ct).ConfigureAwait(false);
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
