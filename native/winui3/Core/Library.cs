// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json.Serialization;

namespace LyricsAdapter.Core;

public enum PlaybackMode { Order, Random, Repeat }
public enum Origin { Local, WebDav, Drive, Online }
public record Song(string Id, string FilePath, string Title, string Artist, string Album, double Duration,
    string? Cover = null, Origin Source = Origin.Local)
{
    public string? CaptionFile { get; init; }
    public int AdvanceMs { get; init; }
    public long Size { get; init; }
    public long Modified { get; init; }
    [JsonIgnore] public RemoteSource? Remote { get; init; }
    public Line[]? CachedLyrics { get; init; }
    [JsonIgnore] public string Subtitle => string.Join(" · ", new[] { Artist, Album }.Where(x => !string.IsNullOrWhiteSpace(x)));
}
public record RemoteSource(string Provider, string Key, string? Art = null, string? Details = null,
    string? LyricsKey = null, string? LyricsType = null, string? Connection = null);
public sealed class Preferences
{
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
    public int FontSize { get; set; } = 36;
    public int LineGap { get; set; } = 30;
    public int Blur { get; set; } = 80;
    public double BackdropOpacity { get; set; } = 1;
    public bool Flow { get; set; } = true;
    public bool Glass { get; set; } = true;
    public bool BlurLines { get; set; } = true;
    public bool WordSync { get; set; } = true;
    public bool Taskbar { get; set; }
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
    public Song? Current => Songs.FirstOrDefault(x => x.Id == CurrentId);
    public string Label(bool english) => Id switch
    {
        "local" => english ? "Local Music" : "本地音乐",
        "cloud" => english ? "Cloud Library" : "云端曲库",
        "online" => english ? "Online Music" : "在线音乐",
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
    public Shelf Cloud { get; } = new() { Id = "cloud" };
    public Shelf Online { get; } = new() { Id = "online" };
    public List<Shelf> Playlists { get; } = [];
    public IEnumerable<Shelf> Shelves => [Local, Cloud, Online, .. Playlists];
    // Keep hidden playlists in storage and in the playback queue.
    public IEnumerable<Shelf> VisibleShelves => Shelves.Where(s => !s.IsPlaylist || !Options.HiddenPlaylists.Contains(s.Id));
    public Shelf View { get; set; }
    public Shelf Active { get; private set; }
    public Song? Current { get; private set; }
    public List<Song> Queue { get; private set; } = [];
    public Preferences Options { get; set; } = new();
    public bool DirtyTracks { get; set; }
    public bool Imported { get; set; }
    public Library() { View = Active = Local; }

    public void Select(Shelf shelf, Song? song, IEnumerable<Song>? queue = null, bool resume = false)
    {
        Active = shelf;
        Current = song;
        Queue = queue?.ToList() ?? (shelf == Cloud || shelf == Online ? [.. shelf.Songs] : shelf.Songs);
        if (song != null && !Queue.Any(t => t.Id == song.Id)) Queue = [song];
        if (!resume || song?.Id != shelf.CurrentId) shelf.Position = 0;
        shelf.CurrentId = song?.Id;
    }
    public void ReplaceRemote(Shelf shelf, IEnumerable<Song> songs)
    {
        if (shelf != Cloud && shelf != Online) throw new ArgumentException(nameof(shelf));
        var rows = songs.DistinctBy(s => s.Id).Take(20000).ToList();
        shelf.Songs.Clear(); shelf.Songs.AddRange(rows);
        shelf.Search = shelf.Group = shelf.Category = "";
        shelf.Scroll = 0;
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
        foreach (var s in Shelves)
        {
            int i = s.Songs.FindIndex(t => t.Id == updated.Id);
            if (i >= 0) s.Songs[i] = updated;
        }
        int pos = Queue.FindIndex(t => t.Id == updated.Id);
        if (pos >= 0) Queue[pos] = updated;
        if (Current?.Id == updated.Id) Current = updated;
        DirtyTracks = true;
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
