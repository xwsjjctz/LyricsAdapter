// SPDX-License-Identifier: GPL-3.0-only
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text.Json;

namespace LyricsAdapter.Core;

// Secrets and refresh tokens never enter the library database. A read failure
// is fatal for that account, so we cannot overwrite data that failed to decrypt.
public sealed class SecretStore(string root)
{
    private string FileFor(string id)
    {
        if (id.Length is 0 or > 128 || id.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not '.' and not '-' and not '_'))
            throw new ArgumentException(nameof(id));
        return Path.Combine(root, "Secrets", id + ".bin");
    }
    public T? Read<T>(string id) where T : class
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        string path = FileFor(id);
        if (!File.Exists(path)) return null;
        var clear = ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser);
        try { return JsonSerializer.Deserialize(clear, StoreJson.Contract<T>()) ?? throw new InvalidDataException(); }
        finally { CryptographicOperations.ZeroMemory(clear); }
    }
    public void Write<T>(string id, T data)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        var file = FileFor(id);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var temp = file + "." + Guid.NewGuid().ToString("N");
        byte[] clear = JsonSerializer.SerializeToUtf8Bytes(data, StoreJson.Contract<T>());
        try
        {
            File.WriteAllBytes(temp, ProtectedData.Protect(clear, null, DataProtectionScope.CurrentUser));
            File.Move(temp, file, true);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(clear);
            if (File.Exists(temp)) File.Delete(temp);
        }
    }
    public void Forget(string id) => File.Delete(FileFor(id));
}

public record MediaRequest(Uri Address, string Mime, IReadOnlyDictionary<string, string>? Headers = null,
    Func<string?, CancellationToken, Task<string>>? GetBearer = null, bool AllowRedirect = false);

public static class RemoteHttp
{
    public const long DownloadLimit = 512L * 1024 * 1024;
    private static readonly HttpClient Client = new(new SocketsHttpHandler
    {
        UseCookies = false,
        AllowAutoRedirect = false,
        ConnectTimeout = TimeSpan.FromSeconds(12),
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
        MaxConnectionsPerServer = 6,
        MaxResponseHeadersLength = 64
    })
    { Timeout = TimeSpan.FromSeconds(30) };

    public static bool Safe(Uri url) => url.IsAbsoluteUri && url.UserInfo.Length == 0 && url.Fragment.Length == 0 &&
        url.Port > 0 && url.Host.Length > 0 &&
        (url.Scheme == "https" || url.Scheme == "http" && url.Host is "localhost" or "127.0.0.1" or "[::1]");
    public static string Mime(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".flac" => "audio/flac",
        ".wav" => "audio/wav",
        ".m4a" or ".mp4" or ".alac" => "audio/mp4",
        ".aac" => "audio/aac",
        ".ogg" or ".opus" => "audio/ogg",
        ".aiff" => "audio/aiff",
        ".wma" => "audio/x-ms-wma",
        _ => "audio/mpeg"
    };
    public static async Task<HttpResponseMessage> Send(HttpRequestMessage message, CancellationToken ct)
    {
        if (message.RequestUri == null || !Safe(message.RequestUri)) throw new InvalidDataException("Address");
        return await Client.SendAsync(message, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
    }
    public static async Task<HttpResponseMessage> Get(MediaRequest media, RangeHeaderValue? range, CancellationToken ct)
    {
        var current = media.Address;
        string? rejected = null;
        bool authenticated = true;
        for (int hop = 0; hop <= 5; hop++)
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, current);
            req.Headers.Range = range;
            string? bearer = null;
            if (authenticated && media.Headers != null)
                foreach (var (name, value) in media.Headers)
                {
                    if (value.Length > 16384 || value.Any(char.IsControl)) throw new InvalidDataException("Header");
                    if (name.ToLowerInvariant() is "authorization" or "cookie" or "user-agent" or "referer" or "origin" or "accept" or "accept-language")
                        req.Headers.TryAddWithoutValidation(name, value);
                }
            if (authenticated && media.GetBearer != null)
            {
                bearer = await media.GetBearer(rejected, ct).ConfigureAwait(false);
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", bearer);
            }
            var res = await Send(req, ct).ConfigureAwait(false);
            if (res.StatusCode == HttpStatusCode.Unauthorized && bearer != null && rejected == null)
            {
                rejected = bearer; res.Dispose(); continue;
            }
            if (media.AllowRedirect && (int)res.StatusCode is 301 or 302 or 303 or 307 or 308 &&
                res.Headers.Location is { } dest)
            {
                res.Dispose();
                var next = new Uri(current, dest);
                if (next.Scheme != "https" || !Safe(next)) throw new InvalidDataException("Redirect");
                authenticated &= string.Equals(current.GetLeftPart(UriPartial.Authority), next.GetLeftPart(UriPartial.Authority), StringComparison.OrdinalIgnoreCase);
                current = next;
                continue;
            }
            if (res.IsSuccessStatusCode) return res;
            using (res) res.EnsureSuccessStatusCode();
        }
        throw new InvalidDataException("Redirect limit");
    }
    public static async Task<byte[]> Bytes(HttpResponseMessage response, int limit, CancellationToken ct)
    {
        response.EnsureSuccessStatusCode();
        using var data = new MemoryStream();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(35));
        await Copy(response, data, limit, null, timeout.Token).ConfigureAwait(false);
        return data.ToArray();
    }
    public static async Task<long> Copy(HttpResponseMessage response, Stream destination, long limit,
        IProgress<double>? progress, CancellationToken ct)
    {
        var length = response.Content.Headers.ContentLength;
        if (length > limit) throw new InvalidDataException("Size limit");
        using var stall = CancellationTokenSource.CreateLinkedTokenSource(ct);
        stall.CancelAfter(TimeSpan.FromSeconds(30));
        await using var stream = await response.Content.ReadAsStreamAsync(stall.Token).ConfigureAwait(false);
        var buffer = new byte[65536];
        long total = 0, reported = 0;
        while (true)
        {
            stall.CancelAfter(TimeSpan.FromSeconds(30));
            int read = await stream.ReadAsync(buffer, stall.Token).ConfigureAwait(false);
            if (read == 0) break;
            total += read;
            if (total > limit) throw new InvalidDataException("Size limit");
            await destination.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
            if (total - reported >= 262144 && length > 0) { reported = total; progress?.Report((double)total / length.Value); }
        }
        if (length != null && total != length) throw new EndOfStreamException();
        progress?.Report(1);
        return total;
    }
    public static async Task Download(MediaRequest request, string destination, IProgress<double>? progress, CancellationToken ct)
    {
        string temp = destination + "." + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            using var response = await Get(request, null, ct).ConfigureAwait(false);
            if (response.StatusCode != HttpStatusCode.OK || response.Content.Headers.ContentType?.MediaType?.StartsWith("text/") == true)
                throw new InvalidDataException("Stream type");
            await using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true))
                if (await Copy(response, file, DownloadLimit, progress, ct).ConfigureAwait(false) == 0) throw new InvalidDataException("Empty file");
            ct.ThrowIfCancellationRequested();
            File.Move(temp, destination, false);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
}
