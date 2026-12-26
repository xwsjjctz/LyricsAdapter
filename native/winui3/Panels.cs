// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Text;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static LyricsAdapter.WinUI.Rendering.Paint;
using static System.Math;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private readonly Grid shade = new() { Visibility = Visibility.Collapsed, Background = new SolidColorBrush(Colors.Transparent) };
    private bool PanelOpen => shade.Visibility == Visibility.Visible;
    private Shelf? cycleShelf;
    private double panelW, panelH;
    private CancellationTokenSource? panelLife;
    private static Button Btn(string label, Action action, bool primary = false)
    {
        var b = new Button { Content = label, CornerRadius = new(9), Padding = new(14, 7, 14, 7) };
        if (primary) b.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        AutomationProperties.SetName(b, label);
        b.Click += (_, _) => action();
        return b;
    }
    private static TextBlock Text(string label, double size = 14, int weight = 400, double opacity = 1) => new()
    {
        Text = label,
        FontSize = size,
        FontWeight = new FontWeight { Weight = (ushort)weight },
        Opacity = opacity,
        VerticalAlignment = VerticalAlignment.Center,
        TextWrapping = TextWrapping.WrapWholeWords
    };
    private static StackPanel Stack(double gap = 8, Orientation orientation = Orientation.Vertical) => new() { Orientation = orientation, Spacing = gap };
    private static Grid Pair(FrameworkElement left, FrameworkElement right, double gap = 12)
    {
        var g = new Grid { ColumnSpacing = gap };
        g.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        g.Children.Add(left); g.Children.Add(right); Grid.SetColumn(right, 1);
        return g;
    }
    private static Grid Row(string label, FrameworkElement right, string? hint = null)
    {
        var left = Stack(3);
        left.Children.Add(Text(label, 14, 550));
        if (hint != null) left.Children.Add(Text(hint, 12, 400, .67));
        left.VerticalAlignment = VerticalAlignment.Center;
        var g = Pair(left, right);
        g.Padding = new(10, 7, 10, 7);
        g.MinHeight = 46;
        g.CornerRadius = new(10);
        g.Background = new SolidColorBrush(White(.052));
        AutomationProperties.SetName(right, label);
        return g;
    }
    private static ToggleSwitch Switch(bool on, Action<bool> set)
    {
        var toggle = new ToggleSwitch { IsOn = on, OnContent = "", OffContent = "", MinWidth = 0, Width = 48 };
        toggle.Toggled += (_, _) => set(toggle.IsOn);
        return toggle;
    }
    private static Grid RangeRow(string label, int from, int to, double current, Action<int> changed)
    {
        var slider = new Slider { Minimum = from, Maximum = to, Value = current, Width = 116, StepFrequency = 1, IsThumbToolTipEnabled = false };
        AutomationProperties.SetName(slider, label);
        var number = Text(((int)current).ToString(), 12, 500, .7);
        number.Width = 26;
        slider.ValueChanged += (_, e) => { number.Text = ((int)e.NewValue).ToString(); changed((int)e.NewValue); };
        var line = Stack(10, Orientation.Horizontal);
        line.Children.Add(slider); line.Children.Add(number);
        return Row(label, line);
    }
    private static ScrollViewer ScrollBox(UIElement child, bool horizontal = false) => new()
    {
        Content = child,
        VerticalScrollMode = horizontal ? ScrollMode.Disabled : ScrollMode.Auto,
        HorizontalScrollMode = horizontal ? ScrollMode.Auto : ScrollMode.Disabled,
        VerticalScrollBarVisibility = horizontal ? ScrollBarVisibility.Disabled : ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = horizontal ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled
    };
    private void ResizePanel()
    {
        if (!PanelOpen || scene == null || shade.Children.Count == 0) return;
        var shell = (Grid)shade.Children[0];
        shell.Width = Max(240, Min(panelW, Layout.Width - 32));
        shell.Height = Max(120, Min(panelH, Layout.Height - 84));
        scene.Panel = Box(Layout.Width / 2, Layout.Height / 2, shell.Width, shell.Height);
        scene.Switching = cycleShelf != null;
    }
    private CancellationToken ShowPanel(string title, FrameworkElement content, double height = 478, double width = 640, FrameworkElement? header = null)
    {
        panelLife?.Cancel(); panelLife?.Dispose();
        panelLife = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        recording = null; shortcutHelp = null;
        panelW = width; panelH = height;
        var shell = new Grid
        {
            Padding = new(19, 13, 19, 16),
            RowSpacing = 8,
            Background = new SolidColorBrush(Colors.Transparent),
            CornerRadius = new(22)
        };
        shell.RowDefinitions.Add(new() { Height = GridLength.Auto });
        shell.RowDefinitions.Add(new() { Height = GridLength.Auto });
        shell.RowDefinitions.Add(new() { Height = new GridLength(1, GridUnitType.Star) });
        if (title != "")
        {
            var close = Btn("", ClosePanel);
            close.Content = Symbols.Icon(Symbols.Close, 18);
            close.FontSize = 21; close.Padding = new Thickness(4, 0, 4, 1); close.Width = 32;
            close.Background = new SolidColorBrush(Colors.Transparent);
            close.BorderThickness = new(0);
            AutomationProperties.SetName(close, Tr("关闭", "Close"));
            shell.Children.Add(Pair(Text(title, 18, 650), close));
        }
        if (header != null) { Grid.SetRow(header, 1); shell.Children.Add(header); }
        Grid.SetRow(content, 2);
        shell.Children.Add(content);
        shade.Children.Clear(); shade.Children.Add(shell);
        shade.Visibility = Visibility.Visible;
        shade.PointerPressed -= Dismiss;
        shade.PointerPressed += Dismiss;
        ResizePanel(); StyleWindow(); Invalidate();
        return panelLife.Token;
    }
    private void Dismiss(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, shade)) ClosePanel();
    }
    private void ClosePanel()
    {
        if (!PanelOpen) return;
        panelLife?.Cancel(); panelLife?.Dispose(); panelLife = null;
        cycleShelf = null; recording = null; shortcutHelp = null;
        shade.Visibility = Visibility.Collapsed; shade.Children.Clear();
        if (scene != null) { scene.Panel = default; scene.Switching = false; }
        StyleWindow(); FocusCanvas(); Save(); Invalidate();
    }
    private void Cycle(int delta)
    {
        var choices = lib.Shelves.Where(s => s.Songs.Count > 0 || s == lib.Local).ToList();
        int n = choices.IndexOf(cycleShelf ?? lib.View);
        cycleShelf = choices[(Max(0, n) + choices.Count + delta) % choices.Count];
        var row = Stack(8, Orientation.Horizontal);
        foreach (var s in choices)
        {
            var button = Btn(s.Label(Pref.English) + "\n" + s.Songs.Count, () => Browse(s), s == cycleShelf);
            button.MinHeight = 82;
            row.Children.Add(button);
        }
        ShowPanel("", ScrollBox(row, true), 144, Min(900, choices.Count * 136 + 50));
    }
    private void Palette(bool search)
    {
        var input = new TextBox
        {
            PlaceholderText = search ? Tr("搜索当前曲库", "Search this library") : Tr("搜索歌曲或输入命令", "Find tracks or commands"),
            Text = search ? lib.View.Search : "",
            CornerRadius = new(11),
            Height = 42,
            FontSize = 16
        };
        AutomationProperties.SetName(input, input.PlaceholderText);
        var list = new ListView { SelectionMode = ListViewSelectionMode.Single, IsItemClickEnabled = true };
        var actions = new List<Action>();
        void Add(string icon, string label, Action run, string extra = "")
        {
            var row = Stack(12, Orientation.Horizontal);
            row.Height = 44;
            row.Children.Add(Symbols.Icon(icon, 19));
            var name = Text(label, 14, 500);
            name.TextWrapping = TextWrapping.NoWrap; name.TextTrimming = TextTrimming.CharacterEllipsis;
            name.MaxWidth = Max(100, Min(392, Layout.Width - 206));
            row.Children.Add(name);
            if (extra.Length > 0) row.Children.Add(Text(extra, 12, 400, .59));
            AutomationProperties.SetName(row, label);
            list.Items.Add(row); actions.Add(run);
        }
        void Update()
        {
            var query = input.Text.Trim();
            actions.Clear(); list.Items.Clear();
            bool Match(string item) => item.Contains(query, StringComparison.OrdinalIgnoreCase);
            if (!search)
            {
                foreach (var shelf in lib.Shelves)
                    if (Match(shelf.Label(Pref.English))) Add(shelf == lib.Cloud ? Symbols.Cloud : shelf == lib.Online ? Symbols.Online : Symbols.Playlist, shelf.Label(Pref.English), () => Browse(shelf), shelf.Songs.Count.ToString());
                void Command(string glyph, string name, Action run, string shortcut = "")
                {
                    if (Match(name) || Match(shortcut)) Add(glyph, name, run, shortcut);
                }
                Command(Symbols.Upload, Tr("导入文件", "Import files"), () => Import(false), DisplayBinding("importMusic"));
                Command(Symbols.Folder, Tr("导入文件夹", "Import folder"), () => Import(true), DisplayBinding("importFolder"));
                Command(Pref.List ? Symbols.Cards : Symbols.List, Pref.List ? Tr("切换到海报墙", "Poster wall") : Tr("切换到列表", "Song list"), ToggleLayout, DisplayBinding("layout"));
                Command(Pref.Light ? Symbols.Dark : Symbols.Light, Tr("黑白切换", "Toggle appearance"), () => { Pref.Light = !Pref.Light; StyleWindow(); });
                Command(Symbols.Locate, Tr("定位到当前播放", "Locate current track"), Locate, DisplayBinding("locate"));
                Command(Symbols.ExpandMore, Tr("专注模式", "Focus"), ToggleFocus, DisplayBinding("toggleFocusMode"));
                Command(Symbols.Play, Tr("播放全部", "Play all"), () => PlayAll(false));
                Command(Symbols.Shuffle, Tr("随机播放", "Shuffle"), () => PlayAll(true));
                Command(Symbols.Artist, Tr("按艺术家浏览", "Browse artists"), () => Groups("artist"));
                Command(Symbols.Album, Tr("按专辑浏览", "Browse albums"), () => Groups("album"));
                Command(Symbols.Add, Tr("新建歌单", "New playlist"), () => NewList(null));
                Command(Symbols.Cloud, Tr("连接云端曲库", "Connect cloud"), () => Settings(2));
                Command(Symbols.Online, Tr("在线搜索", "Online search"), () => Online(""));
                Command(Symbols.Settings, Tr("设置", "Settings"), () => Settings(), DisplayBinding("gotoSettings"));
            }
            if (search) Add(Symbols.Search, query == "" ? Tr("显示全部歌曲", "Show all") : Tr("筛选曲库", "Filter library") + "  " + query, () =>
            {
                lib.View.Search = query; lib.View.Scroll = 0;
                if (query == "") lib.View.Category = lib.View.Group = "";
                Refresh();
            });
            else if (query.Length > 0) Add(Symbols.Online, Tr("在线搜索", "Search online") + "  " + query, () => Online(query));
            foreach (var shelf in search ? new[] { lib.View } : new[] { lib.Local, lib.Cloud, lib.Online })
            {
                foreach (var song in shelf.Songs.Where(s => Match(s.Title) || Match(s.Artist) || Match(s.Album)).Take(80))
                    Add(Symbols.Music, song.Title + "  ·  " + song.Artist, () => { player.Play(shelf, song); Locate(); }, Clock(song.Duration));
            }
            if (actions.Count > 0) list.SelectedIndex = 0;
        }
        void Run(int i)
        {
            if ((uint)i >= actions.Count) return;
            var action = actions[i]; ClosePanel(); action();
        }
        list.ItemClick += (_, e) => Run(list.Items.IndexOf(e.ClickedItem));
        input.TextChanged += (_, _) => Update();
        input.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter) { Run(list.SelectedIndex); e.Handled = true; }
            else if (e.Key is VirtualKey.Up or VirtualKey.Down && actions.Count > 0)
            {
                list.SelectedIndex = Clamp(list.SelectedIndex + (e.Key == VirtualKey.Down ? 1 : -1), 0, actions.Count - 1);
                list.ScrollIntoView(list.SelectedItem); e.Handled = true;
            }
        };
        ShowPanel("", list, 494, 640, input); Update();
        DispatcherQueue.TryEnqueue(() => { input.Focus(FocusState.Programmatic); input.SelectAll(); });
    }
    private void PlayAll(bool shuffle)
    {
        if (scene?.Visible is not { Count: > 0 } rows) return;
        Pref.Mode = shuffle ? PlaybackMode.Random : PlaybackMode.Order;
        player.Play(lib.View, rows[shuffle ? Random.Shared.Next(rows.Count) : 0], rows);
    }
    private void Groups(string group)
    {
        var rows = Stack();
        rows.Children.Add(Btn(Tr("全部歌曲", "All songs"), () => Choose("")));
        void Choose(string name)
        {
            lib.View.Group = group; lib.View.Category = name; lib.View.Search = ""; lib.View.Scroll = 0;
            ClosePanel(); Refresh();
        }
        foreach (var g in lib.View.Songs.GroupBy(s => group == "artist" ? s.Artist : s.Album).Where(g => g.Key.Length > 0).OrderBy(g => g.Key))
            rows.Children.Add(Btn(g.Key + "  ·  " + g.Count(), () => Choose(g.Key)));
        ShowPanel(group == "artist" ? Tr("艺术家", "Artists") : Tr("专辑", "Albums"), ScrollBox(rows));
    }
    private void Settings(int tab = 0)
    {
        var names = new[] { Tr("通用", "General"), Tr("专注模式", "Focus"), Tr("云端曲库", "Cloud"), Tr("插件", "Plugins"), Tr("快捷键", "Shortcuts") };
        var tabs = Stack(6, Orientation.Horizontal);
        for (int i = 0; i < names.Length; i++)
        {
            int index = i;
            tabs.Children.Add(Btn(names[i], () => Settings(index), i == tab));
        }
        var body = Stack(6);
        FrameworkElement navigation = ScrollBox(tabs, true);
        if (Layout.Width < 540 || (Pref.English && Layout.Width < 620))
        {
            var picker = new ComboBox { ItemsSource = names, SelectedIndex = tab, HorizontalAlignment = HorizontalAlignment.Stretch };
            AutomationProperties.SetName(picker, Tr("设置分类", "Settings category"));
            picker.SelectionChanged += (_, _) => { if (picker.SelectedIndex >= 0 && picker.SelectedIndex != tab) Settings(picker.SelectedIndex); };
            navigation = picker;
        }
        var token = ShowPanel(Tr("设置", "Settings"), ScrollBox(body), 508, 640, navigation);
        void Toggle(string name, bool v, Action<bool> set) => body.Children.Add(Row(name, Switch(v, x => { set(x); Invalidate(); })));
        switch (tab)
        {
            case 0:
                Toggle(Tr("浅色外观", "Light appearance"), Pref.Light, x => { Pref.Light = x; StyleWindow(); });
                Toggle(Tr("列表布局", "List view"), Pref.List, _ => ToggleLayout());
                TaskbarSettings(body);
                body.Children.Add(Row(Tr("界面语言", "Display language"), Btn(Pref.English ? "简体中文" : "English", () =>
                {
                    Pref.English = !Pref.English; StyleWindow(); Settings();
                })));
                body.Children.Add(Row("LyricsAdapter · WinUI 3", Btn(Tr("检查更新", "Check for updates"), CheckUpdates)));
                body.Children.Add(Text(Tr("本地数据独立保存，不会修改 Electron 曲库或原始音频。", "Your library is stored separately. Electron data and original audio are read-only."), 12, 400, .7));
                break;
            case 1:
                Toggle(Tr("动态流光背景", "Flowing artwork"), Pref.Flow, x => Pref.Flow = x);
                Toggle(Tr("液态玻璃展开", "Glass expansion"), Pref.Glass, x => Pref.Glass = x);
                Toggle(Tr("逐字歌词", "Word-by-word lyrics"), Pref.WordSync, x => Pref.WordSync = x);
                Toggle(Tr("虚化非当前行", "Blur inactive lines"), Pref.BlurLines, x => Pref.BlurLines = x);
                body.Children.Add(RangeRow(Tr("歌词字号", "Text size"), 16, 64, Pref.FontSize, x => Pref.FontSize = x));
                body.Children.Add(RangeRow(Tr("行间距", "Line spacing"), 0, 80, Pref.LineGap, x => Pref.LineGap = x));
                body.Children.Add(RangeRow(Tr("背景不透明度", "Backdrop opacity"), 0, 100, Pref.BackdropOpacity * 100, x => Pref.BackdropOpacity = x / 100d));
                body.Children.Add(RangeRow(Tr("静态背景模糊", "Static blur"), 0, 160, Pref.Blur, x => Pref.Blur = x));
                if (lib.Current is { } track) CaptionSettings(body, track);
                if (player.Captions.Lines.Length > 0)
                    body.Children.Add(Row(Tr("歌词翻译", "Lyrics translation"), Btn(Tr("选择插件", "Choose provider"), Translation)));
                break;
            case 2: CloudSettings(body, token); break;
            case 3: Plugins(body, token); break;
            case 4: Shortcuts(body); break;
        }
    }
    partial void CloudSettings(StackPanel body, CancellationToken token);
    partial void Plugins(StackPanel body, CancellationToken token);
    partial void Online(string query);
    partial void Shortcuts(StackPanel body);
}
