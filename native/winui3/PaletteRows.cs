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
    private sealed record PaletteRow(Grid Face, Border Mark, double Top, double Height);
    private readonly SemaphoreSlim thumbnailReads = new(4);

    private async void LoadThumbnail(Grid holder, string path, string? remote, CancellationToken token)
    {
        try
        {
            await thumbnailReads.WaitAsync(token);
            try
            {
                if (!File.Exists(path) && remote is { Length: > 0 })
                    await OnlineProvider.CacheArtwork(remote, path, token);
                if (token.IsCancellationRequested || !File.Exists(path)) return;
                using var stream = File.OpenRead(path);
                using var source = stream.AsRandomAccessStream();
                var thumbnail = new BitmapImage { DecodePixelWidth = 96 };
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

    private PaletteRow ResultRow(PaletteItem item, double top, Action hover, Action run,
        Action<Song> add, CancellationToken token)
    {
        double height = item.Subtitle.Length == 0 ? 40 : 49;
        var face = new Grid { Height = height, CornerRadius = new(4), Background = ClearBrush() };
        var mark = new Border
        {
            Height = 16, Width = 3, HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center, CornerRadius = new(2), Background = Accent,
            Visibility = Visibility.Collapsed
        };
        face.Children.Add(mark);
        var icon = Symbols.Icon(item.Glyph, 18);
        icon.Opacity = .78;
        var art = new Grid
        {
            Width = 30, Height = 30, CornerRadius = new(4), Background = Tone(.06),
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left
        };
        art.Children.Add(icon);
        if (item.Cover is { Length: > 0 } path)
            art.Loaded += (_, _) => LoadThumbnail(art, path, item.Result?.Remote?.Art, token);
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
        var content = new Grid { ColumnSpacing = 10, Margin = new(12, 0, 12, 0) };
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
        target.IsTabStop = false;
        target.Resources["ButtonBackgroundPointerOver"] = ClearBrush();
        target.Resources["ButtonBackgroundPressed"] = Tone(.06);
        face.Children.Add(target);
        if (item.Result is { } song)
        {
            bool added = lib.Online.Songs.Any(x => x.Id == song.Id);
            var plus = BareButton(Tr("添加到在线列表", "Add to online list"), () => add(song));
            plus.Content = Symbols.Icon(added ? Symbols.Check : Symbols.Add, 18);
            plus.IsTabStop = false;
            plus.Opacity = .72;
            plus.IsEnabled = !added;
            if (added) AutomationProperties.SetName(plus, Tr("已添加到在线列表", "Added to online list"));
            plus.Height = plus.Width = 26;
            plus.VerticalAlignment = VerticalAlignment.Center;
            plus.HorizontalAlignment = HorizontalAlignment.Right;
            plus.Margin = new(0, 0, 12, 0);
            target.Margin = new(0, 0, 36, 0);
            face.Children.Add(plus);
            var menu = new MenuFlyout();
            foreach (var quality in new[] { "128", "320", "flac" })
            {
                string option = quality == "flac" ? "FLAC" : quality + "kbps";
                Item(menu, Tr("下载 ", "Download ") + option, () => DownloadTrack(song, quality));
            }
            target.ContextFlyout = menu;
        }
        // XAML also raises PointerMoved when results are inserted under a still
        // pointer. Preserve keyboard selection until the pointer actually moves.
        face.PointerMoved += (_, e) =>
        {
            if (token.IsCancellationRequested || panelPointer is not { } previous) return;
            var point = e.GetCurrentPoint(shade).Position;
            if (point.X != previous.X || point.Y != previous.Y) hover();
        };
        return new(face, mark, top, height);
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
        foreach (var shelf in filter ? new[] { lib.View } : new[] { lib.Local, lib.Cloud })
        {
            string section = shelf == lib.Local ? Tr("本地", "Local") :
                shelf == lib.Cloud ? Tr("云端", "Cloud") : shelf.Label(Pref.English);
            int shown = 0;
            foreach (var track in shelf.Songs)
            {
                if (!Matches(track.Title + " " + track.Subtitle, query)) continue;
                if (++shown > limit) { hasMore = true; break; }
                last = section;
                yield return new(section, track.Title, Symbols.Music, () => { player.Play(shelf, track); Locate(); },
                    Subtitle: track.Subtitle, Cover: track.Cover);
            }
        }
        if (!filter)
        {
            int count = 0;
            foreach (var list in PlaylistItems().Where(x => Matches(x.Title, query)))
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
                yield return new(last, song.Title, Symbols.Download, () =>
                {
                    AddToHistory(song);
                    player.Play(lib.Online, song);
                    Locate();
                }, Subtitle: string.Join(" · ", new[] { song.Artist, source }.Where(s => !string.IsNullOrEmpty(s))),
                    Cover: song.Cover, Result: song);
            }
            hasMore |= online.Count > limit + 2;
        }
        if (hasMore) yield return new(last, Tr("查看更多", "Show more"), Symbols.ExpandMore, more, Keep: true);
    }

    private void AddToHistory(Song song)
    {
        if (lib.Online.Songs.All(s => s.Id != song.Id)) lib.Online.Songs.Insert(0, song);
        if (lib.View == lib.Online) Refresh(false);
    }
}
