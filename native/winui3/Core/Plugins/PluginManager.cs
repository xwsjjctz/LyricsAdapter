// SPDX-License-Identifier: GPL-3.0-only
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LyricsAdapter.Core;

public record PluginInfo(string Id, string Name, string Version, string Main, string[] Capabilities, bool RequiresCookie,
    JsonElement Manifest, string Digest, bool Enabled)
{
    public bool Music => Capabilities.Contains("search") && Capabilities.Contains("stream");
    // The two original sources predate the explicit playlists capability.
    public bool SupportsPlaylists => (!Platform || Music) && (Id is "qq" or "netease" || Capabilities.Contains("playlists"));
    public bool Platform => Manifest.TryGetProperty("manifestVersion", out _);
    public IEnumerable<string> Translators => Platform ? Manifest.GetProperty("contributes").GetProperty("providers").EnumerateArray()
        .Where(p => p.GetProperty("type").GetString() == "lyrics.translation").Select(p => p.GetProperty("id").GetString()!) : [];
}
public record Package(PluginInfo Info, byte[] Source);
public record CatalogItem(string Id, string Name, string? Version, string? Description, string? Kind = null);

public sealed class PluginManager : IDisposable
{
    internal sealed record Data(Dictionary<string, string> Secrets, Dictionary<string, string> Settings);
    private sealed class Slot(PluginInfo info)
    {
        public readonly string Session = Guid.NewGuid().ToString("N");
        public PluginInfo Info = info;
        public readonly SemaphoreSlim Service = new(1, 1);
        public PluginGuest? Guest;
        public void Stop() { Guest?.Dispose(); Guest = null; }
    }
    private readonly string root;
    private readonly SecretStore store;
    private readonly Dictionary<string, Slot> slots = [];
    private readonly SemaphoreSlim available = new(4, 4);
    private readonly object gate = new();
    private bool disposed;
    public static bool Available => !Paths.Preview && PluginGuest.Available;
    private static readonly HashSet<string> Actions = ["searchMusic","getRecommendedSongs","getSongDetails","getLyrics",
        "getPlaylists","getPlaylistSongs","validateCookie","stream","action","translate","clearTranslation","load","configuration"];
    private const int ManifestLimit = 64 * 1024, CodeLimit = 20 * 1024 * 1024, PackageLimit = 24 * 1024 * 1024;
    internal static bool ValidId(string id) => Regex.IsMatch(id, @"\A[a-z][a-z0-9-]{0,63}\z");
    private static string Hash(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));
    private string Entry(PluginInfo plugin) => Path.Combine(root, "pkg_" + plugin.Id + "_" + plugin.Digest + ".cjs");
    private string Cache(string id) => Path.Combine(root, "cache_" + id);
    public PluginManager(string directory)
    {
        root = Path.Combine(directory, "Plugins");
        store = new(directory);
        foreach (var info in store.Read<PluginInfo[]>("approved") ?? [])
        {
            if (!ValidId(info.Id) || !Regex.IsMatch(info.Digest, @"\A[a-f0-9]{64}\z")) throw new InvalidDataException("Approval");
            slots.Add(info.Id, new Slot(info));
        }
    }
    public PluginInfo[] Installed { get { lock (gate) return slots.Values.Select(s => s.Info).ToArray(); } }
    public string Session(string id)
    {
        lock (gate) return !disposed && slots.TryGetValue(id, out var slot) && slot.Info.Enabled
            ? slot.Session : throw new UnauthorizedAccessException();
    }
    public bool IsCurrent(RemoteSource? source)
    {
        lock (gate) return !disposed && source != null && slots.TryGetValue(source.Provider, out var slot) &&
            slot.Info.Enabled && slot.Session == source.Connection;
    }
    public bool HasSecret(string id, string key)
    {
        lock (gate) return slots.ContainsKey(id) && Load(id).Secrets.TryGetValue(key, out var value) && value.Length > 0;
    }
    public bool CanLoadPlaylists(PluginInfo plugin) =>
        plugin.Enabled && plugin.SupportsPlaylists && HasSecret(plugin.Id, "cookie");
    private Data Load(string id) => store.Read<Data>("plugin-" + id) ?? new([], []);
    private static void CheckDirectory(string dir)
    {
        if ((File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) throw new IOException("Linked directory");
    }
    private static byte[] Read(string path, int limit)
    {
        CheckDirectory(path);
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (file.Length < 1 || file.Length > limit) throw new InvalidDataException("Package size");
        byte[] data = new byte[file.Length]; file.ReadExactly(data); return data;
    }
    // Electron's plugin directory is only enumerated and read. Never execute
    // code from that location or reuse its plugin credentials.
    public static IEnumerable<(string Id, string Version, string Directory)> Discover(string directory)
    {
        if (!Directory.Exists(directory)) yield break;
        CheckDirectory(directory);
        foreach (string dir in Directory.EnumerateDirectories(directory).Take(128))
        {
            string? id, version;
            try
            {
                CheckDirectory(dir);
                using var doc = JsonDocument.Parse(Read(Path.Combine(dir, "manifest.json"), ManifestLimit));
                id = doc.RootElement.GetProperty("id").GetString();
                version = doc.RootElement.GetProperty("version").GetString();
            }
            catch (Exception ex) when (ex is not OutOfMemoryException) { continue; }
            if (id != null && ValidId(id) && id == Path.GetFileName(dir) && version is { Length: > 0 and < 100 })
                yield return (id, version, dir);
        }
    }
    private static async Task<JsonElement> Inspect(PluginRequest request, CancellationToken ct, bool package = false)
    {
        using var runtime = await PluginGuest.OpenRuntime(ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        using var guest = new PluginGuest(runtime);
        var result = await guest.Exchange(request, (package ? 34 : 8) * 1024 * 1024, package ? 105 : 45, ct).ConfigureAwait(false);
        return result.GetProperty("data");
    }
    public static async Task<CatalogItem[]> Catalog(CancellationToken ct)
    {
        var result = await Inspect(new("catalog"), ct).ConfigureAwait(false);
        return result.Deserialize(PluginJson.Default.CatalogItemArray) ?? [];
    }
    public static async Task<Package> Official(string id, CancellationToken ct)
    {
        var result = await Inspect(new("package", [id]), ct, true).ConfigureAwait(false);
        return await InspectPackage(result.GetBytesFromBase64(), ct).ConfigureAwait(false);
    }
    public static async Task<Package> Local(string path, CancellationToken ct)
    {
        if (Directory.Exists(path))
        {
            CheckDirectory(path);
            using var doc = JsonDocument.Parse(Read(Path.Combine(path, "manifest.json"), ManifestLimit));
            var manifest = doc.RootElement;
            string file = manifest.GetProperty("main").GetString() ?? "";
            if (!Regex.IsMatch(file, @"\A[a-zA-Z0-9_.-]{1,250}\.cjs\z")) throw new InvalidDataException("Plugin entry");
            return await Validate(manifest, Read(Path.Combine(path, file), CodeLimit), ct).ConfigureAwait(false);
        }
        if (!path.EndsWith(".laplugin", StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Plugin file");
        return await InspectPackage(Read(path, PackageLimit), ct).ConfigureAwait(false);
    }
    private static async Task<Package> InspectPackage(byte[] bytes, CancellationToken ct)
    {
        if (bytes.Length > PackageLimit) throw new InvalidDataException("Plugin file");
        using var doc = JsonDocument.Parse(bytes);
        var root = doc.RootElement;
        var source = new UTF8Encoding(false, true).GetBytes(root.GetProperty("code").GetString() ?? "");
        if (Hash(source) != root.GetProperty("sha256").GetString()) throw new InvalidDataException("Plugin checksum");
        return await Validate(root.GetProperty("manifest"), source, ct).ConfigureAwait(false);
    }
    private static async Task<Package> Validate(JsonElement manifest, byte[] source, CancellationToken ct)
    {
        ValidateContent(manifest, source);
        var m = await Inspect(new("inspect", Manifest: manifest), ct).ConfigureAwait(false);
        return InspectedPackage(manifest, source, m, true);
    }
    internal static void ValidateContent(JsonElement manifest, byte[] source)
    {
        if (Encoding.UTF8.GetByteCount(manifest.GetRawText()) > ManifestLimit || source.Length is 0 or > CodeLimit ||
            source.Contains((byte)0)) throw new InvalidDataException("Package content");
        _ = new UTF8Encoding(false, true).GetCharCount(source);
    }
    // The guest and the Electron migration process share the manifest validator.
    internal static Package InspectedPackage(JsonElement manifest, byte[] source, JsonElement m, bool enabled)
    {
        var info = new PluginInfo(m.GetProperty("id").GetString()!, m.GetProperty("name").GetString()!, m.GetProperty("version").GetString()!,
            m.GetProperty("main").GetString()!, m.GetProperty("capabilities").Deserialize(PluginJson.Default.StringArray) ?? [],
            m.GetProperty("requiresCookie").GetBoolean(), manifest.Clone(), Hash(source), enabled);
        if (!ValidId(info.Id) || info.Name.Length > 256 || info.Id is "webdav" or "gdrive" or "local")
            throw new InvalidDataException("Plugin id");
        return new Package(info, source);
    }
    public void Install(Package package)
    {
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            var info = package.Info;
            if (!ValidId(info.Id) || info.Digest != Hash(package.Source)) throw new InvalidDataException("Plugin changed");
            Directory.CreateDirectory(root); CheckDirectory(root);
            string file = Entry(info);
            if (!File.Exists(file))
            {
                using var output = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                output.Write(package.Source);
            }
            if (Hash(Read(file, CodeLimit)) != info.Digest) throw new InvalidDataException("Plugin changed");
            var old = slots.GetValueOrDefault(info.Id);
            store.Write("approved", Installed.Where(x => x.Id != info.Id).Append(info).ToArray());
            old?.Stop(); slots[info.Id] = new(info);
            if (old != null && old.Info.Digest != info.Digest) File.Delete(Entry(old.Info));
        }
    }
    public void SetEnabled(string id, bool enabled)
    {
        lock (gate)
        {
            var slot = slots[id];
            var updated = slot.Info with { Enabled = enabled };
            store.Write("approved", Installed.Select(x => x.Id == id ? updated : x).ToArray());
            slot.Stop(); slots[id] = new(updated);
        }
    }
    public void Uninstall(string id)
    {
        lock (gate)
        {
            var slot = slots[id];
            store.Write("approved", Installed.Where(x => x.Id != id).ToArray());
            slot.Stop(); slots.Remove(id);
            store.Forget("plugin-" + id);
            CheckDirectory(root);
            File.Delete(Entry(slot.Info));
            ClearCache(id);
        }
    }
    public void ClearCache(string id)
    {
        if (!ValidId(id)) throw new InvalidDataException("Plugin id");
        lock (gate)
        {
            if (slots.TryGetValue(id, out var slot)) slot.Stop();
            string dir = Cache(id);
            if (!Directory.Exists(dir)) return;
            CheckDirectory(root); CheckDirectory(dir);
            foreach (string file in Directory.EnumerateFiles(dir, "*.json"))
            {
                CheckDirectory(file);
                File.Delete(file);
            }
        }
    }
    public void Credentials(string id, Dictionary<string, string> changes)
    {
        lock (gate)
        {
            var slot = slots[id]; var data = Load(id);
            foreach (var (key, value) in changes)
            {
                if (value.Length > 65536) throw new InvalidDataException("Credential");
                if (value.Length == 0) data.Secrets.Remove(key); else data.Secrets[key] = value;
            }
            store.Write("plugin-" + id, data);
            slot.Stop(); slots[id] = new(slot.Info);
        }
    }
    private async Task<(PluginGuest Guest, Data Before)> Start(Slot slot, string entry, string cache, CancellationToken ct)
    {
        var info = slot.Info;
        void CheckApproval()
        {
            ct.ThrowIfCancellationRequested();
            if (disposed || slots.GetValueOrDefault(info.Id) != slot) throw new OperationCanceledException();
        }
        lock (gate)
        {
            CheckApproval();
            if (slot.Guest is { Alive: true } running)
            {
                CheckDirectory(root); CheckDirectory(cache);
                return (running, Load(info.Id));
            }
            slot.Stop();
        }
        // Do not hold the manager lock over a download. Approvals, credentials
        // or the package itself may have changed while this request was waiting.
        using var runtime = await PluginGuest.OpenRuntime(ct).ConfigureAwait(false);
        lock (gate)
        {
            CheckApproval();
            CheckDirectory(root);
            Directory.CreateDirectory(cache); CheckDirectory(cache);
            if (Hash(Read(entry, CodeLimit)) != info.Digest) throw new InvalidDataException("Plugin changed");
            var before = Load(info.Id);
            slot.Guest = new PluginGuest(runtime, entry, cache);
            return (slot.Guest, before);
        }
    }
    public async Task<JsonElement> Call(string id, string op, object[] args, CancellationToken ct, string? session = null)
    {
        if (!Actions.Contains(op)) throw new InvalidDataException("Unsupported plugin call");
        Slot slot;
        lock (gate)
        {
            if (disposed || !slots.TryGetValue(id, out slot!) || !slot.Info.Enabled) throw new UnauthorizedAccessException();
            if (session != null && slot.Session != session) throw new OperationCanceledException("Plugin account changed");
            if ((op is "getPlaylists" or "getPlaylistSongs") && !CanLoadPlaylists(slot.Info))
                throw new UnauthorizedAccessException();
        }
        await slot.Service.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            await available.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                var info = slot.Info;
                var entry = Entry(info);
                var cache = Cache(id);
                var (proc, before) = await Start(slot, entry, cache, ct).ConfigureAwait(false);
                var request = new PluginRequest(op, args, info.Manifest, entry, cache, info.Digest, before.Secrets, before.Settings);
                var result = await proc.Exchange(request, 8 * 1024 * 1024, op == "translate" ? 190 : 45, ct).ConfigureAwait(false);
                var after = new Data(result.GetProperty("secrets").Deserialize(PluginJson.Default.StringMap) ?? [],
                    result.GetProperty("settings").Deserialize(PluginJson.Default.StringMap) ?? []);
                static bool Same(Dictionary<string, string> a, Dictionary<string, string> b) =>
                    a.Count == b.Count && a.All(x => x.Value == b.GetValueOrDefault(x.Key));
                lock (gate)
                {
                    ct.ThrowIfCancellationRequested();
                    if (disposed || slots.GetValueOrDefault(id) != slot || slot.Guest != proc) throw new OperationCanceledException();
                    if (!Same(before.Secrets, after.Secrets) || !Same(before.Settings, after.Settings))
                        store.Write("plugin-" + id, after);
                    if (op == "configuration" && args.Length != 0)
                    {
                        slot.Stop();
                        slots[id] = new(slot.Info);
                    }
                }
                return result.GetProperty("data");
            }
            catch { lock (gate) slot.Stop(); throw; }
            finally { available.Release(); }
        }
        finally { slot.Service.Release(); }
    }
    public void Dispose()
    {
        lock (gate)
        {
            disposed = true;
            foreach (var slot in slots.Values) slot.Stop();
        }
    }
}
