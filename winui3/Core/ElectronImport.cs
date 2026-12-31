// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;
using System.Globalization;
using Microsoft.Data.Sqlite;

namespace LyricsAdapter.Core;

public static class JsonFields
{
    public static bool Flag(this JsonElement json, string name) => json.Field(name).ValueKind == JsonValueKind.True;
    public static JsonElement Field(this JsonElement json, string name) =>
        json.ValueKind == JsonValueKind.Object && json.TryGetProperty(name, out var v) ? v : default;
    public static string Str(this JsonElement json, string name) =>
        json.Field(name) is { ValueKind: JsonValueKind.String } v ? v.GetString() ?? "" : "";
    public static double Num(this JsonElement json, string name, double fallback = 0) =>
        json.Field(name) is { ValueKind: JsonValueKind.Number } v && v.TryGetDouble(out var n) && double.IsFinite(n) ? n : fallback;
    public static IEnumerable<JsonElement> Each(this JsonElement json) =>
        json.ValueKind == JsonValueKind.Array ? json.EnumerateArray() : [];
}

/// <summary>Imports local references and settings. Only the explicit migration reads remote rows. Never open
/// the Electron database with write access, even when a restore fails.</summary>
public static partial class ElectronImport
{
    public static Library Read(string electron, string roaming) => Read(electron, roaming, null, null);

    internal static Library Read(string electron, string roaming, string? stage, NativeAccountResult? accounts)
    {
        var result = new Library();
        var path = Path.Combine(electron, "state.sqlite3");
        if (!File.Exists(path)) return result;
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder
        { DataSource = path, Mode = SqliteOpenMode.ReadOnly, Pooling = false, DefaultTimeout = 3 }.ToString());
        db.Open();
        using var tx = db.BeginTransaction(deferred: true);
        using var cmd = db.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "PRAGMA user_version";
        if (Convert.ToInt32(cmd.ExecuteScalar()) != 1) throw new InvalidDataException("Electron schema");
        cmd.CommandText = """
            SELECT key,value FROM settings WHERE key IN (
                'la_library_layout','app-language','app-theme','la_bg_blur_trans','la_focus_bg_blur_radius',
                'la_focus_amll_background_enabled','la_focus_glass_expansion','la_focus_lyrics_font_size',
                'la_focus_lyrics_line_gap','la_focus_lyric_line_spacing','la_focus_inactive_lyric_blur',
                'la_focus_amll_lyrics_enabled','la_focus_enhanced_font_enabled','la_windows_taskbar_lyrics_enabled',
                'app-shortcuts','playlist-overrides','la_windows_taskbar_lyrics_placement','la_window_state',
                'la_download_path','la_lyrics_auto_match','la_online_source')
            """;
        var p = result.Options;
        var settings = new Dictionary<string, string>();
        using (var rows = cmd.ExecuteReader())
            while (rows.Read()) settings[rows.GetString(0)] = rows.GetString(1).Trim();
        bool Flag(string key, bool fallback) => bool.TryParse(settings.GetValueOrDefault(key), out bool b) ? b : fallback;
        double Number(string key, double fallback) =>
            double.TryParse(settings.GetValueOrDefault(key), NumberStyles.Float, CultureInfo.InvariantCulture, out var n)
                && double.IsFinite(n) ? n : fallback;
        p.List = settings.GetValueOrDefault("la_library_layout") == "list";
        p.English = settings.GetValueOrDefault("app-language")?.StartsWith("en", StringComparison.OrdinalIgnoreCase) == true;
        p.Light = settings.GetValueOrDefault("app-theme") is "light" or "default-light" or "brutalist";
        p.Flow = Flag("la_focus_amll_background_enabled", p.Flow);
        p.Glass = Flag("la_focus_glass_expansion", p.Glass);
        p.WordSync = Flag("la_focus_amll_lyrics_enabled", p.WordSync);
        p.EnhancedFont = Flag("la_focus_enhanced_font_enabled", p.EnhancedFont);
        p.Taskbar = Flag("la_windows_taskbar_lyrics_enabled", p.Taskbar);
        p.BlurLines = Number("la_focus_inactive_lyric_blur", p.BlurLines ? 1 : 0) > 0;
        p.Blur = (int)Math.Round(Math.Clamp(Number("la_focus_bg_blur_radius", p.Blur), 40, 80));
        p.FontSize = (int)Math.Round(Math.Clamp(Number("la_focus_lyrics_font_size", p.FontSize), 24, 48));
        double gap = Number("la_focus_lyric_line_spacing", Number("la_focus_lyrics_line_gap", p.LineGap));
        p.LineGap = (int)Math.Round(Math.Clamp(gap, 12, 48));
        p.BackdropOpacity = Number("la_bg_blur_trans", p.BackdropOpacity);
        p.AutoMatchLyrics = Flag("la_lyrics_auto_match", p.AutoMatchLyrics);
        p.DownloadDirectory = settings.GetValueOrDefault("la_download_path", "");
        p.Provider = settings.GetValueOrDefault("la_online_source", "");
        ReadPreferences(settings, p, stage, accounts);

        cmd.CommandText = "SELECT playback_json FROM workspace_state WHERE singleton=1 AND library_initialized=1";
        string json = cmd.ExecuteScalar() as string ?? "{}";
        // Keep original positions even if a file is duplicated or unsupported.
        var byPath = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var byId = new Dictionary<string, string>();
        var byIndex = new Dictionary<int, string>();
        cmd.CommandText = "SELECT track_id,record_json,position FROM tracks WHERE slot_id='local' ORDER BY position";
        using (var rows = cmd.ExecuteReader())
            while (rows.Read())
            {
                using var doc = JsonDocument.Parse(rows.GetString(1));
                var r = doc.RootElement;
                var file = r.Str("filePath").Trim();
                if (!Path.IsPathFullyQualified(file) || !CloudFiles.IsAudioPath(file)) continue;
                string id = rows.GetString(0);
                if (id.Length == 0) id = file;
                if (!byPath.TryGetValue(file, out var key))
                {
                    if (byId.ContainsKey(id)) continue;
                    byPath[file] = key = id;
                    var title = r.Str("title").Trim();
                    result.Local.Songs.Add(new Song(id, file, title.Length > 0 ? title : Path.GetFileNameWithoutExtension(file),
                        r.Str("artist").Trim(), r.Str("album").Trim(), Math.Max(0, r.Num("duration")))
                    { Size = (long)r.Num("fileSize"), Modified = (long)r.Num("lastModified"),
                        AddedAt = r.Str("addedAt"), PlayCount = (int)r.Num("playCount"), LastPlayed = r.Str("lastPlayed") });
                }
                byIndex[rows.GetInt32(2)] = key;
                byId.TryAdd(id, key);
                if (r.Str("id") is { Length: > 0 } recordId) byId.TryAdd(recordId, key);
            }
        ReadCache(result.Local, roaming);
        using var wrapper = JsonDocument.Parse(json);
        // Current Electron wraps the workspace in _json. Older releases
        // stored individual slots either as objects or as JSON strings.
        var w = Slot(wrapper.RootElement, "_json", wrapper.RootElement);
        var local = Slot(w, "localSlot", Slot(w, "local", Slot(w, "playback", Slot(w, "active", w))));
        var active = Slot(w, w.Str("activeSlotId") + "Slot", Slot(w, "active", local));
        p.Volume = active.Num("volume", local.Num("volume", .5));
        string mode = active.Str("playbackMode");
        p.Mode = (mode.Length > 0 ? mode : local.Str("playbackMode")) switch
        {
            "repeat-one" or "repeatOne" or "repeat" or "loop" or "single" => PlaybackMode.Repeat,
            "random" or "shuffle" => PlaybackMode.Random,
            _ => PlaybackMode.Order
        };
        p.Normalize();
        string selected = local.Str("currentTrackId");
        var target = byId.GetValueOrDefault(selected) ?? byPath.GetValueOrDefault(selected)
            ?? byIndex.GetValueOrDefault((int)local.Num("currentTrackIndex", -1));
        var current = result.Local.Songs.FirstOrDefault(s => s.Id == target);
        result.Select(result.Local, current ?? result.Local.Songs.FirstOrDefault());
        if (current != null)
            result.Local.Position = Math.Clamp(local.Num("currentTime"), 0, current.Duration > 0 ? current.Duration : 86400);
        RestoreView(result.Local, local);
        if (stage != null && accounts != null)
            ReadRemote(cmd, result, w, stage, accounts, roaming);
        tx.Commit();
        result.Imported = result.Local.Songs.Count > 0 || settings.Count > 0 || json != "{}";
        return result;
    }

    private static JsonElement Slot(JsonElement parent, string name, JsonElement fallback)
    {
        var slot = parent.Field(name);
        if (slot.ValueKind == JsonValueKind.Object) return slot;
        if (slot.ValueKind != JsonValueKind.String) return fallback;
        try
        {
            using var document = JsonDocument.Parse(slot.GetString()!);
            return document.RootElement.ValueKind == JsonValueKind.Object ? document.RootElement.Clone() : fallback;
        }
        catch (JsonException) { return fallback; }
    }

    private static void ReadCache(Shelf local, string roaming, string field = "songs", Dictionary<string, int>? remote = null)
    {
        var pending = remote ?? local.Songs.Select((s, i) => (s.Id, i)).ToDictionary(pair => pair.Id, pair => pair.i);
        foreach (var name in new[] { "lyrics-adapter", "lyrics-adapter-dev" })
        {
            var dir = Path.Combine(roaming, name);
            var file = new FileInfo(Path.Combine(dir, "library-index.json"));
            if (!file.Exists || file.Length > 128 * 1024 * 1024 || pending.Count == 0) continue;
            try
            {
                using var stream = file.OpenRead();
                using var doc = JsonDocument.Parse(stream);
                foreach (var item in doc.RootElement.Field(field).Each())
                {
                    if (!pending.TryGetValue(item.Str("id"), out int i)) continue;
                    var original = local.Songs[i];
                    if (remote == null && (!string.Equals(item.Str("filePath"), original.FilePath, StringComparison.OrdinalIgnoreCase)
                        || item.Num("fileSize") != original.Size || item.Num("lastModified") != original.Modified)) continue;
                    if (remote != null && (item.Str("source") != original.Remote?.Provider ||
                        original.Source == Origin.Online && item.Str("songmid") != original.Remote.Key)) continue;
                    string? cover = null;
                    var url = item.Str("coverUrl").Split('?', 2)[0];
                    if (url.StartsWith("cover://", StringComparison.Ordinal) && url.Length is > 8 and < 160)
                    {
                        var key = url[8..];
                        if (key.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or '_') && key is not "." and not "..")
                        {
                            var candidate = Path.Combine(dir, "covers", key);
                            if (File.Exists(candidate)) cover = candidate;
                        }
                    }
                    var duration = item.Num("duration", original.Duration);
                    var lines = item.Field("syncedLyrics").Each().Select(line => new Line(
                        Lyrics.Ms(line.Num("time")), 0, line.Str("text"),
                        line.Field("words").Each().Select(w => new Word(Lyrics.Ms(w.Num("time")),
                            Lyrics.Ms(w.Num("time") + w.Num("duration")), w.Str("text"))).ToArray()));
                    var timeline = Lyrics.Normalize(lines, duration);
                    if (item.Str("wordLyricsFormat") is "qrc" or "yrc" && !timeline.Any(l => l.Words.Length > 0))
                    {
                        var rich = Lyrics.Parse(item.Str("wordLyrics"), item.Str("wordLyricsFormat"), duration);
                        if (rich.Any(l => l.Words.Length > 0)) timeline = rich;
                    }
                    local.Songs[i] = original with
                    {
                        Title = item.Str("title") is { Length: > 0 } title ? title : original.Title,
                        Artist = item.Str("artist") is { Length: > 0 } artist ? artist : original.Artist,
                        Album = item.Str("album") is { Length: > 0 } album ? album : original.Album,
                        Duration = duration,
                        Cover = cover,
                        CachedLyrics = timeline.Length > 0 ? timeline : Lyrics.Parse(item.Str("lyrics"), "lrc", duration)
                    };
                    pending.Remove(item.Str("id"));
                }
            }
            catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
            {
                Paths.Log("optional Electron cache", ex);
            }
        }
    }
}
