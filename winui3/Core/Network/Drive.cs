// SPDX-License-Identifier: GPL-3.0-only
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;

namespace LyricsAdapter.Core;

public sealed record DriveAccount(string ClientId, string ClientSecret, string FolderId = "root", string FolderName = "Google Drive",
    string RefreshToken = "", string AccessToken = "", long ExpiresAt = 0);

public sealed class Drive(DriveAccount account, Action<DriveAccount> save)
{
    private const string Files = "https://www.googleapis.com/drive/v3/files";
    private const string Folder = "application/vnd.google-apps.folder";
    private const string Scope = "https://www.googleapis.com/auth/drive.readonly";
    private readonly SemaphoreSlim refresh = new(1, 1);
    private readonly object gate = new();
    private bool detached;
    public DriveAccount Account { get; private set; } = account;
    public static bool ValidId(string? value) => value is { Length: >= 4 and <= 128 } &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_');
    private static string Enc(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    private static string Query(Dictionary<string, string> values) => string.Join('&', values.Select(x =>
        Uri.EscapeDataString(x.Key) + "=" + Uri.EscapeDataString(x.Value)));
    // Serialize the final credential replacement/removal with token refresh and
    // folder changes. If persistence fails, the previous client remains usable.
    public void Retire(Action? commit = null)
    {
        lock (gate)
        {
            if (detached && commit != null) throw new OperationCanceledException();
            commit?.Invoke();
            detached = true;
        }
    }
    public void SetFolder(string id, string name)
    {
        if (!ValidId(id)) throw new InvalidDataException("Folder");
        lock (gate)
        {
            if (detached) throw new OperationCanceledException();
            var next = Account with { FolderId = id, FolderName = name };
            save(next); Account = next;
        }
    }
    public async Task SignIn(Func<Uri, Task<bool>> openBrowser, CancellationToken ct)
    {
        if (!Account.ClientId.EndsWith(".apps.googleusercontent.com", StringComparison.Ordinal) ||
           Account.ClientId.Length > 256) throw new InvalidDataException("OAuth client ID");
        var verifier = Enc(RandomNumberGenerator.GetBytes(48));
        var state = Enc(RandomNumberGenerator.GetBytes(32));
        string challenge = Enc(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start(4);
        string origin = "127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port;
        string redirect = "http://" + origin + "/";
        string url = "https://accounts.google.com/o/oauth2/v2/auth?" + Query(new()
        {
            ["client_id"] = Account.ClientId,
            ["redirect_uri"] = redirect,
            ["response_type"] = "code",
            ["scope"] = Scope,
            ["code_challenge"] = challenge,
            ["code_challenge_method"] = "S256",
            ["access_type"] = "offline",
            ["prompt"] = "consent",
            ["state"] = state
        });
        if (!await openBrowser(new Uri(url))) throw new IOException("Browser");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(4));
        var code = await Callback(listener, origin, state, timeout.Token).ConfigureAwait(false);
        listener.Stop();
        await Exchange(new()
        {
            ["code"] = code,
            ["redirect_uri"] = redirect,
            ["code_verifier"] = verifier,
            ["grant_type"] = "authorization_code"
        }, ct).ConfigureAwait(false);
    }
    private static async Task<string> Callback(TcpListener listener, string origin, string state, CancellationToken ct)
    {
        var buffer = new byte[16384];
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(ct).ConfigureAwait(false);
            using var wait = CancellationTokenSource.CreateLinkedTokenSource(ct);
            wait.CancelAfter(TimeSpan.FromSeconds(4));
            await using var stream = client.GetStream();
            try
            {
                int length = 0;
                while (length < buffer.Length)
                {
                    int n = await stream.ReadAsync(buffer.AsMemory(length), wait.Token).ConfigureAwait(false);
                    if (n == 0) break;
                    length += n;
                    if (buffer.AsSpan(0, length).IndexOf("\r\n\r\n"u8) >= 0) break;
                }
                string headers = Encoding.ASCII.GetString(buffer, 0, length);
                var lines = headers.Split("\r\n");
                var parts = lines[0].Split(' ');
                if (!headers.Contains("\r\n\r\n") || parts.Length != 3 || parts[0] != "GET" || !parts[1].StartsWith("/?") ||
                   !lines.Any(l => l.Equals("Host: " + origin, StringComparison.OrdinalIgnoreCase))) continue;
                var query = HttpUtility.ParseQueryString(parts[1][2..]);
                if (query["state"] != state) continue;
                var code = query["code"];
                const string message = "HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nLyricsAdapter - You can now return to the app.";
                await stream.WriteAsync(Encoding.UTF8.GetBytes(message), wait.Token).ConfigureAwait(false);
                if (string.IsNullOrEmpty(code)) throw new UnauthorizedAccessException("OAuth declined");
                return code;
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { }
            catch (IOException) when (!ct.IsCancellationRequested) { }
        }
    }
    private async Task<string> Exchange(Dictionary<string, string> args, CancellationToken ct)
    {
        args["client_id"] = Account.ClientId;
        if (Account.ClientSecret.Length > 0) args["client_secret"] = Account.ClientSecret;
        using var req = new HttpRequestMessage(HttpMethod.Post, "https://oauth2.googleapis.com/token")
        { Content = new FormUrlEncodedContent(args) };
        using var response = await RemoteHttp.Send(req, ct).ConfigureAwait(false);
        using var doc = JsonDocument.Parse(await RemoteHttp.Bytes(response, 65536, ct).ConfigureAwait(false));
        var root = doc.RootElement;
        string token = root.GetProperty("access_token").GetString() ?? throw new InvalidDataException("Token");
        if (token.Length == 0 || root.TryGetProperty("scope", out var scope) &&
            scope.GetString()?.Split(' ').Contains(Scope) != true) throw new UnauthorizedAccessException("Scope");
        lock (gate)
        {
            ct.ThrowIfCancellationRequested();
            if (detached) throw new OperationCanceledException();
            string saved = root.TryGetProperty("refresh_token", out var rt) ? rt.GetString() ?? "" : Account.RefreshToken;
            var next = Account with
            {
                RefreshToken = saved,
                AccessToken = token,
                ExpiresAt = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + root.GetProperty("expires_in").GetInt32()
            };
            save(next); Account = next;
            return token;
        }
    }
    private async Task<string> Token(string? rejected, CancellationToken ct)
    {
        await refresh.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            DriveAccount user;
            lock (gate)
            {
                if (detached) throw new OperationCanceledException();
                user = Account;
            }
            if (user.AccessToken.Length > 0 && user.AccessToken != rejected &&
               user.ExpiresAt > DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 60) return user.AccessToken;
            if (user.RefreshToken.Length == 0) throw new UnauthorizedAccessException("Sign in");
            return await Exchange(new() { ["refresh_token"] = user.RefreshToken, ["grant_type"] = "refresh_token" }, ct).ConfigureAwait(false);
        }
        finally { refresh.Release(); }
    }
    public MediaRequest Request(string id, string name)
    {
        if (!ValidId(id)) throw new InvalidDataException("Drive ID");
        return new(new Uri(Files + "/" + id + "?alt=media&supportsAllDrives=true"), RemoteHttp.Mime(name), GetBearer: Token, AllowRedirect: true);
    }
    public async Task<List<CloudEntry>> List(string parent, CancellationToken ct)
    {
        if (!ValidId(parent)) throw new InvalidDataException("Drive folder");
        List<CloudEntry> children = [];
        HashSet<string> tokens = [];
        string next = "";
        for (int page = 0; page < 20; page++)
        {
            var options = new Dictionary<string, string>
            {
                ["q"] = "'" + parent + "' in parents and trashed = false",
                ["pageSize"] = "1000",
                ["fields"] = "nextPageToken,files(id,name,mimeType,size,shortcutDetails(targetId,targetMimeType))",
                ["supportsAllDrives"] = "true",
                ["includeItemsFromAllDrives"] = "true"
            };
            if (next.Length > 0) options["pageToken"] = next;
            using var res = await RemoteHttp.Get(new(new Uri(Files + "?" + Query(options)), "application/json", GetBearer: Token), null, ct).ConfigureAwait(false);
            using var doc = JsonDocument.Parse(await RemoteHttp.Bytes(res, 8 * 1024 * 1024, ct).ConfigureAwait(false));
            var data = doc.RootElement;
            static string Field(JsonElement item, string key) => item.TryGetProperty(key, out var x) ? x.GetString() ?? "" : "";
            if (data.TryGetProperty("files", out var files))
                foreach (var item in files.EnumerateArray())
                {
                    string id = Field(item, "id"), name = Field(item, "name"), type = Field(item, "mimeType");
                    if (type == "application/vnd.google-apps.shortcut" && item.TryGetProperty("shortcutDetails", out var link))
                    {
                        if (Field(link, "targetMimeType") != Folder) continue;
                        type = Folder; id = Field(link, "targetId");
                    }
                    if (!ValidId(id) || name.Length == 0) continue;
                    long.TryParse(Field(item, "size"), out long size);
                    children.Add(new(id, name, type == Folder, size));
                }
            next = Field(data, "nextPageToken");
            if (next.Length == 0) return children;
            if (!tokens.Add(next)) throw new InvalidDataException("Drive page loop");
        }
        throw new InvalidDataException("Drive page limit");
    }
    public async Task<List<Song>> Scan(string folder, IProgress<int>? progress, CancellationToken ct)
    {
        var queue = new Queue<string>(); queue.Enqueue(folder);
        var seen = new HashSet<string> { folder };
        var songs = new List<Song>();
        while (queue.TryDequeue(out var directory))
        {
            var items = await List(directory, ct).ConfigureAwait(false);
            foreach (var child in items.Where(x => x.Folder && seen.Add(x.Key)).OrderBy(x => x.Name, CloudFiles.Natural))
            {
                if (seen.Count > 500) throw new InvalidDataException("Drive folder limit");
                queue.Enqueue(child.Key);
            }
            songs.AddRange(CloudFiles.Songs(items, Origin.Drive));
            if (songs.Count > 20000) throw new InvalidDataException("Drive library limit");
            progress?.Report(songs.Count);
        }
        return songs.DistinctBy(song => song.Id).ToList();
    }
}
