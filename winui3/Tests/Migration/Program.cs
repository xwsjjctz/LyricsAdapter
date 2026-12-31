// SPDX-License-Identifier: GPL-3.0-only
// Windows + .NET 10: dotnet run --project winui3/Tests/Migration -- --preview
using LyricsAdapter.Core;
using LyricsAdapter.WinUI;
using System.Text.Json;

static void Check(bool ok, string message)
{
    if (!ok) throw new InvalidOperationException(message);
}

Check(OperatingSystem.IsWindows() && Paths.Preview, "Run on Windows with --preview to isolate diagnostics.");
CheckActivation();
var temp = Directory.CreateTempSubdirectory("LyricsAdapter-Migration-");
try
{
    AccountChecks.Run(Path.Combine(temp.FullName, "accounts"));
    LibraryChecks.Run();
    LyricsChecks.Run();
    Console.WriteLine("Account, library and lyric timing checks passed.");
    foreach (var slot in new[] { "local", "cloud", "online", "playlist" })
        RoundTrip(new Fixture(Path.Combine(temp.FullName, slot)), slot);
    FreshInstall(new Fixture(Path.Combine(temp.FullName, "fresh")));
    FreshInstall(new Fixture(Path.Combine(temp.FullName, "taskbar-disabled")), taskbar: false);
    ExistingAccounts(new Fixture(Path.Combine(temp.FullName, "account-conflict")));
    FailureAndRecovery(new Fixture(Path.Combine(temp.FullName, "recovery")));
}
finally
{
    if (temp.Parent?.FullName == Path.TrimEndingDirectorySeparator(Path.GetTempPath()) &&
        temp.Name.StartsWith("LyricsAdapter-Migration-", StringComparison.Ordinal)) temp.Delete(recursive: true);
}

static void CheckActivation()
{
    var name = "LyricsAdapter.Test." + Guid.NewGuid().ToString("N");
    using (var first = new DesktopActivation(name))
    using (var next = new DesktopActivation(name))
    {
        Check(first.Primary && !next.Primary, "Only one player owns the library");
        Check(!next.Redirect(TimeSpan.Zero), "Do not acknowledge an unready window");
        using var activated = new ManualResetEventSlim();
        first.Listen(confirm => { confirm(); activated.Set(); });
        Check(activated.Wait(TimeSpan.FromSeconds(5)), "Forward launch requests queued during startup");
        Check(next.Redirect(TimeSpan.FromSeconds(5)), "Restore a running player");
    }
    using var reopened = new DesktopActivation(name);
    Check(reopened.Primary, "Release activation handles on exit");
    Console.WriteLine("Desktop activation checks passed.");
}

static void RoundTrip(Fixture f, string slot)
{
    f.SeedNative();
    f.SeedElectron(slot);
    var original = File.ReadAllBytes(f.Database);
    var source = File.ReadAllBytes(f.Source);
    f.Apply();
    Check(original.SequenceEqual(File.ReadAllBytes(Path.Combine(f.Previous, "library.sqlite"))) &&
        source.SequenceEqual(File.ReadAllBytes(f.Source)), "Both backups must stay intact");
    Check(File.ReadAllText(Path.Combine(f.Root, "native.txt")) == "keep", "Existing profile files");
    using var marker = JsonDocument.Parse(File.ReadAllBytes(f.Marker));
    Check(marker.RootElement.Str("backup") == f.Id.ToString("N") && marker.RootElement.Num("imported") == 3 &&
        !File.Exists(f.Root + ".pending"), "Migration receipt");
    var committed = File.ReadAllBytes(f.Database);
    f.Apply();
    Check(committed.SequenceEqual(File.ReadAllBytes(f.Database)), "Repeated migration changed the live database");

    using var guard = ProfileMigration.Enter(f.Root, false);
    using var store = new Store(f.Root);
    var lib = store.Load(seedLocal: false);
    var local = lib.Local;
    Check(lib.Imported && local.Songs.Count == 3 && local.Songs.DistinctBy(t => t.Id).Count() == 3 &&
        local.Songs.Single(t => t.FilePath == f.Root + "-new.mp3").Id != "collision", "Duplicate paths / conflicting IDs");
    var shared = local.Songs.Single(t => t.FilePath == f.SharedFile);
    Check(shared is { Id: "win", Title: "Edited title", AdvanceMs: -110, AddedAt: "2026-01-01",
        PlayCount: 17, LastPlayed: "2026-01-03" }, "Native edits and Electron history");
    Check(shared.CachedLyrics?.Single().Words.Single() == new Word(1000, 1500, "甲"), "Cached word timing");
    // Never open a profile path embedded in a song. Inspect only our own staging output.
    Check(shared.Cover != null && File.ReadAllText(Path.Combine(f.Root, "Covers", Path.GetFileName(shared.Cover)))
        == "fixture image", "Local cover copy");
    Check(local.Current == shared && local.Position == 23.5 && local.Scroll == 40 && local.Group == "album" &&
        local.Category == "Album" && local.Filtered().Single() == shared, "Local M4A selection, filter and progress");
    var list = lib.Playlists.Single();
    Check(list.Name == "Favorites" && list.Current == shared && list.Position == 7 &&
        list.Songs[0].Title == "Native" && list.Songs[1] == shared, "Existing playlist retained the correct tracks");
    var prefs = lib.Options;
    Check(prefs is { WindowWidth: 385, WindowHeight: 800, Maximized: true }, "Normal bounds and maximize state");
    Check(prefs is { List: true, English: true, Light: true, FontSize: 31, LineGap: 17, AutoMatchLyrics: false,
        Taskbar: false, TaskbarPlacement: "manual", TaskbarPosition: .45, Quality: "m4a", CheckAutomatically: false } &&
        prefs.DownloadDirectory == f.Root + "-downloads" && prefs.Bindings["native"] == "F11" &&
        prefs.Bindings["next"] == "Ctrl+Right" && prefs.PlaylistNames["provider:qq:81"] == "Favorites" &&
        prefs.HiddenPlaylists.IsSupersetOf([list.Id, "provider:qq:81"]), "Preferences, shortcuts and playlist overrides");
    Check(slot == "playlist" ? prefs is { Mode: PlaybackMode.Repeat, Volume: .35 } :
        prefs is { Mode: PlaybackMode.Random, Volume: .75 }, "Active playback settings");

    Check(lib.WebDav.Songs.Single().Remote is { Provider: "webdav", Key: "https://example.invalid/dav/A%20B/cloud.m4a",
        Connection: null } && lib.GoogleDrive.Songs.Single().Remote is { Provider: "gdrive", Key: "file-id",
        LyricsKey: "lrc-id", Connection: null }, "Cloud source identity and credentials");
    Check(lib.GoogleDrive.Current != null && lib.GoogleDrive.Position == 4 && lib.GoogleDrive.Scroll == 60, "Cloud selection");
    Check(lib.Online.Songs.Single() is { Title: "Online", Remote: { Provider: "qq", Key: "one", Connection: null } }
        && lib.Online.Current != null && lib.Online.Position == 5 && lib.Online.Scroll == 70, "Online history and cache");
    Check(lib.PlaylistQueue.Songs.Select(t => t.Remote?.Key).SequenceEqual(["one", "two"]) &&
        lib.PlaylistQueue.Current?.Remote?.Key == "two" && lib.PlaylistQueue.Position == 6, "Separate playlist queue");
    var active = slot switch { "cloud" => lib.GoogleDrive, "online" => lib.Online, "playlist" => lib.PlaylistQueue, _ => local };
    Check(lib.Active == active && lib.Current == active.Current && lib.Queue.SequenceEqual(active.Songs), "Active slot " + slot);
    Console.WriteLine($"Migration passed with {slot} active.");
}

static void FreshInstall(Fixture f, bool? taskbar = null)
{
    Check(new Preferences().Taskbar, "Taskbar lyrics default on");
    Check(new Preferences() is { FontSize: 42, LineGap: 36 }, "Focus Mode lyric defaults");
    f.SeedElectron("local", taskbar: taskbar, includeLyricSettings: false);
    f.Apply();
    using var store = new Store(f.Root);
    var lib = store.Load(seedLocal: false);
    Check(lib.Options.Taskbar == (taskbar ?? true), "Electron taskbar preference or default");
    Check(lib.Options is { FontSize: 42, LineGap: 36 }, "Missing lyric settings keep native defaults");
    Check(!Directory.Exists(f.Previous) && lib.Local.Songs.Count == 2 &&
        lib.Current is { Id: "incoming", Title: "Original", Duration: 70 } && lib.Local.Position == 23.5,
        "Fresh profile without a native database");
    Console.WriteLine("Fresh installation passed.");
}

static void ExistingAccounts(Fixture f)
{
    f.SeedNative();
    var existing = AccountChecks.Snapshot(enable: true, edit: accounts =>
    {
        accounts["dav"]!["username"] = "old";
        accounts["plugins"]![0]!["secrets"]!["cookie"] = "fixture-old";
    });
    NativeAccountImport.Apply(existing, f.Root);
    var approved = Path.Combine(f.Root, "Secrets", "plugin-qq.bin");
    var encrypted = File.ReadAllBytes(approved);
    using (var store = new Store(f.Root))
    {
        var old = store.Load(seedLocal: false);
        old.AddOnline(new("online:qq:one", "", "Native history", "", "", 0, Source: Origin.Online)
            { Remote = new("qq", "one") });
        old.Options.PlaylistNames["provider:qq:81"] = "Native name";
        store.Save(old);
    }
    f.SeedElectron("playlist");
    f.Apply();
    using var current = new Store(f.Root);
    var lib = current.Load(seedLocal: false);
    Check(encrypted.SequenceEqual(File.ReadAllBytes(approved)) && new SecretStore(f.Root).Read<WebDavAccount>("dav")?.Username == "old",
        "Replaced an existing account");
    Check(lib.Online.Songs.Single().Title == "Native history" && lib.Active == lib.Local &&
        lib.PlaylistQueue.Songs.Count == 0 && !lib.Clouds.Any(), "Foreign rows rebound to an existing account");
    Check(lib.Options.PlaylistNames["provider:qq:81"] == "Native name" && !lib.Options.HiddenPlaylists.Contains("provider:qq:81"),
        "Foreign playlist overrides rebound to an existing account");
    Console.WriteLine("Existing account isolation passed.");
}

static void FailureAndRecovery(Fixture f)
{
    f.SeedNative();
    f.SeedElectron("local", invalid: true);
    var original = File.ReadAllBytes(f.Database);
    try { f.Apply(); throw new InvalidOperationException("Accepted an unsupported schema"); }
    catch (InvalidDataException) { }
    Check(original.SequenceEqual(File.ReadAllBytes(f.Database)) && !File.Exists(f.Marker) &&
        !Directory.Exists(Path.Combine(f.Root, "Secrets")) && !File.Exists(f.Root + ".pending"), "Failed migration published changes");

    // Simulate process termination before and after publishing the staged directory.
    string journal = f.Root + ".pending";
    File.WriteAllText(journal, f.Id.ToString("N"));
    Directory.Move(f.Root, f.Previous);
    using (ProfileMigration.Enter(f.Root, false))
        Check(!File.Exists(journal) && original.SequenceEqual(File.ReadAllBytes(f.Database)), "Recover original profile");
    File.WriteAllText(journal, f.Id.ToString("N"));
    Directory.Move(f.Root, f.Previous);
    Directory.CreateDirectory(f.Root);
    File.WriteAllText(f.Marker, "committed");
    using (ProfileMigration.Enter(f.Root, true))
        Check(!File.Exists(journal) && File.ReadAllText(f.Marker) == "committed" && Directory.Exists(f.Previous),
            "Retain committed profile and previous backup");
    Console.WriteLine("Failed migration isolation and pending journal recovery passed.");
}
