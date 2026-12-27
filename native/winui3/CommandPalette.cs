// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private TextBox PaletteInput()
    {
        var input = new TextBox
        {
            Padding = new(0, 4, 0, 0), BorderThickness = new(0), Background = ClearBrush(),
            MinHeight = 0, MinWidth = 0, Height = 32, FontSize = 16, VerticalAlignment = VerticalAlignment.Center,
            PlaceholderForeground = Tone(.55), TextWrapping = TextWrapping.NoWrap,
            IsSpellCheckEnabled = false, IsTextPredictionEnabled = false, MaxLength = 1024
        };
        foreach (var key in new[] { "TextControlBackground", "TextControlBackgroundFocused",
            "TextControlBackgroundPointerOver", "TextControlBorderBrush", "TextControlBorderBrushFocused",
            "TextControlBorderBrushPointerOver" })
            input.Resources[key] = ClearBrush();
        input.Resources["TextControlThemeMinHeight"] = 0d;
        return input;
    }

    private void Palette(bool search)
    {
        bool features = false, composing = false;
        int index = -1, pages = 0;
        int displayLimit = 100;
        var items = new List<PaletteItem>();
        var rows = new List<PaletteRow>();
        var results = new List<Song>();
        PluginInfo[]? sources = null;
        var input = PaletteInput();
        var parents = new Stack<PaletteItem>();
        var library = Tab(Tr("音乐库", "Library"), null);
        var commands = Tab(Tr("功能", "Features"), null);
        var modes = Stack(0, Orientation.Horizontal);
        modes.HorizontalAlignment = HorizontalAlignment.Left;
        modes.Background = Tone(.12);
        modes.CornerRadius = new(6);
        modes.Padding = new(1);
        library.Button.IsTabStop = commands.Button.IsTabStop = false;
        modes.Children.Add(library.Button);
        modes.Children.Add(commands.Button);
        var head = Pair(modes, SingleLine(Tr("⇥ 切换模式", "⇥ switch mode"), 11, 400, .545));
        head.Padding = new(12, 10, 16, 0);
        var glyph = Symbols.Icon(Symbols.Search, 20);
        glyph.Opacity = .55;
        var trail = SingleLine("", 15, 600, .78);
        var line = new Grid
        {
            Padding = new(18, 10, 18, 9), Height = 52,
            BorderBrush = Tone(.08), BorderThickness = new(0, 0, 0, 1)
        };
        var loading = new ProgressRing
        {
            IsActive = false, Width = 18, Height = 18, Foreground = Accent, Visibility = Visibility.Collapsed
        };
        foreach (var child in new FrameworkElement[] { glyph, trail, input, loading })
        {
            line.ColumnDefinitions.Add(new() { Width = child == input ? new(1, GridUnitType.Star) : GridLength.Auto });
            Grid.SetColumn(child, line.Children.Count);
            line.Children.Add(child);
        }
        glyph.Margin = new(0, 0, 10, 0);
        trail.Margin = new(0, 0, 10, 0);
        line.SizeChanged += (_, e) => trail.MaxWidth = Max(80, e.NewSize.Width * .42);
        var header = Stack(0);
        header.Children.Add(head);
        header.Children.Add(line);
        var list = Stack(0);
        list.Padding = new(6);
        var scroll = SheetScroll(list);
        var shell = Frame(Tr("命令面板", "Command palette"), header, scroll, false);
        var token = MountPanel(shell, SheetKind.Palette, 640, 212);
        CancellationTokenSource? request = null, thumbnails = null;
        token.Register(() =>
        {
            request?.Cancel(); request?.Dispose();
            thumbnails?.Cancel(); thumbnails?.Dispose();
        });
        string message = "";
        string Query() => input.Text.Trim();
        void Refocus()
        {
            if (!token.IsCancellationRequested) input.Focus(FocusState.Programmatic);
        }
        void Select(int next, bool reveal)
        {
            if (next == index || (uint)next >= rows.Count) return;
            void Set(PaletteRow row, bool active)
            {
                row.Face.Background = active ? new Microsoft.UI.Xaml.Media.SolidColorBrush(Rgb(43, 119, 255, .22)) : ClearBrush();
            }
            if (index >= 0) Set(rows[index], false);
            index = next;
            var current = rows[index];
            Set(current, true);
            AutomationProperties.SetItemStatus(input, items[index].Title);
            if (!reveal) return;
            double offset = scroll.VerticalOffset;
            if (current.Top < offset) offset = index == 0 ? 0 : current.Top;
            else if (current.Top + current.Height > offset + scroll.ViewportHeight)
                offset = current.Top + current.Height - scroll.ViewportHeight + 4;
            scroll.ChangeView(null, Max(0, offset), null, true);
        }
        void Run(int i)
        {
            if ((uint)i >= items.Count || token.IsCancellationRequested) return;
            var item = items[i];
            if (item.Children != null)
            {
                parents.Push(item);
                Reset();
            }
            else if (item.Keep)
            {
                item.Run?.Invoke();
                if (token.IsCancellationRequested) return;
                PaintList(i);
                Refocus();
                Save();
            }
            else
            {
                ClosePanel();
                item.Run?.Invoke();
            }
        }
        void PaintList(int keep = -1)
        {
            if (token.IsCancellationRequested) return;
            // A theme command can update the current palette without remounting it.
            library.Mark!.Background = commands.Mark!.Background = loading.Foreground = Accent;
            modes.Background = Tone(.12);
            input.PlaceholderForeground = Tone(.55);
            line.BorderBrush = Tone(.08);
            library.Select(!features);
            commands.Select(features);
            glyph.Glyph = features ? Symbols.Bolt : Symbols.Search;
            glyph.Opacity = .55;
            trail.Text = string.Join(" › ", parents.Reverse().Select(p => p.Title)) + " ›";
            trail.Visibility = parents.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            input.PlaceholderText = features ? Tr("搜索功能", "Search features") :
                search ? Tr("搜索当前曲库", "Search this library") :
                Tr("搜索歌曲、歌手、专辑或歌单", "Search songs, artists, albums or playlists");
            AutomationProperties.SetName(input, input.PlaceholderText);
            thumbnails?.Cancel(); thumbnails?.Dispose();
            thumbnails = CancellationTokenSource.CreateLinkedTokenSource(token);
            items.Clear(); rows.Clear(); list.Children.Clear(); index = -1;
            string query = Query();
            IEnumerable<PaletteItem> entries = features ? FindCommands(parents.FirstOrDefault(), query) :
                MusicItems(query, search, pages, results, OnlineAction(query), () => pages++);
            items.AddRange(entries.Take(displayLimit + 1));
            if (items.Count > displayLimit)
                items[^1] = new(items[^1].Section, Tr("查看更多", "Show more"), Symbols.ExpandMore,
                    () => displayLimit += 100, Keep: true);
            string? group = null;
            double height = 12;
            for (int i = 0; i < items.Count; ++i)
            {
                var item = items[i];
                if (group != item.Section)
                {
                    group = item.Section;
                    var section = SingleLine(group, 11, 600, .54);
                    section.Height = 18;
                    section.Margin = new(12, 7, 12, 3);
                    list.Children.Add(section);
                    height += 28;
                }
                int pos = i;
                var row = ResultRow(item, height - 6, () => Select(pos, false), () => Run(pos),
                    song => { AddToHistory(song); PaintList(pos); Refocus(); }, thumbnails.Token);
                rows.Add(row);
                list.Children.Add(row.Face);
                height += row.Height;
            }
            if (items.Count == 0 || message.Length > 0)
            {
                var empty = Text(message.Length > 0 ? message : loading.IsActive ?
                    Tr("正在搜索…", "Searching…") : Tr("未找到结果", "No results found"), 13, 400, .62);
                empty.TextAlignment = TextAlignment.Center;
                empty.Height = 68;
                empty.Padding = new(12, 24, 12, 0);
                list.Children.Add(empty);
                height += 68;
            }
            panelH = Min(560, height + 84);
            ResizePanel();
            if (keep < 0) scroll.ChangeView(null, 0, null, true);
            Select(Clamp(keep, 0, Max(0, rows.Count - 1)), false);
            Invalidate();
        }
        void Busy(bool value)
        {
            loading.IsActive = value;
            loading.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        }
        PaletteItem? OnlineAction(string query)
        {
            // Only an explicit search sends text to a provider or starts Node.
            if (preview || search || query.Length == 0 || !PluginManager.Available || results.Count > 0) return null;
            try { sources ??= Manager.Installed.Where(p => p.Enabled && p.Music).ToArray(); }
            catch (Exception ex) { sources = []; Paths.Log("list music providers", ex); }
            if (sources.Length == 0) return null;
            string title = loading.IsActive ? Tr("正在搜索…", "Searching…") : Tr($"在线搜索「{query}」", $"Search online for “{query}”");
            return new(Tr("在线音乐", "Online Music"), title, Symbols.Online, () =>
            {
                if (loading.IsActive) return;
                message = "";
                Busy(true);
                request?.Dispose();
                request = CancellationTokenSource.CreateLinkedTokenSource(token);
                _ = OnlineResults(sources, query, request.Token);
            }, Subtitle: string.Join(" · ", sources.Select(p => p.Name)), Keep: true);
        }
        async Task OnlineResults(PluginInfo[] providers, string query, CancellationToken ct)
        {
            try
            {
                foreach (var source in providers)
                {
                    var found = await Providers.Search(source.Id, query, ct);
                    ct.ThrowIfCancellationRequested();
                    results.AddRange(found.Where(CurrentAccount).DistinctBy(song => song.Id));
                }
                if (results.Count == 0) message = Tr("未找到结果", "No results found");
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { return; }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested) message = Explain(ex);
            }
            finally
            {
                if (!ct.IsCancellationRequested) { Busy(false); PaintList(index); }
            }
        }
        void RefreshQuery()
        {
            if (token.IsCancellationRequested) return;
            request?.Cancel(); request?.Dispose(); request = null;
            Busy(false);
            displayLimit = 100;
            pages = 0; results.Clear(); message = "";
            PaintList();
        }
        void Reset()
        {
            if (input.Text.Length == 0) RefreshQuery();
            else input.Text = "";
            Refocus();
        }
        void SwitchMode(bool next)
        {
            if (token.IsCancellationRequested) return;
            if (features != next)
            {
                features = next;
                search = false;
                parents.Clear();
                RefreshQuery();
            }
            Refocus();
        }
        bool? Handle(KeyRoutedEventArgs e)
        {
            if (composing) return null;
            switch (e.Key)
            {
                case VirtualKey.Tab: SwitchMode(!features); return true;
                case VirtualKey.Down: Select(index + 1 < rows.Count ? index + 1 : 0, true); return true;
                case VirtualKey.Up: Select(index > 0 ? index - 1 : rows.Count - 1, true); return true;
                case VirtualKey.Enter: Run(index); return true;
                case VirtualKey.Back when input.Text.Length == 0 && parents.Count > 0:
                case VirtualKey.Escape when parents.Count > 0:
                    parents.Pop(); Reset(); return true;
                case VirtualKey.Escape when input.Text.Length > 0: Reset(); return true;
                default: return false;
            }
        }
        library.Button.Click += (_, _) => SwitchMode(false);
        commands.Button.Click += (_, _) => SwitchMode(true);
        panelKey = Handle;
        catalogChanged = () => PaintList(index);
        input.TextCompositionStarted += (_, _) => composing = true;
        input.TextCompositionEnded += (_, _) => { composing = false; RefreshQuery(); };
        input.TextChanged += (_, _) => { if (!composing) RefreshQuery(); };
        if (search) input.Text = lib.View.Search;
        RefreshQuery();
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!token.IsCancellationRequested) { Refocus(); input.SelectAll(); }
        });
    }
}
