// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json.Serialization;

namespace LyricsAdapter.Core;

public enum PlaybackMode { Order, Random, Repeat }
public enum Origin { Local, WebDav, Drive, Online }
public record Song(string Id, string FilePath, string Title, string Artist, string Album, double Duration,
    string? Cover = null, Origin Source = Origin.Local)
{
    public string? CaptionFile { get; init; }
    public AudioInfo? Audio { get; init; }
    public int AdvanceMs { get; init; }
    public long Size { get; init; }
    public long Modified { get; init; }
    public string? AddedAt { get; init; }
    public int PlayCount { get; init; }
    public string? LastPlayed { get; init; }
    [JsonIgnore] public RemoteSource? Remote { get; init; }
    public Line[]? CachedLyrics { get; init; }
    [JsonIgnore] public string Subtitle => string.Join(" · ", new[] { Artist, Album }.Where(x => !string.IsNullOrWhiteSpace(x)));
}
public record RemoteSource(string Provider, string Key, string? Art = null, string? Details = null,
    string? LyricsKey = null, string? LyricsType = null, string? Connection = null);
public sealed class Preferences
{
    public int WindowWidth { get; set; }
    public int WindowHeight { get; set; }
    public bool Maximized { get; set; }
    public double Volume { get; set; } = .5;
    public bool Muted { get; set; }
    public PlaybackMode Mode { get; set; }
    public bool List { get; set; }
    public bool Light { get; set; }
    public bool English { get; set; }
    public string DownloadDirectory { get; set; } = "";
    public bool AutoMatchLyrics { get; set; } = true;
    public bool EnhancedFont { get; set; }
    public HashSet<string> HiddenPlaylists { get; set; } = [];
    public Dictionary<string, string> PlaylistNames { get; set; } = [];
    public Dictionary<string, string> PlaylistCovers { get; set; } = [];
    public int FontSize { get; set; } = 40;
    public int LineGap { get; set; } = 30;
    public int Blur { get; set; } = 80;
    public double BackdropOpacity { get; set; } = 1;
    public bool Flow { get; set; } = true;
    public bool Glass { get; set; } = true;
    public bool BlurLines { get; set; } = true;
    public bool WordSync { get; set; } = true;
    public bool CheckAutomatically { get; set; } = true;
    public bool DownloadAutomatically { get; set; } = true;
    public bool Taskbar { get; set; } = true;
    public string TaskbarPlacement { get; set; } = "auto";
    public double? TaskbarPosition { get; set; }
    public string Quality { get; set; } = "320";
    public string Provider { get; set; } = "";
    public Dictionary<string, string> Bindings { get; set; } = [];
    [JsonIgnore] public double Gain => Muted ? 0 : Volume * Volume;
    public void Normalize()
    {
        Volume = double.IsFinite(Volume) ? Math.Clamp(Volume, 0, 1) : .5;
        FontSize = Math.Clamp(FontSize, 16, 64);
        LineGap = Math.Clamp(LineGap, 0, 80);
        Blur = Math.Clamp(Blur, 0, 160);
        BackdropOpacity = Math.Clamp(BackdropOpacity, 0, 1);
        HiddenPlaylists ??= [];
        DownloadDirectory ??= "";
        if (Quality is not ("128" or "320" or "flac" or "m4a")) Quality = "320";
    }
}
public sealed class Shelf
{
    public required string Id { get; init; }
    public string Name { get; set; } = "";
    public List<Song> Songs { get; } = [];
    public string? CurrentId { get; set; }
    public double Position { get; set; }
    public double Scroll { get; set; }
    public string Search { get; set; } = "";
    public string Group { get; set; } = "";
    public string Category { get; set; } = "";
    public bool IsPlaylist => Id.StartsWith("playlist:", StringComparison.Ordinal);
    public bool IsCloud => Id is "cloud:webdav" or "cloud:gdrive";
    public string? ProviderId { get; init; }
    public OnlineList? Playlist { get; private set; }
    public string Subtitle { get; init; } = "";
    public bool IsProvider => ProviderId != null;
    public bool IsCatalogError => IsProvider && Playlist == null;
    public bool ReadOnly => IsCloud || IsProvider || Id == "playlist";
    public bool IsCollection => ReadOnly || IsPlaylist;
    public bool Loading { get; set; }
    public bool Failed { get; set; }
    public bool Loaded { get; set; }
    public int Count => Loaded || Playlist == null ? Songs.Count : Playlist.SongCount;
    private Song? artwork;
    public Song? Artwork => artwork ?? Songs.FirstOrDefault();
    public string? Cover => Artwork?.Cover;
    public string? CoverUrl => Artwork?.Remote?.Art;
    public string CountLabel(bool english) => (english ? $"{Count} {(Count == 1 ? "song" : "songs")}" : $"{Count} 首") +
        (Subtitle.Length == 0 ? "" : " · " + Subtitle);
    internal void Describe(OnlineList list, Preferences options)
    {
        Playlist = list;
        Name = options.PlaylistNames.GetValueOrDefault(Id, list.Name);
        artwork = options.PlaylistCovers.TryGetValue(Id, out var file) && File.Exists(file)
            ? new Song(Id, "", Name, "", "", 0, file)
            : list.CoverUrl is { } url
            ? new Song(Id, "", Name, "", "", 0, OnlineProvider.CoverPath(url), Origin.Online) { Remote = new(ProviderId!, list.Key, url) }
            : null;
    }
    internal static Shelf Cloud(string id, string name, string icon) => new()
    {
        Id = id, Name = name,
        artwork = new Song(id, "", name, "", "", 0, Path.Combine(AppContext.BaseDirectory, "Assets", icon))
    };
    public Song? Current => Songs.FirstOrDefault(x => x.Id == CurrentId);
    public string Label(bool english) => Id switch
    {
        "local" => english ? "Local Music" : "本地音乐",
        "cloud:webdav" => english ? "123Pan" : "123网盘",
        "online" => english ? "Online History" : "在线播放记录",
        "playlist" => english ? "Playlist queue" : "歌单播放队列",
        _ when IsCatalogError => english ? $"{Subtitle} · Retry playlists" : $"{Subtitle} · 重试加载歌单",
        _ => Name
    };
    public IEnumerable<Song> Filtered()
    {
        var q = Search.Trim();
        foreach (var s in Songs)
        {
            if (Category.Length > 0 && (Group == "album" ? s.Album : s.Artist) != Category) continue;
            if (q.Length == 0 || s.Title.Contains(q, StringComparison.OrdinalIgnoreCase)
                || s.Artist.Contains(q, StringComparison.OrdinalIgnoreCase)
                || s.Album.Contains(q, StringComparison.OrdinalIgnoreCase)) yield return s;
        }
    }
}

// A browse operation never changes the playing route. Play commits a snapshot
// of the filtered queue so later searches cannot replace it.
public sealed class Library
{
    public Shelf Local { get; } = new() { Id = "local" };
    public Shelf WebDav { get; } = Shelf.Cloud("cloud:webdav", "123Pan", "source-123pan.png");
    public Shelf GoogleDrive { get; } = Shelf.Cloud("cloud:gdrive", "Google Drive", "source-gdrive.png");
    public Shelf Online { get; } = new() { Id = "online" };
    public Shelf PlaylistQueue { get; } = new() { Id = "playlist", Name = "Electron" };
    public List<Shelf> Playlists { get; } = [];
    private readonly Dictionary<string, Shelf[]> providers = [];
    public IEnumerable<Shelf> Clouds => new[] { WebDav, GoogleDrive }.Where(s => s.Loaded);
    public IEnumerable<Shelf> Collections => Playlists.Concat(Clouds)
        .Concat(PlaylistQueue.Songs.Count > 0 ? [PlaylistQueue] : Array.Empty<Shelf>())
        .Concat(providers.Values.SelectMany(items => items));
    public IEnumerable<Shelf> Shelves => new[] { Local, Online }.Concat(Collections);
    // Keep hidden playlists in storage and in the playback queue.
    public IEnumerable<Shelf> VisibleShelves => Shelves.Where(s => (s != Online || s.Songs.Count > 0) &&
        (!s.IsCollection || !Options.HiddenPlaylists.Contains(s.Id)));
    private Shelf view;
    private readonly List<string> recentShelves = [];
    public Shelf View
    {
        get => view;
        set
        {
            if (view.Id != value.Id)
            {
                var visible = VisibleShelves.Select(s => s.Id).ToHashSet();
                recentShelves.RemoveAll(id => id == value.Id || id == view.Id || !visible.Contains(id));
                if (visible.Contains(view.Id)) recentShelves.Insert(0, view.Id);
            }
            view = value;
        }
    }
    public IEnumerable<Shelf> CycleOrder()
    {
        var available = VisibleShelves.Where(s => !s.IsCatalogError).DistinctBy(s => s.Id).ToDictionary(s => s.Id);
        foreach (var id in recentShelves.Prepend(View.Id))
            if (available.Remove(id, out var shelf)) yield return shelf;
        foreach (var shelf in available.Values) yield return shelf;
    }
    public Shelf Active { get; private set; }
    public Song? Current { get; private set; }
    public List<Song> Queue { get; private set; } = [];
    public Preferences Options { get; set; } = new();
    public bool DirtyTracks { get; set; }
    public bool Imported { get; set; }
    public Library() { view = Active = Local; }
    private Shelf OnlineFallback => Online.Songs.Count == 0 ? Local : Online;

    public Song AddOnline(Song song)
    {
        if (Online.Songs.FirstOrDefault(s => s.Id == song.Id) is { } existing) return existing;
        Online.Songs.Add(song);
        Online.Loaded = true;
        return song;
    }

    // Account transitions remove private rows even if the next account reuses
    // every playlist ID and songmid. A regular catalog refresh does not do this.
    public bool ForgetProvider(string id)
    {
        bool FromSource(Song song) => song.Source == Origin.Online && song.Remote?.Provider == id;
        providers.Remove(id);
        PlaylistQueue.Songs.RemoveAll(FromSource);
        if (PlaylistQueue.Current == null) { PlaylistQueue.CurrentId = null; PlaylistQueue.Position = 0; }
        if (View == PlaylistQueue && PlaylistQueue.Songs.Count == 0) View = Local;
        if (Online.Songs.RemoveAll(FromSource) > 0)
        {
            Online.Search = Online.Group = Online.Category = "";
            Online.Scroll = 0;
        }
        if (View.ProviderId == id || View == Online) View = OnlineFallback;
        if (Online.CurrentId?.StartsWith("online:" + id + ":", StringComparison.Ordinal) == true)
        {
            Online.CurrentId = null;
            Online.Position = 0;
        }
        if (Active.ProviderId == id || (Current != null && FromSource(Current)))
        {
            Select(Local, Local.Current ?? Local.Songs.FirstOrDefault(), resume: true);
            return true;
        }
        if (Active == Online || Active == PlaylistQueue) Queue.RemoveAll(FromSource);
        return false;
    }

    public void ReplaceProvider(string id, string name, OnlineList[]? lists)
    {
        var previous = providers.GetValueOrDefault(id) ?? [];
        var prior = previous.ToDictionary(s => s.Id);
        string prefix = "provider:" + id + ":";
        Shelf[] next = lists == null
            ? [new Shelf { Id = "failed:" + id, ProviderId = id, Subtitle = name, Failed = true },
                .. previous.Where(s => !s.IsCatalogError)]
            : lists.Select(list =>
            {
                string key = prefix + list.Key;
                var shelf = prior.TryGetValue(key, out var existing) ? existing :
                    new Shelf { Id = key, ProviderId = id, Subtitle = name };
                shelf.Describe(list, Options);
                // Refresh rows on the next visit. Keep the last-known songs
                // available until the new page sequence completes successfully.
                shelf.Loaded = false;
                return shelf;
            }).ToArray();
        if (next.Length == 0) providers.Remove(id);
        else providers[id] = next;
        if (View.ProviderId == id)
            View = next.FirstOrDefault(s => s.Id == View.Id) ?? OnlineFallback;
    }

    // Recover the playing snapshot without selecting the track again. The media
    // stream, queue and playback position keep running while the browser moves.
    public void RestorePlayingShelf()
    {
        if (Current == null || Current.Source == Origin.Local) return;
        // A removed provider playlist can keep playing, but is never online history.
        if (Active.IsProvider && !Collections.Contains(Active)) return;
        if (Active.Songs.Any(song => song.Id == Current.Id)) return;
        if (Active == Online) ReplaceRemote(Online, Queue.Concat(Online.Songs));
        else ReplaceRemote(Active, Queue);
    }

    public void Select(Shelf shelf, Song? song, IEnumerable<Song>? queue = null, bool resume = false)
    {
        Active = shelf;
        Current = song;
        Queue = queue?.ToList() ?? (shelf.ReadOnly || shelf == Online ? [.. shelf.Songs] : shelf.Songs);
        if (song != null && !Queue.Any(t => t.Id == song.Id)) Queue = [song];
        if (!resume || song?.Id != shelf.CurrentId) shelf.Position = 0;
        shelf.CurrentId = song?.Id;
    }
    public void ReplaceRemote(Shelf shelf, IEnumerable<Song> songs)
    {
        if (!shelf.ReadOnly && shelf != Online) throw new ArgumentException(nameof(shelf));
        var rows = songs.DistinctBy(s => s.Id).Take(20000).ToList();
        shelf.Songs.Clear(); shelf.Songs.AddRange(rows);
        shelf.Loaded = true;
        shelf.Failed = false;
        if (shelf == Online)
        {
            if (View == Online && rows.Count == 0) View = Local;
            shelf.Search = shelf.Group = shelf.Category = "";
            shelf.Scroll = 0;
        }
        else if (shelf.Category.Length > 0 && !rows.Any(song =>
            (shelf.Group == "album" ? song.Album : song.Artist) == shelf.Category))
            shelf.Group = shelf.Category = "";
        if (shelf != Active && shelf.Current == null) { shelf.CurrentId = null; shelf.Position = 0; }
    }
    public Song? Neighbor(int delta, bool ended)
    {
        if (Queue.Count == 0) return null;
        if (ended && Options.Mode == PlaybackMode.Repeat) return Current;
        int i = Queue.FindIndex(s => s.Id == Current?.Id);
        if (Options.Mode == PlaybackMode.Random && Queue.Count > 1)
            delta = Random.Shared.Next(1, Queue.Count);
        return Queue[(Math.Max(i, 0) + delta + Queue.Count) % Queue.Count];
    }
    public void Update(Song updated)
    {
        bool Same(Song song) => song.Id == updated.Id && song.Source == updated.Source &&
            song.Remote?.Connection == updated.Remote?.Connection;
        foreach (var s in updated.Source == Origin.Local ? Playlists.Prepend(Local) : Shelves)
        {
            int i = s.Songs.FindIndex(Same);
            if (i >= 0) s.Songs[i] = updated;
        }
        int pos = Queue.FindIndex(Same);
        if (pos >= 0) Queue[pos] = updated;
        if (Current != null && Same(Current)) Current = updated;
        if (updated.Source == Origin.Local) DirtyTracks = true;
    }
    public void Move(Shelf shelf, int from, int to)
    {
        if (shelf != Local || from == to || from < 0 || to < 0 || from >= shelf.Songs.Count || to >= shelf.Songs.Count) return;
        var song = shelf.Songs[from];
        shelf.Songs.RemoveAt(from);
        shelf.Songs.Insert(to, song);
        if (Active == shelf && !ReferenceEquals(Queue, shelf.Songs))
        {
            var ids = Queue.Select(t => t.Id).ToHashSet();
            Queue = shelf.Songs.Where(t => ids.Contains(t.Id)).ToList();
        }
        DirtyTracks = true;
    }
    public bool Remove(Shelf shelf, HashSet<string> ids)
    {
        if (shelf != Local && !shelf.IsPlaylist && shelf != Online) return false;
        int index = Current == null ? -1 : Queue.IndexOf(Current);
        bool affected = shelf == Active || (shelf == Local && Active.IsPlaylist);
        shelf.Songs.RemoveAll(t => ids.Contains(t.Id));
        if (shelf == Online && View == Online && shelf.Songs.Count == 0) View = Local;
        if (shelf == Local)
            foreach (var p in Playlists) p.Songs.RemoveAll(t => ids.Contains(t.Id));
        DirtyTracks = true;
        foreach (var p in Shelves)
            if (p.CurrentId != null && ids.Contains(p.CurrentId) && p.Current == null)
            {
                p.CurrentId = p.Songs.FirstOrDefault()?.Id;
                p.Position = 0;
            }
        if (!affected) return false;
        Queue.RemoveAll(t => ids.Contains(t.Id));
        if (Current == null || !ids.Contains(Current.Id)) return false;
        Select(Active, Queue.Count == 0 ? null : Queue[Math.Clamp(index, 0, Queue.Count - 1)], Queue);
        return true;
    }
}
