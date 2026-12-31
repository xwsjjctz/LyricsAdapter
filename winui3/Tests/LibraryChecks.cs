// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;

internal static class LibraryChecks
{
    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    public static void Run()
    {
        var lib = new Library();
        Shelf a = new() { Id = "playlist:a" }, b = new() { Id = "playlist:b" };
        lib.Playlists.AddRange([a, b]);
        var local = new Song("fixture", "", "Local", "", "", 90);
        lib.Local.Songs.Add(local);
        lib.Select(lib.Local, local);
        lib.Local.Position = 21.5;
        lib.View = b;
        lib.View = a;
        Check(lib.CycleOrder().SequenceEqual([a, b, lib.Local]), "Switcher must follow the last actual visits.");
        lib.View = b;
        Check(lib.CycleOrder().SequenceEqual([b, a, lib.Local]), "Switcher must alternate the last two visits.");
        lib.Options.HiddenPlaylists.Add(a.Id);
        Check(lib.CycleOrder().SequenceEqual([b, lib.Local]), "Hidden playlists cannot be selected.");
        Check(lib.Active == lib.Local && lib.Current == local && lib.Active.Position == 21.5, "Browsing changed playback.");

        Song Track(string source) => new("online:" + source + ":song", "", source, "", "", 90, Source: Origin.Online)
        {
            Remote = new(source, "song", Connection: "fixture")
        };
        var first = Track("one");
        var second = Track("two");
        Check(!lib.VisibleShelves.Contains(lib.Online), "Empty online history must be hidden.");
        lib.AddOnline(first);
        lib.Select(lib.Online, first);
        lib.AddOnline(second);
        lib.AddOnline(first with { Title = "Duplicate" });
        Check(lib.VisibleShelves.Contains(lib.Online) && lib.Online.Songs.SequenceEqual([first, second]),
            "Online history must append once per provider and track ID.");
        Check(lib.View == b && lib.Current == first && lib.Queue.SequenceEqual([first]),
            "Adding a result must preserve the open shelf and playing snapshot.");
        lib.View = lib.Online;
        lib.Select(lib.Online, first);
        lib.ReplaceRemote(lib.Online, []);
        Check(lib.View == lib.Local && !lib.VisibleShelves.Contains(lib.Online) && lib.Neighbor(1, false) == second,
            "Clearing online history must preserve the active queue.");
        lib.RestorePlayingShelf();
        Check(lib.Online.Songs.SequenceEqual([first, second]), "Locating must recover the online snapshot.");
        lib.View = lib.Online;
        lib.Remove(lib.Online, [first.Id, second.Id]);
        Check(lib.View == lib.Local && !lib.VisibleShelves.Contains(lib.Online), "Removing the last result must hide history.");

        lib.ReplaceProvider("one", "Source", [new("list", "Playlist", 1, null)]);
        var playlist = lib.VisibleShelves.Single(s => s.IsProvider);
        lib.ReplaceRemote(playlist, [first]);
        lib.View = playlist;
        lib.Select(playlist, first);
        lib.ReplaceProvider("one", "Source", []);
        lib.RestorePlayingShelf();
        Check(lib.View == lib.Local && lib.Online.Songs.Count == 0 && lib.Current == first,
            "A disappearing playlist must not populate online history or interrupt playback.");
        lib.AddOnline(first);
        lib.View = lib.Online;
        lib.ForgetProvider("one");
        Check(lib.View == lib.Local && lib.Active == lib.Local && !lib.VisibleShelves.Contains(lib.Online),
            "Provider removal must drop its last entry and return to local music.");
    }
}
