// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;

namespace LyricsAdapter.Core;

public static class ProfileMigration
{
    public const string Completion = "electron-v1.json";
    // The lock and recovery record live outside both directories being swapped.
    public static IDisposable Enter(string root, bool migrate)
    {
        var guard = new FileStream(root + ".lock", FileMode.OpenOrCreate,
            migrate ? FileAccess.ReadWrite : FileAccess.Read, migrate ? FileShare.None : FileShare.Read);
        try
        {
            var journal = root + ".pending";
            if (File.Exists(journal))
            {
                var id = Guid.ParseExact(File.ReadAllText(journal), "N");
                var previous = Path.Combine(Backup(root, id), "WinUI");
                if (!Directory.Exists(root) && Directory.Exists(previous)) Directory.Move(previous, root);
                File.Delete(journal);
            }
            return guard;
        }
        catch { guard.Dispose(); throw; }
    }

    public static string Backup(string root, Guid id) =>
        Path.Combine(Path.GetDirectoryName(root)!, "LyricsAdapter.Backups", "transition-" + id.ToString("N"));

    private static void Copy(string source, string target)
    {
        if (File.GetAttributes(source).HasFlag(FileAttributes.ReparsePoint)) throw new IOException("Linked profile");
        Directory.CreateDirectory(target);
        foreach (var entry in new DirectoryInfo(source).EnumerateFileSystemInfos())
        {
            if (entry.Attributes.HasFlag(FileAttributes.ReparsePoint)) throw new IOException("Linked profile entry");
            var dest = Path.Combine(target, entry.Name);
            if (entry is DirectoryInfo) Copy(entry.FullName, dest);
            else File.Copy(entry.FullName, dest);
        }
    }

    public static void Apply(string root, Stream input)
    {
        if (File.Exists(Path.Combine(root, Completion))) return;
        using var doc = JsonDocument.Parse(input);
        var message = doc.RootElement;
        if (message.Num("version") != 1 || !Guid.TryParseExact(message.Str("id"), "N", out var id))
            throw new InvalidDataException("Unknown migration format");
        string backup = Backup(root, id), stage = Path.Combine(backup, "Staging");
        var source = Path.Combine(backup, "Electron");
        var previous = Path.Combine(backup, "WinUI");
        if (!File.Exists(Path.Combine(source, "state.sqlite3")) || Directory.Exists(stage) || Directory.Exists(previous))
            throw new InvalidDataException("Missing or reused backup");
        if (Directory.Exists(root)) Copy(root, stage);
        else Directory.CreateDirectory(stage);
        var result = NativeAccountImport.Apply(message.Field("accounts"), stage);
        var incoming = ElectronImport.Read(source, backup, stage, result);
        CopyCovers(incoming, stage);
        using (var store = new Store(stage))
        {
            var existing = store.Load(seedLocal: false);
            Merge(incoming, existing);
            incoming.DirtyTracks = true;
            store.Save(incoming);
            var check = store.Load(seedLocal: false);
            if (check.Local.Songs.Count != incoming.Local.Songs.Count || check.Playlists.Count != incoming.Playlists.Count
                || check.Shelves.Sum(s => s.Songs.Count) != incoming.Shelves.Sum(s => s.Songs.Count))
                throw new InvalidDataException("Profile verification failed");
        }
        File.WriteAllText(Path.Combine(stage, Completion),
            $$"""{"version":1,"backup":"{{id:N}}","imported":{{result.Imported}},"skipped":{{result.Skipped}},"disabled":{{result.Disabled}}}""");
        var journal = root + ".pending";
        // A timeout or power loss while writing the id must not leave an
        // unreadable journal that prevents both startup and the next retry.
        var prepared = Path.Combine(backup, "pending");
        File.WriteAllText(prepared, id.ToString("N"));
        File.Move(prepared, journal);
        try
        {
            if (Directory.Exists(root)) Directory.Move(root, previous);
            Directory.Move(stage, root);
        }
        catch
        {
            if (!Directory.Exists(root) && Directory.Exists(previous)) Directory.Move(previous, root);
            throw;
        }
        File.Delete(journal);
    }

    private static void CopyCovers(Library lib, string stage)
    {
        foreach (var shelf in lib.Shelves)
            for (int i = 0; i < shelf.Songs.Count; i++)
            {
                var song = shelf.Songs[i];
                if (song.Cover is not { } path || !File.Exists(path)) continue;
                shelf.Songs[i] = song with { Cover = ElectronImport.SaveImage(stage, File.ReadAllBytes(path)) };
            }
    }

    // The transition starts from the Electron session. Preserve independent Windows edits,
    // playlist membership and native-only settings. Map collisions by path before ID.
    private static void Merge(Library next, Library old)
    {
        var paths = old.Local.Songs.DistinctBy(t => t.FilePath, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(t => t.FilePath, StringComparer.OrdinalIgnoreCase);
        var ids = old.Local.Songs.Select(t => t.Id).ToHashSet();
        var selected = next.Active.CurrentId;
        var localId = next.Local.CurrentId;
        for (int i = 0; i < next.Local.Songs.Count; i++)
        {
            var track = next.Local.Songs[i];
            if (paths.TryGetValue(track.FilePath, out var prior))
            {
                next.Local.Songs[i] = prior with
                {
                    AddedAt = track.AddedAt, LastPlayed = track.LastPlayed, PlayCount = track.PlayCount,
                    Cover = prior.Cover != null && File.Exists(prior.Cover) ? prior.Cover : track.Cover,
                    CachedLyrics = prior.CachedLyrics is { Length: > 0 } ? prior.CachedLyrics : track.CachedLyrics
                };
            }
            else if (!ids.Add(track.Id))
                next.Local.Songs[i] = track with { Id = Guid.NewGuid().ToString("N") };
            if (track.Id == localId) next.Local.CurrentId = next.Local.Songs[i].Id;
        }
        var byId = next.Local.Songs.ToDictionary(t => t.Id);
        next.Local.Songs.AddRange(old.Local.Songs.Where(t => !byId.ContainsKey(t.Id)));
        foreach (var shelf in old.Playlists)
        {
            for (int i = 0; i < shelf.Songs.Count; i++)
                shelf.Songs[i] = byId.GetValueOrDefault(shelf.Songs[i].Id, shelf.Songs[i]);
            next.Playlists.Add(shelf);
        }
        foreach (var (to, from) in new[] { (next.Online, old.Online), (next.PlaylistQueue, old.PlaylistQueue),
            (next.WebDav, old.WebDav), (next.GoogleDrive, old.GoogleDrive) })
        {
            if (to.Songs.Count == 0)
            {
                to.Loaded = from.Loaded;
                to.CurrentId = from.CurrentId;
                to.Position = from.Position;
                to.Search = from.Search;
                to.Group = from.Group;
                to.Category = from.Category;
                to.Scroll = from.Scroll;
            }
            var known = to.Songs.Select(t => t.Id).ToHashSet();
            to.Songs.AddRange(from.Songs.Where(t => known.Add(t.Id)));
        }
        var pref = next.Options;
        if (pref.WindowWidth <= 0)
        {
            pref.WindowWidth = old.Options.WindowWidth;
            pref.WindowHeight = old.Options.WindowHeight;
            pref.Maximized = old.Options.Maximized;
        }
        pref.CheckAutomatically = old.Options.CheckAutomatically;
        pref.DownloadAutomatically = old.Options.DownloadAutomatically;
        // Electron normally has no enabled flag. Keep an explicit opt-out on either side.
        pref.Taskbar &= old.Options.Taskbar;
        pref.Quality = old.Options.Quality;
        pref.HiddenPlaylists.UnionWith(old.Options.HiddenPlaylists);
        foreach (var (k,v) in old.Options.Bindings) pref.Bindings.TryAdd(k,v);
        foreach (var (k,v) in old.Options.PlaylistNames) pref.PlaylistNames.TryAdd(k,v);
        foreach (var (k,v) in old.Options.PlaylistCovers) pref.PlaylistCovers.TryAdd(k,v);
        if (pref.DownloadDirectory.Length == 0) pref.DownloadDirectory = old.Options.DownloadDirectory;
        if (pref.Provider.Length == 0) pref.Provider = old.Options.Provider;
        if (selected == null && old.Active == old.Local)
        {
            next.Local.CurrentId = old.Local.CurrentId;
            next.Local.Position = old.Local.Position;
        }
        next.Select(next.Active, next.Active.Current ?? next.Active.Songs.FirstOrDefault(), resume: true);
    }
}
