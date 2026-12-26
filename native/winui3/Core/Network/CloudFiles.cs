// SPDX-License-Identifier: GPL-3.0-only
using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace LyricsAdapter.Core;

public record CloudEntry(string Key, string Name, bool Folder = false, long Size = 0);
public static class CloudFiles
{
    private static readonly string[] LyricsExtensions = ["ttml", "qrc", "yrc", "lrc"];
    private static readonly HashSet<string> Audio = new(StringComparer.OrdinalIgnoreCase)
        {".mp3",".flac",".m4a",".aac",".wav",".ogg",".opus",".aiff",".alac",".wma"};
    internal static bool IsAudioPath(string path) => Audio.Contains(Path.GetExtension(path));
    public static readonly IComparer<string> Natural = Comparer<string>.Create((a, b) =>
        CultureInfo.CurrentCulture.CompareInfo.Compare(a, b, CompareOptions.NumericOrdering | CompareOptions.IgnoreCase));
    public static IEnumerable<Song> Songs(IEnumerable<CloudEntry> entries, Origin origin)
    {
        var files = entries.Where(x => !x.Folder).ToList();
        var sidecars = files.Select(f => (f, ext: Path.GetExtension(f.Name).TrimStart('.').ToLowerInvariant()))
            .Where(x => LyricsExtensions.Contains(x.ext)).OrderBy(x => Array.IndexOf(LyricsExtensions, x.ext))
            .ToLookup(x => Path.GetFileNameWithoutExtension(x.f.Name), StringComparer.OrdinalIgnoreCase);
        string provider = origin == Origin.Drive ? "gdrive" : "webdav";
        foreach (var f in files.Where(x => IsAudioPath(x.Name)).OrderBy(x => x.Name, Natural))
        {
            var title = Path.GetFileNameWithoutExtension(f.Name);
            var (lyric, format) = sidecars[title].FirstOrDefault();
            yield return new Song(provider + ":" + f.Key, f.Name, title, "", "", 0, null, origin)
            { Size = f.Size, Remote = new(provider, f.Key, LyricsKey: lyric?.Key, LyricsType: format) };
        }
    }
    public static async Task<Captions> Sidecar(Song track, Func<string, MediaRequest> request, CancellationToken ct)
    {
        if (track.Remote is not { LyricsKey: { } key, LyricsType: { } ext }) return Captions.Empty;
        using var res = await RemoteHttp.Get(request(key), null, ct).ConfigureAwait(false);
        var data = await RemoteHttp.Bytes(res, Lyrics.Limit, ct).ConfigureAwait(false);
        using var text = new StreamReader(new MemoryStream(data), Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
        var lines = Lyrics.Parse(await text.ReadToEndAsync(ct), ext, track.Duration);
        return new(ext.ToUpperInvariant(), lines);
    }
}

public sealed record WebDavAccount(string Address, string Username, string Password);
public sealed class WebDav
{
    private readonly Uri root;
    private readonly string auth;
    public WebDav(WebDavAccount account)
    {
        root = Root(account.Address);
        if (account.Username.Contains(':') || account.Username.Any(char.IsControl)) throw new InvalidDataException("Username");
        auth = "Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(account.Username + ":" + account.Password));
    }
    private static string Canonical(string raw)
    {
        if (raw.Length > 8192 || raw.IndexOfAny(['?', '#', '\\']) >= 0 || raw.Any(char.IsControl)) throw new InvalidDataException("Path");
        var encoded = new List<string>();
        foreach (var part in raw.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == ".") continue;
            for (int i = 0; i < part.Length; i++)
                if (part[i] == '%' && (i + 2 >= part.Length || !Uri.IsHexDigit(part[i + 1]) || !Uri.IsHexDigit(part[i + 2])))
                    throw new InvalidDataException("Path escape");
            var name = Uri.UnescapeDataString(part);
            if (name is "." or ".." || name.IndexOfAny(['/', '\\']) >= 0 || name.Any(char.IsControl)) throw new InvalidDataException("Path component");
            encoded.Add(Uri.EscapeDataString(name));
        }
        return string.Join('/', encoded);
    }
    private static string Absolute(string raw)
    {
        int start = raw.IndexOf("://", StringComparison.Ordinal);
        if (start <= 0 || raw.Length > 8192) throw new InvalidDataException("WebDAV URL");
        int slash = raw.IndexOf('/', start + 3);
        var authority = slash < 0 ? raw : raw[..slash];
        if (authority.IndexOfAny(['\\', '?', '#', '%', '@']) >= 0 || authority.EndsWith(':') ||
           !Uri.TryCreate(authority, UriKind.Absolute, out var origin) || !RemoteHttp.Safe(origin))
            throw new InvalidDataException("WebDAV origin");
        return origin.GetLeftPart(UriPartial.Authority) + "/" + (slash < 0 ? "" : Canonical(raw[slash..]));
    }
    public static Uri Root(string input)
    {
        string root = Absolute(input.Trim()).TrimEnd('/') + "/";
        if (root.Length > 8192) throw new InvalidDataException("WebDAV root");
        return new Uri(root);
    }
    // Validate the original encoded path before System.Uri can collapse dot
    // segments. A Depth:1 response may only introduce a direct child.
    public static Uri? Child(Uri directory, string href, bool folder)
    {
        try
        {
            if (href.StartsWith("//") || !folder && href.EndsWith('/') || href.Length > 8192) return null;
            string prefix = directory.AbsoluteUri;
            string target = href.Contains("://") ? Absolute(href) :
                href.StartsWith('/') ? directory.GetLeftPart(UriPartial.Authority) + "/" + Canonical(href) :
                href.Contains(':') ? "" : prefix + Canonical(href);
            if (!target.StartsWith(prefix, StringComparison.Ordinal) || target.Length >= 8192) return null;
            string child = target[prefix.Length..];
            if (child.Length == 0 || child.StartsWith('.') || child.Contains('/')) return null;
            return new Uri(target + (folder ? "/" : ""));
        }
        catch (Exception ex) when (ex is InvalidDataException or UriFormatException or ArgumentException) { return null; }
    }
    public MediaRequest Request(string key)
    {
        var canonical = Absolute(key);
        if (!canonical.StartsWith(root.AbsoluteUri, StringComparison.Ordinal) || canonical != key)
            throw new InvalidDataException("Outside WebDAV collection");
        return new(new Uri(key), RemoteHttp.Mime(key), new Dictionary<string, string> { { "Authorization", auth } });
    }
    public static List<CloudEntry> Parse(Uri directory, byte[] data)
    {
        using var reader = XmlReader.Create(new MemoryStream(data), new XmlReaderSettings
        { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 8 * 1024 * 1024 });
        var doc = XDocument.Load(reader);
        XNamespace dav = "DAV:";
        if (doc.Root?.Name != dav + "multistatus") throw new InvalidDataException("PROPFIND");
        var result = new List<CloudEntry>();
        foreach (var entry in doc.Root.Elements(dav + "response"))
        {
            if (entry.Element(dav + "href")?.Value.Trim() is not { } href) continue;
            var good = entry.Elements(dav + "propstat").Where(p => p.Element(dav + "status")?.Value.Split(' ').ElementAtOrDefault(1)?.StartsWith('2') == true)
                .Select(x => x.Element(dav + "prop")).OfType<XElement>().ToArray();
            if (good.Length == 0) continue;
            bool folder = good.Any(p => p.Element(dav + "resourcetype")?.Element(dav + "collection") != null);
            if (Child(directory, href, folder) is not { } item) continue;
            long.TryParse(good.Elements(dav + "getcontentlength").FirstOrDefault()?.Value, out long size);
            result.Add(new(item.AbsoluteUri, Uri.UnescapeDataString(item.Segments[^1].TrimEnd('/')), folder, size));
        }
        return result;
    }
    public async Task<List<Song>> Scan(IProgress<int>? progress, CancellationToken ct)
    {
        var queue = new Stack<Uri>(); queue.Push(root);
        var seen = new HashSet<string>(StringComparer.Ordinal) { root.AbsoluteUri };
        var songs = new List<Song>();
        int remaining = 64 * 1024 * 1024, folders = 1;
        while (queue.TryPop(out var directory))
        {
            ct.ThrowIfCancellationRequested();
            using var message = new HttpRequestMessage(new HttpMethod("PROPFIND"), directory);
            message.Headers.TryAddWithoutValidation("Depth", "1");
            message.Headers.TryAddWithoutValidation("Authorization", auth);
            message.Content = new StringContent("""<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/></prop></propfind>""", Encoding.UTF8, "application/xml");
            using var response = await RemoteHttp.Send(message, ct).ConfigureAwait(false);
            var bytes = await RemoteHttp.Bytes(response, Math.Min(remaining, 8 * 1024 * 1024), ct).ConfigureAwait(false);
            remaining -= bytes.Length;
            var items = Parse(directory, bytes).Where(x => seen.Add(x.Key)).ToArray();
            foreach (var dir in items.Where(x => x.Folder).OrderByDescending(x => x.Name, CloudFiles.Natural))
            {
                if (++folders > 4096) throw new InvalidDataException("Folder limit");
                queue.Push(new Uri(dir.Key));
            }
            songs.AddRange(CloudFiles.Songs(items, Origin.WebDav));
            if (songs.Count > 20000 || seen.Count > 150000) throw new InvalidDataException("Library limit");
            progress?.Report(songs.Count);
        }
        return songs;
    }
}
