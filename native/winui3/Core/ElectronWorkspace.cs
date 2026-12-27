// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Data.Sqlite;
using System.Text.Json;

namespace LyricsAdapter.Core;

public static partial class ElectronImport
{
    private static void RestoreView(Shelf shelf, JsonElement slot)
    {
        shelf.Scroll = Math.Max(0, slot.Num("scrollPosition"));
        if (slot.Str("filterType") is "album" or "artist")
        {
            shelf.Group = slot.Str("filterType");
            shelf.Category = slot.Str("categorySelection");
        }
    }

    private static void ReadPreferences(Dictionary<string, string> settings, Preferences p, string? stage, NativeAccountResult? accounts)
    {
        JsonElement Object(string key)
        {
            if (!settings.TryGetValue(key, out var value)) return default;
            try
            {
                using var doc = JsonDocument.Parse(value);
                if (doc.RootElement.ValueKind == JsonValueKind.Object) return doc.RootElement.Clone();
            }
            catch (JsonException) { }
            return default;
        }
        var window = Object("la_window_state");
        if (window.Num("width") is > 0 and <= 32768 && window.Num("height") is > 0 and <= 32768)
        {
            p.WindowWidth = (int)window.Num("width");
            p.WindowHeight = (int)window.Num("height");
            p.Maximized = window.Flag("maximized");
        }
        var placement = Object("la_windows_taskbar_lyrics_placement");
        if (placement.Str("mode") == "manual" && placement.Num("position", -1) is >= 0 and <= 1)
        {
            p.TaskbarPlacement = "manual";
            p.TaskbarPosition = placement.Num("position");
        }
        var bindings = Object("app-shortcuts");
        if (bindings.ValueKind == JsonValueKind.Object)
            foreach (var item in bindings.EnumerateObject())
            {
                if (item.Value.Field("currentKey").ValueKind != JsonValueKind.String) continue;
                string key = item.Value.Str("currentKey");
                if (key == item.Value.Str("defaultKey") && key.Length > 0) continue;
                p.Bindings[item.Name] = key.Replace("CmdOrCtrl+", "Ctrl+").Replace("Option+", "Alt+")
                    .Replace("Backquote", "Grave").Replace("Arrow", "");
            }
        var overrides = Object("playlist-overrides");
        if (overrides.ValueKind != JsonValueKind.Object) return;
        foreach (var item in overrides.EnumerateObject())
        {
            if (accounts == null || !accounts.ImportedPlugins.Contains(item.Name.Split(':', 2)[0])) continue;
            var id = "provider:" + item.Name;
            if (item.Value.Flag("hidden")) p.HiddenPlaylists.Add(id);
            if (item.Value.Str("name") is { Length: > 0 } name) p.PlaylistNames[id] = name;
            var url = item.Value.Str("coverUrl");
            int comma = url.IndexOf(',');
            if (stage == null || !url.StartsWith("data:image/", StringComparison.OrdinalIgnoreCase) ||
                comma < 0 || !url[..comma].EndsWith(";base64", StringComparison.OrdinalIgnoreCase)) continue;
            try { p.PlaylistCovers[id] = SaveImage(stage, Convert.FromBase64String(url[(comma + 1)..])); }
            catch (FormatException) { }
        }
    }

    internal static string SaveImage(string stage, byte[] data)
    {
        var file = "import-" + Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(data)) + ".cover";
        var dir = Directory.CreateDirectory(Path.Combine(stage, "Covers"));
        var dest = Path.Combine(dir.FullName, file);
        if (!File.Exists(dest)) File.WriteAllBytes(dest, data);
        return Paths.Cache(file);
    }

    private static void ReadRemote(SqliteCommand cmd, Library lib, JsonElement workspace, string stage,
        NativeAccountResult accounts, string roaming)
    {
        var dav = accounts.ImportedDav ? new SecretStore(stage).Read<WebDavAccount>("dav") : null;
        Shelf? active = null;
        foreach (var slot in new[] { "cloud", "online", "playlist" })
        {
            var state = Slot(workspace, slot + "Slot", Slot(workspace, slot, default));
            var indices = new Dictionary<Shelf, Dictionary<string, int>>();
            var ids = new Dictionary<string, int>();
            cmd.CommandText = "SELECT position, track_id, record_json FROM tracks WHERE slot_id=$slot ORDER BY position";
            cmd.Parameters.Clear();
            cmd.Parameters.AddWithValue("$slot", slot);
            using var rows = cmd.ExecuteReader();
            while (rows.Read())
            {
                using var doc = JsonDocument.Parse(rows.GetString(2));
                var r = doc.RootElement;
                string provider = r.Str("source"), key, id;
                Shelf shelf;
                Origin origin;
                string? lyric = null;
                if (slot == "cloud")
                {
                    if (provider == "webdav" && dav != null)
                    {
                        var root = WebDav.Root(dav.Address);
                        var segments = r.Str("webdavPath").Split('/', StringSplitOptions.RemoveEmptyEntries);
                        if (segments.Length == 0 || segments.Any(s => s is "." or ".." || s.Contains('\\'))) continue;
                        key = root.AbsoluteUri + string.Join('/', segments.Select(Uri.EscapeDataString));
                        shelf = lib.WebDav;
                        origin = Origin.WebDav;
                    }
                    else if (provider == "gdrive" && accounts.ImportedDrive && Drive.ValidId(r.Str("gdriveFileId")))
                    {
                        key = r.Str("gdriveFileId");
                        if (Drive.ValidId(r.Str("gdriveLrcFileId"))) lyric = r.Str("gdriveLrcFileId");
                        shelf = lib.GoogleDrive;
                        origin = Origin.Drive;
                    }
                    else continue; // Do not bind the old library to a different account.
                    id = provider + ":" + key;
                }
                else
                {
                    key = r.Str("songmid");
                    if (key.Length == 0 || provider.Length == 0 || !accounts.ImportedPlugins.Contains(provider)) continue;
                    shelf = slot == "online" ? lib.Online : lib.PlaylistQueue;
                    id = "online:" + provider + ":" + key;
                    origin = Origin.Online;
                }
                var file = r.Str("fileName");
                var title = r.Str("title");
                if (title.Length == 0) title = file.Length > 0 ? Path.GetFileNameWithoutExtension(file) : key;
                if (!ids.TryGetValue(id, out var index))
                {
                    ids[id] = index = shelf.Songs.Count;
                    shelf.Loaded = true;
                    shelf.Songs.Add(new Song(id, file, title, r.Str("artist"), r.Str("album"), r.Num("duration"), Source: origin)
                    {
                        Remote = new(provider, key, LyricsKey: lyric, LyricsType: lyric == null ? null : "lrc"),
                        Size = (long)r.Num("fileSize"), Modified = (long)r.Num("lastModified"),
                        AddedAt = r.Str("addedAt"), PlayCount = (int)r.Num("playCount"), LastPlayed = r.Str("lastPlayed")
                    });
                }
                if (!indices.TryGetValue(shelf, out var map)) indices[shelf] = map = [];
                map[rows.GetString(1)] = index;
                if (rows.GetInt32(0) == state.Num("currentTrackIndex", -1))
                {
                    shelf.CurrentId = id;
                    shelf.Position = Math.Max(0, state.Num("currentTime"));
                    if (workspace.Str("activeSlotId") == slot) active = shelf;
                }
            }
            foreach (var (shelf, map) in indices)
            {
                RestoreView(shelf, state);
                ReadCache(shelf, roaming, slot + "Songs", map);
            }
        }
        if (active != null)
        {
            lib.Select(active, active.Current, resume: true);
            if (active != lib.PlaylistQueue) lib.View = active;
        }
    }
}
