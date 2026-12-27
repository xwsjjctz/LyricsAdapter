// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private sealed record PaletteRow(Grid Face, double Top, double Height);
    private readonly SemaphoreSlim thumbnailReads = new(4);

    private async void LoadThumbnail(Grid holder, string path, string? remote, CancellationToken token)
    {
        try
        {
            await thumbnailReads.WaitAsync(token);
            try
            {
                if (!preview && !File.Exists(path) && remote is { Length: > 0 })
                    await OnlineProvider.CacheArtwork(remote, path, token);
                if (token.IsCancellationRequested || !File.Exists(path)) return;
                using var stream = File.OpenRead(path);
                using var source = stream.AsRandomAccessStream();
                int width = (int)Math.Ceiling(holder.Width * (holder.XamlRoot?.RasterizationScale ?? 1));
                var thumbnail = new BitmapImage { DecodePixelWidth = Math.Clamp(width, 96, 256) };
                await thumbnail.SetSourceAsync(source);
                if (token.IsCancellationRequested) return;
                holder.Children.Clear();
                holder.Children.Add(new Image { Source = thumbnail, Stretch = Stretch.UniformToFill });
            }
            finally { thumbnailReads.Release(); }
        }
        catch (OperationCanceledException) { }
        catch (Exception) { /* Keep the Material glyph for unreadable cached art. */ }
    }

    private PaletteRow ResultRow(PaletteItem item, double top, Action? hover, Action run,
        Action<Song> add, CancellationToken token)
    {
        var face = new Grid { Height = 40, Margin = new(0, 2, 0, 2), Background = ClearBrush() };
        face.SizeChanged += (_, e) => ClipSurface(face, e.NewSize.Width, e.NewSize.Height, 10);
        var icon = Symbols.Icon(item.Glyph, 19);
        icon.Opacity = .78;
        var art = ArtworkTile(28);
        art.HorizontalAlignment = HorizontalAlignment.Left;
        art.Children.Add(icon);
        if (item.Cover is { Length: > 0 } path)
            art.Loaded += (_, _) => LoadThumbnail(art, path, item.CoverUrl ?? item.Result?.Remote?.Art, token);
        var label = Stack(0);
        label.VerticalAlignment = VerticalAlignment.Center;
        label.Children.Add(SingleLine(item.Title));
        if (item.Subtitle.Length > 0) label.Children.Add(SingleLine(item.Subtitle, 12, 400, .55));
        var tail = Stack(10, Orientation.Horizontal);
        if (item.Detail.Length > 0) tail.Children.Add(SingleLine(item.Detail, 12, 400, .55));
        if (item.Keys.Length > 0)
        {
            var key = Card(SingleLine(item.Keys, 11, 400, .79), new(6, 1, 6, 1));
            key.Height = 21;
            key.VerticalAlignment = VerticalAlignment.Center;
            tail.Children.Add(key);
        }
        if (item.Children != null)
        {
            var arrow = Symbols.Icon(Symbols.Arrow, 18);
            arrow.Opacity = .55;
            tail.Children.Add(arrow);
        }
        var content = new Grid { ColumnSpacing = 10, Margin = new(10, 0, 10, 0) };
        content.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new());
        content.Children.Add(art);
        var text = Pair(label, tail, 10);
        content.Children.Add(text);
        Grid.SetColumn(text, 1);
        string name = string.Join(", ", new[] { item.Title, item.Subtitle, item.Detail, item.Keys }.Where(x => x.Length > 0));
        var target = BareButton(name, run);
        target.HorizontalAlignment = HorizontalAlignment.Stretch;
        target.Content = content;
        target.IsTabStop = hover == null;
        target.Resources["ButtonBackgroundPointerOver"] = hover == null ? Tone(.08) : ClearBrush();
        target.Resources["ButtonBackgroundPressed"] = Tone(.06);
        face.Children.Add(target);
        if (item.Result is { } song)
        {
            bool added = lib.Online.Songs.Any(x => x.Id == song.Id);
            var menu = new MenuFlyout();
            string addLabel = Tr("添加到在线曲库", "Add to online library");
            var plus = BareButton(addLabel);
            var option = new MenuFlyoutItem { Text = addLabel, Icon = Symbols.Icon(Symbols.Add, 18) };
            menu.Items.Add(option);
            void Added()
            {
                option.IsEnabled = plus.IsEnabled = false;
                plus.Content = Symbols.Icon(Symbols.Check, 18);
                AutomationProperties.SetName(plus, Tr("已添加到在线曲库", "Added to online library"));
            }
            void Add()
            {
                if (token.IsCancellationRequested || !CurrentAccount(song)) return;
                Added();
                add(song);
            }
            plus.Click += (_, _) => Add();
            option.Click += (_, _) => Add();
            if (added) Added();
            else plus.Content = Symbols.Icon(Symbols.Add, 18);
            plus.IsTabStop = hover == null;
            plus.Opacity = .72;
            plus.Height = plus.Width = 26;
            plus.VerticalAlignment = VerticalAlignment.Center;
            plus.HorizontalAlignment = HorizontalAlignment.Right;
            plus.Margin = new(0, 0, 12, 0);
            target.Margin = new(0, 0, 36, 0);
            face.Children.Add(plus);
            AddDownloadOptions(menu, song);
            target.ContextFlyout = menu;
        }
        // XAML also raises PointerMoved when results are inserted under a still
        // pointer. Preserve keyboard selection until the pointer actually moves.
        if (hover != null) face.PointerMoved += (_, e) =>
        {
            if (token.IsCancellationRequested || panelPointer is not { } previous) return;
            var point = e.GetCurrentPoint(shade).Position;
            if (point.X != previous.X || point.Y != previous.Y) hover();
        };
        return new(face, top, 44);
    }

    private IEnumerable<PaletteItem> MusicItems(string query, bool filter, int pages,
        IReadOnlyList<Song> online, PaletteItem? onlineAction, Action more)
    {
        string library = Tr("音乐库", "Library");
        if (!filter && query.Length == 0)
        {
            foreach (var source in Sources(library)) yield return source;
            foreach (var list in PlaylistItems()) yield return list;
            yield break;
        }
        if (filter)
            yield return new(library, query == "" ? Tr("显示全部歌曲", "Show all") :
                Tr("筛选曲库", "Filter library") + "  " + query, Symbols.Search, () =>
            {
                lib.View.Search = query;
                lib.View.Scroll = 0;
                if (query.Length == 0) lib.View.Category = lib.View.Group = "";
                Refresh();
            });

        bool hasMore = false;
        string last = library;
        int limit = 6 + pages * 20;
        IEnumerable<Shelf> searchIn = filter ? [lib.View] : lib.Clouds.Prepend(lib.Local);
        foreach (var shelf in searchIn)
        {
            string section = shelf == lib.Local ? Tr("本地", "Local") : shelf.Label(Pref.English);
            int shown = 0;
            foreach (var track in shelf.Songs)
            {
                if (!Matches(track.Title + " " + track.Subtitle, query)) continue;
                if (++shown > limit) { hasMore = true; break; }
                last = section;
                yield return new(section, track.Title, Symbols.Music, () =>
                {
                    if (!CurrentAccount(track)) return;
                    player.Play(shelf, track);
                    Locate();
                },
                    Subtitle: track.Subtitle, Cover: track.Cover, CoverUrl: track.Remote?.Art);
            }
        }
        if (!filter)
        {
            int count = 0;
            foreach (var list in PlaylistItems().Where(x => Matches($"{x.Title} {x.Keywords}", query)))
            {
                if (++count > limit) { hasMore = true; break; }
                last = list.Section;
                yield return list;
            }
            if (onlineAction != null)
            {
                last = onlineAction.Section;
                yield return onlineAction;
            }
            foreach (var song in online.Take(limit + 2))
            {
                last = Tr("在线音乐", "Online Music");
                var source = Manager.Installed.FirstOrDefault(p => p.Id == song.Remote?.Provider)?.Name;
                yield return OnlineItem(song, source);
            }
            hasMore |= online.Count > limit + 2;
        }
        if (hasMore) yield return new(last, Tr("查看更多", "Show more"), Symbols.ExpandMore, more, Keep: true);
    }

    private PaletteItem OnlineItem(Song song, string? source) =>
        new(Tr("在线音乐", "Online Music"), song.Title, Symbols.Music, () =>
        {
            if (!CurrentAccount(song)) return;
            var entry = lib.AddOnline(song);
            lib.Online.Search = lib.Online.Group = lib.Online.Category = "";
            lib.Online.Scroll = 0;
            player.Play(lib.Online, entry);
            Locate();
        }, Subtitle: string.Join(" · ", new[] { song.Artist, source }.Where(s => !string.IsNullOrEmpty(s))),
            Cover: song.Cover, Result: song);

    private void AddToHistory(Song song)
    {
        if (!CurrentAccount(song)) return;
        lib.AddOnline(song);
        if (lib.View == lib.Online) Refresh(false);
        else Invalidate();
        Save();
    }
}
