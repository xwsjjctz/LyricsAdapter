// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Data.Sqlite;
using System.Text.Json;

namespace LyricsAdapter.Core;

public static class Paths
{
    public static readonly bool Preview = Environment.GetCommandLineArgs().Skip(1).Contains("--preview", StringComparer.OrdinalIgnoreCase);
    public static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LyricsAdapter.WinUI3");
    public static readonly string Electron = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".la");
    public static readonly string Roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
    public static string Cache(string file) => Path.Combine(Root, "Covers", file);
    public static void Log(string action, Exception ex)
    {
        if (Preview) return;
        try
        {
            Directory.CreateDirectory(Root);
            var path = Path.Combine(Root, "diagnostics.log");
            if (new FileInfo(path) is { Exists: true, Length: > 2_000_000 }) File.Move(path, path + ".previous", true);
            // Never write request URIs, plugin output, account details or lyrics.
            File.AppendAllText(path, $"{DateTime.UtcNow:o} {action} {ex.GetType().Name} 0x{ex.HResult:X} {ex.StackTrace}\n");
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}

public sealed class Store : IDisposable
{
    private readonly SqliteConnection db;
    internal record RemoteRow(Song Track, RemoteSource Source);
    internal record Route(string Id, string Name, string? Current, double Position, double Scroll, string Search, string Group, string Category, string[]? Items);
    private Dictionary<string, Song[]> persisted = [];
    internal record State(Preferences Options, string Active, string View, Route[] Routes, bool Imported);
    public Store(string root)
    {
        Directory.CreateDirectory(root);
        db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Path.Combine(root, "library.sqlite"), Pooling = false }.ToString());
        db.Open();
    }
    private SqliteCommand Command(string sql, SqliteTransaction? tx = null)
    {
        var c = db.CreateCommand();
        c.CommandText = sql;
        c.Transaction = tx;
        return c;
    }
    public Library Load(bool seedLocal = true)
    {
        using var version = Command("PRAGMA user_version");
        var v = Convert.ToInt32(version.ExecuteScalar());
        if (v == 0)
        {
            using var init = Command("""
                CREATE TABLE songs(seq INTEGER PRIMARY KEY, data TEXT NOT NULL);
                CREATE TABLE session(id INTEGER PRIMARY KEY, data TEXT NOT NULL);
                PRAGMA user_version=1;
                """);
            init.ExecuteNonQuery();
        }
        else if (v != 1) throw new InvalidDataException("Unknown database format");
        using var remote = Command("CREATE TABLE IF NOT EXISTS remote_routes(id TEXT PRIMARY KEY, data TEXT NOT NULL)");
        remote.ExecuteNonQuery();
        persisted.Clear();
        using var session = Command("SELECT data FROM session WHERE id=1");
        if (session.ExecuteScalar() is not string json)
        {
            var initial = seedLocal ? ElectronImport.Read(Paths.Electron, Paths.Roaming) : new Library();
            initial.DirtyTracks = true;
            Save(initial);
            return initial;
        }
        var state = JsonSerializer.Deserialize(json, StoreJson.Default.State) ?? throw new InvalidDataException();
        var library = new Library { Options = state.Options, Imported = state.Imported };
        library.Options.Normalize();
        using (var songs = Command("SELECT data FROM songs ORDER BY seq"))
        using (var rows = songs.ExecuteReader())
            while (rows.Read()) library.Local.Songs.Add(JsonSerializer.Deserialize(rows.GetString(0), StoreJson.Default.Song) ?? throw new InvalidDataException());
        var byId = library.Local.Songs.ToDictionary(s => s.Id);
        foreach (var route in state.Routes)
        {
            var shelf = route.Id switch
            {
                "local" => library.Local, "online" => library.Online, "playlist" => library.PlaylistQueue,
                "cloud:webdav" => library.WebDav, "cloud:gdrive" => library.GoogleDrive,
                _ => new Shelf { Id = route.Id, Name = route.Name }
            };
            if (route.Id.StartsWith("playlist:", StringComparison.Ordinal))
            {
                shelf.Songs.AddRange((route.Items ?? []).Where(byId.ContainsKey).Select(id => byId[id]));
                library.Playlists.Add(shelf);
            }
            else if (shelf != library.Local)
            {
                using var read = Command("SELECT data FROM remote_routes WHERE id=$id");
                read.Parameters.AddWithValue("$id", route.Id);
                if (read.ExecuteScalar() is string data)
                {
                    var rows = JsonSerializer.Deserialize(data, StoreJson.Default.RemoteRowArray) ?? throw new InvalidDataException();
                    shelf.Songs.AddRange(rows.Select(row => row.Track with { Remote = row.Source with { Connection = null } }));
                    shelf.Loaded = true;
                }
            }
            shelf.CurrentId = route.Current;
            shelf.Position = Math.Max(0, route.Position);
            shelf.Scroll = Math.Max(0, route.Scroll);
            shelf.Search = route.Search;
            shelf.Group = route.Group;
            shelf.Category = route.Category;
        }
        var active = library.Shelves.FirstOrDefault(s => s.Id == state.Active) ?? library.Local;
        library.View = library.VisibleShelves.FirstOrDefault(s => s.Id == state.View) ?? library.Local;
        library.Select(active, active.Current ?? active.Songs.FirstOrDefault(), resume: true);
        return library;
    }

    public void Save(Library library)
    {
        // Keep provider identity and media keys, never runtime sessions, stream or artwork URLs.
        // Songs are immutable. A clock/scroll save should never serialize a whole cloud library.
        var snapshots = new Dictionary<string, Song[]>();
        Route Snapshot(Shelf s, string id, List<Song> tracks)
        {
            if (s != library.Local && !s.IsPlaylist)
                snapshots[id] = persisted.TryGetValue(id, out var old) &&
                    tracks.SequenceEqual(old, ReferenceEqualityComparer.Instance) ? old : tracks.ToArray();
            return new(id, s.Name, s.CurrentId, s.Position, s.Scroll, s.Search, s.Group, s.Category,
                s.IsPlaylist ? s.Songs.Select(x => x.Id).ToArray() : null);
        }
        var routes = library.Shelves.Where(s => !s.IsProvider && !(s == library.PlaylistQueue && library.Active.IsProvider))
            .Select(s => Snapshot(s, s.Id, s.Songs)).ToList();
        if (library.Active.IsProvider) routes.Add(Snapshot(library.Active, "playlist", library.Queue));
        string Id(Shelf s) => s.IsProvider ? s == library.Active ? "playlist" : "local" : s.Id;
        var state = new State(library.Options, Id(library.Active), Id(library.View), routes.ToArray(), library.Imported);
        using var tx = db.BeginTransaction();
        foreach (var id in new[] { "online", "playlist", "cloud:webdav", "cloud:gdrive" })
        {
            if (!snapshots.TryGetValue(id, out var tracks))
            {
                if (persisted.Count > 0 && !persisted.ContainsKey(id)) continue;
                using var remove = Command("DELETE FROM remote_routes WHERE id=$id", tx);
                remove.Parameters.AddWithValue("$id", id);
                remove.ExecuteNonQuery();
            }
            else if (!ReferenceEquals(tracks, persisted.GetValueOrDefault(id)))
            {
                var rows = tracks.Where(t => t.Remote != null)
                    .Select(t => new RemoteRow(t with { Audio = null }, t.Remote! with { Connection = null, Art = null })).ToArray();
                using var write = Command("INSERT OR REPLACE INTO remote_routes VALUES($id,$data)", tx);
                write.Parameters.AddWithValue("$id", id);
                write.Parameters.AddWithValue("$data", JsonSerializer.Serialize(rows, StoreJson.Default.RemoteRowArray));
                write.ExecuteNonQuery();
            }
        }
        if (library.DirtyTracks)
        {
            using var clear = Command("DELETE FROM songs", tx);
            clear.ExecuteNonQuery();
            using var cmd = Command("INSERT INTO songs(data) VALUES ($song)", tx);
            var p = cmd.Parameters.Add("$song", SqliteType.Text);
            foreach (var t in library.Local.Songs)
            {
                p.Value = JsonSerializer.Serialize(t, StoreJson.Default.Song);
                cmd.ExecuteNonQuery();
            }
        }
        using var session = Command("INSERT OR REPLACE INTO session VALUES(1,$data)", tx);
        session.Parameters.AddWithValue("$data", JsonSerializer.Serialize(state, StoreJson.Default.State));
        session.ExecuteNonQuery();
        tx.Commit();
        persisted = snapshots;
        library.DirtyTracks = false;
    }
    public void Dispose() => db.Dispose();
}
