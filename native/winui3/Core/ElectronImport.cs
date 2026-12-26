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

/// <summary>Imports only local references and presentation settings. Never open
/// the Electron database with write access, even when a restore fails.</summary>
public static class ElectronImport
{
    public static Library Read(string electron, string roaming)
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
        cmd.CommandText = "SELECT key,value FROM settings WHERE key IN ('la_library_layout','app-language','app-theme','la_bg_blur_trans','la_focus_amll_background_enabled','la_focus_glass_expansion','la_focus_lyrics_font_size','la_focus_lyrics_line_gap','la_windows_taskbar_lyrics_enabled')";
        var p = result.Options;
        using (var rows = cmd.ExecuteReader())
            while (rows.Read())
            {
                var value = rows.GetString(1);
                switch (rows.GetString(0))
                {
                    case "la_library_layout": p.List = value == "list"; break;
                    case "app-language": p.English = value.StartsWith("en", StringComparison.OrdinalIgnoreCase); break;
                    case "app-theme": p.Light = value == "light"; break;
                    case "la_focus_amll_background_enabled": p.Flow = value == "true"; break;
                    case "la_focus_glass_expansion": p.Glass = value != "false"; break;
                    case "la_focus_lyrics_font_size" when int.TryParse(value, out int font): p.FontSize = font; break;
                    case "la_focus_lyrics_line_gap" when int.TryParse(value, out int gap): p.LineGap = gap; break;
                    case "la_bg_blur_trans" when double.TryParse(value, CultureInfo.InvariantCulture, out double alpha): p.BackdropOpacity = alpha; break;
                    case "la_windows_taskbar_lyrics_enabled": p.Taskbar = value == "true"; break;
                }
            }

        cmd.CommandText = "SELECT playback_json FROM workspace_state WHERE singleton=1 AND library_initialized=1";
        string json = cmd.ExecuteScalar() as string ?? "{}";
        cmd.CommandText = "SELECT track_id,record_json FROM tracks WHERE slot_id='local' ORDER BY position";
        using (var rows = cmd.ExecuteReader())
            while (rows.Read())
            {
                using var doc = JsonDocument.Parse(rows.GetString(1));
                var r = doc.RootElement;
                var file = r.Str("filePath");
                if (!Path.IsPathFullyQualified(file)) continue;
                result.Local.Songs.Add(new Song(rows.GetString(0), file, Path.GetFileNameWithoutExtension(file), "", "", 0)
                { Size = (long)r.Num("fileSize"), Modified = (long)r.Num("lastModified") });
            }
        tx.Commit();
        ReadCache(result.Local, roaming);
        using var wrapper = JsonDocument.Parse(json);
        using var playback = JsonDocument.Parse(wrapper.RootElement.Str("_json") is { Length: > 0 } nested ? nested : json);
        var w = playback.RootElement;
        var local = w.Field("localSlot");
        var active = w.Field(w.Str("activeSlotId") + "Slot");
        p.Volume = active.Num("volume", local.Num("volume", .5));
        p.Mode = active.Str("playbackMode") switch { "repeat" or "loop" or "single" => PlaybackMode.Repeat, "random" or "shuffle" => PlaybackMode.Random, _ => PlaybackMode.Order };
        p.Normalize();
        int index = (int)local.Num("currentTrackIndex");
        var current = result.Local.Songs.ElementAtOrDefault(index) ?? result.Local.Songs.FirstOrDefault();
        result.Select(result.Local, current);
        result.Local.Position = Math.Clamp(local.Num("currentTime"), 0, current?.Duration is > 0 ? current.Duration : 86400);
        result.Local.Scroll = Math.Max(0, local.Num("scrollPosition"));
        result.Imported = true;
        return result;
    }

    private static void ReadCache(Shelf local, string roaming)
    {
        var pending = local.Songs.Select((s, i) => (s.Id, i)).ToDictionary(pair => pair.Id, pair => pair.i);
        foreach (var name in new[] { "lyrics-adapter", "lyrics-adapter-dev" })
        {
            var dir = Path.Combine(roaming, name);
            var file = new FileInfo(Path.Combine(dir, "library-index.json"));
            if (!file.Exists || file.Length > 128 * 1024 * 1024 || pending.Count == 0) continue;
            try
            {
                using var stream = file.OpenRead();
                using var doc = JsonDocument.Parse(stream);
                foreach (var item in doc.RootElement.Field("songs").Each())
                {
                    if (!pending.TryGetValue(item.Str("id"), out int i)) continue;
                    var original = local.Songs[i];
                    if (!string.Equals(item.Str("filePath"), original.FilePath, StringComparison.OrdinalIgnoreCase)
                        || item.Num("fileSize") != original.Size || item.Num("lastModified") != original.Modified) continue;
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
                    var duration = item.Num("duration");
                    var lines = item.Field("syncedLyrics").Each().Select(line => new Line(
                        Lyrics.Ms(line.Num("time")), 0, line.Str("text"),
                        line.Field("words").Each().Select(w => new Word(Lyrics.Ms(w.Num("time")),
                            Lyrics.Ms(w.Num("time") + w.Num("duration")), w.Str("text"))).ToArray()));
                    var timeline = Lyrics.Normalize(lines, duration);
                    local.Songs[i] = original with
                    {
                        Title = item.Str("title") is { Length: > 0 } title ? title : original.Title,
                        Artist = item.Str("artist"),
                        Album = item.Str("album"),
                        Duration = duration,
                        Cover = cover,
                        CachedLyrics = timeline.Length > 0 ? timeline : Lyrics.Parse(item.Str("lyrics"), "lrc", duration)
                    };
                    pending.Remove(original.Id);
                }
            }
            catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
            {
                Paths.Log("optional Electron cache", ex);
            }
        }
    }
}
