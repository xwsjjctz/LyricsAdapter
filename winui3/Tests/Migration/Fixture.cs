// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.Data.Sqlite;
using System.Text.Json;

internal sealed class Fixture(string root)
{
    public string Root => root;
    public Guid Id { get; } = Guid.NewGuid();
    public string Backup => ProfileMigration.Backup(root, Id);
    public string Source => Path.Combine(Backup, "Electron", "state.sqlite3");
    public string Previous => Path.Combine(Backup, "WinUI");
    public string Database => Path.Combine(root, "library.sqlite");
    public string Marker => Path.Combine(root, ProfileMigration.Completion);
    public string SharedFile => root + "-shared.M4A";

    public void SeedNative()
    {
        using var store = new Store(root);
        var lib = store.Load(seedLocal: false);
        var edited = new Song("win", SharedFile, "Edited title", "Artist", "Album", 70) { AdvanceMs = -110 };
        var exclusive = new Song("collision", root + "-native.flac", "Native", "", "", 30);
        lib.Local.Songs.AddRange([edited, exclusive]);
        var playlist = new Shelf { Id = "playlist:win", Name = "Favorites", CurrentId = edited.Id, Position = 7 };
        playlist.Songs.AddRange([exclusive, edited]);
        lib.Playlists.Add(playlist);
        lib.Select(lib.Local, exclusive);
        lib.Options.CheckAutomatically = false;
        lib.Options.Taskbar = false;
        lib.Options.Quality = "m4a";
        lib.Options.Bindings["native"] = "F11";
        lib.Options.HiddenPlaylists.Add(playlist.Id);
        lib.DirtyTracks = true;
        store.Save(lib);
        File.WriteAllText(Path.Combine(root, "native.txt"), "keep");
    }

    // Mirror Electron's SQLite v1 records. The application stores cached
    // titles, covers and synchronized lyrics separately from its track IDs.
    public void SeedElectron(string active, bool invalid = false, bool? taskbar = null, bool includeLyricSettings = true)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Source)!);
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder
            { DataSource = Source, Pooling = false }.ToString());
        db.Open();
        void Insert(string sql, params object[] values)
        {
            using var command = db.CreateCommand();
            command.CommandText = sql;
            for (int i = 0; i < values.Length; ++i) command.Parameters.AddWithValue("$" + i, values[i]);
            command.ExecuteNonQuery();
        }
        Insert("""
            PRAGMA user_version=1;
            CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
            CREATE TABLE workspace_state(singleton INTEGER PRIMARY KEY, library_initialized INTEGER, revision INTEGER, playback_json TEXT);
            CREATE TABLE tracks(slot_id TEXT, position INTEGER, track_id TEXT, record_json TEXT, PRIMARY KEY(slot_id, position));
            """);
        if (invalid) { Insert("PRAGMA user_version=99"); return; }
        void Add(string slot, int i, string id, object record) =>
            Insert("INSERT INTO tracks VALUES($0,$1,$2,$3)", slot, i, id, JsonSerializer.Serialize(record));
        var shared = new { id = "incoming", filePath = SharedFile, fileSize = 100, lastModified = 123,
            addedAt = "2026-01-01", lastPlayed = "2026-01-03", playCount = 17 };
        Add("local", 0, "invalid", new { id = "invalid", filePath = root + ".txt" });
        Add("local", 1, shared.id, shared);
        Add("local", 2, "duplicate", shared with { id = "duplicate", filePath = SharedFile.ToLowerInvariant() });
        Add("local", 3, "collision", new { id = "collision", filePath = root + "-new.mp3" });
        Add("cloud", 0, "dav", new { id = "dav", source = "webdav", webdavPath = "/A B/cloud.m4a", fileName = "cloud.m4a" });
        Add("cloud", 1, "unsafe", new { id = "unsafe", source = "webdav", webdavPath = "../bad.mp3" });
        Add("cloud", 2, "drive", new { id = "drive", source = "gdrive", gdriveFileId = "file-id", gdriveLrcFileId = "lrc-id" });
        var online = new { id = "history", source = "qq", songmid = "one" };
        Add("online", 0, "unknown", online with { id = "unknown", source = "unknown" });
        Add("online", 1, online.id, online);
        Add("online", 2, "again", online with { id = "again" });
        Add("playlist", 0, online.id, online);
        Add("playlist", 1, "queue", online with { id = "queue", songmid = "two" });

        var workspace = new
        {
            activeSlotId = active,
            localSlot = new { currentTrackIndex = 2, currentTime = 23.5, filterType = "album",
                categorySelection = "Album", scrollPosition = 40, volume = .75, playbackMode = "random" },
            cloudSlot = new { currentTrackIndex = 2, currentTime = 4, scrollPosition = 60 },
            onlineSlot = new { currentTrackIndex = 2, currentTime = 5, scrollPosition = 70 },
            playlistSlot = new { currentTrackIndex = 1, currentTime = 6, volume = .35, playbackMode = "repeat-one" }
        };
        Insert("INSERT INTO workspace_state VALUES(1,1,0,$0)", JsonSerializer.Serialize(new { _json = JsonSerializer.Serialize(workspace) }));
        var settings = new Dictionary<string, string>
        {
            ["app-language"] = "en", ["app-theme"] = "light", ["la_library_layout"] = "list",
            ["la_window_state"] = """{"width":385,"height":800,"maximized":true}""",
            ["la_lyrics_auto_match"] = "false", ["la_download_path"] = root + "-downloads",
            ["la_windows_taskbar_lyrics_placement"] = """{"mode":"manual","position":0.45}""",
            ["app-shortcuts"] = """{"next":{"currentKey":"CmdOrCtrl+ArrowRight","defaultKey":"F1"}}""",
            ["playlist-overrides"] = """{"qq:81":{"hidden":true,"name":"Favorites"}}"""
        };
        if (includeLyricSettings)
        {
            settings["la_focus_lyrics_font_size"] = "31";
            settings["la_focus_lyric_line_spacing"] = "17";
        }
        if (taskbar.HasValue) settings["la_windows_taskbar_lyrics_enabled"] = taskbar.Value ? "true" : "false";
        foreach (var (key, value) in settings) Insert("INSERT INTO settings VALUES($0,$1,0)", key, value);

        var cache = Path.Combine(Backup, "lyrics-adapter");
        Directory.CreateDirectory(Path.Combine(cache, "covers"));
        File.WriteAllText(Path.Combine(cache, "covers", "test.cover"), "fixture image");
        File.WriteAllText(Path.Combine(cache, "library-index.json"), JsonSerializer.Serialize(new
        {
            songs = new[] { new { shared.id, shared.filePath, shared.fileSize, shared.lastModified, title = "Original",
                album = "Album", duration = 70, coverUrl = "cover://test.cover?123",
                syncedLyrics = new[] { new { text = "甲", time = 1, words = new[] { new { time = 1, duration = .5, text = "甲" } } } } } },
            onlineSongs = new[] { new { online.id, online.source, online.songmid, title = "Online", duration = 80 } }
        }));
        var development = Directory.CreateDirectory(Path.Combine(Backup, "lyrics-adapter-dev"));
        File.WriteAllText(Path.Combine(development.FullName, "library-index.json"), JsonSerializer.Serialize(new
        {
            onlineSongs = new[] { new { online.id, online.source, online.songmid, title = "Stale development data" } }
        }));
    }

    public void Apply()
    {
        using var guard = ProfileMigration.Enter(root, true);
        using var stream = new MemoryStream(JsonSerializer.SerializeToUtf8Bytes(new
            { version = 1, id = Id.ToString("N"), accounts = AccountChecks.Snapshot(enable: true) }));
        ProfileMigration.Apply(root, stream);
    }
}
