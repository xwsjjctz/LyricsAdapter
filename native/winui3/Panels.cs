// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Microsoft.UI.Xaml.Input;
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
    private double panelW, panelH, sheetStart;
    private SheetKind sheet;
    private Func<KeyRoutedEventArgs, bool?>? panelKey;
    private Action? endRecording;
    private Rect panelFrame;
    private Point? panelPointer;
    private CancellationTokenSource? panelLife;
    private static Button Btn(string label, Action? action = null, bool primary = false)
    {
        var b = new Button { Content = label, CornerRadius = new(9), Padding = new(14, 7, 14, 7) };
        if (primary) b.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        AutomationProperties.SetName(b, label);
        if (action != null) b.Click += (_, _) => action();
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
        bool floating = sheet != SheetKind.Default;
        bool switching = cycleShelf != null;
        double available = Layout.Height - (switching ? 132 : 84);
        shell.Height = Max(120, Min(panelH, floating ? Layout.Height * .72 : available));
        double top = floating ? Layout.Height * .14 : (Layout.Height - shell.Height) / 2 - (switching ? 46 : 0);
        shell.Margin = new(0, top, 0, 0);
        panelFrame = new((Layout.Width - shell.Width) / 2, top, shell.Width, shell.Height);
        scene.Switching = switching;
        // Apply the same unscaled contour to the foreground. XAML scales
        // this clip with the shell as the Win2D background opens.
        var visual = ElementCompositionPreview.GetElementVisual(shell);
        var compositor = visual.Compositor;
        using var outline = PanelShape(canvas, new(0, 0, shell.Width, shell.Height), scene.PanelRadius);
        var geometry = compositor.CreatePathGeometry(new CompositionPath(outline));
        visual.Clip = compositor.CreateGeometricClip(geometry);
        scene.Sheet = sheet;
        PlacePanel(Now);
    }
    // Animate the XAML foreground and its Win2D lens from one clock and rectangle.
    private void PlacePanel(double now)
    {
        if (scene == null || !PanelOpen || shade.Children[0] is not Grid shell) return;
        float t = sheet == SheetKind.Default || scene.Reduced ? 1 :
            Ease((now - sheetStart) / (sheet == SheetKind.Settings ? .18 : .16), .2, .2, .8);
        shell.Opacity = scene.PanelOpacity = t;
        double scale = .985 + .015 * t, y = (sheet == SheetKind.Settings ? 10 : -6) * (1 - t);
        scene.PanelScale = (float)scale;
        if (shell.RenderTransform is CompositeTransform transform)
        {
            transform.ScaleX = transform.ScaleY = scale;
            transform.TranslateY = y;
        }
        scene.Panel = Box(panelFrame.MidX(), panelFrame.MidY() + y, panelFrame.Width * scale, panelFrame.Height * scale);
    }
    private CancellationToken MountPanel(Grid shell, SheetKind kind, double width, double height)
    {
        catalogChanged = null;
        panelLife?.Cancel(); panelLife?.Dispose();
        panelLife = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        recording = null; endRecording = null; panelKey = null;
        panelW = width; panelH = height;
        scene?.SetNavigation(default, default, Now);
        if (!PanelOpen && scene != null)
        {
            scene.HideVolume();
            scene.PanelPointer = scene.Pointer;
            scene.Pointer = new(-100, -100);
        }
        sheetStart = PanelOpen && sheet == kind ? -1 : Now;
        sheet = kind;
        if (kind != SheetKind.Default && scene?.Reduced == false && sheetStart >= 0)
            timer.Interval = TimeSpan.FromMilliseconds(16);
        shell.HorizontalAlignment = HorizontalAlignment.Center;
        shell.VerticalAlignment = VerticalAlignment.Top;
        shell.RenderTransformOrigin = new(.5, .5);
        shell.RenderTransform = new CompositeTransform();
        shade.Children.Clear(); shade.Children.Add(shell);
        shade.Visibility = Visibility.Visible;
        shade.PointerPressed -= Dismiss;
        shade.PointerPressed += Dismiss;
        ResizePanel(); StyleWindow(); Invalidate();
        return panelLife.Token;
    }
    private CancellationToken ShowPanel(string title, FrameworkElement content, double height = 478, double width = 640, FrameworkElement? header = null)
    {
        var shell = new Grid
        {
            Padding = new(19, 13, 19, 16),
            RowSpacing = 8,
            Background = new SolidColorBrush(Colors.Transparent)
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
        return MountPanel(shell, SheetKind.Default, width, height);
    }
    private void Dismiss(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, shade)) ClosePanel();
    }
    private void ClosePanel()
    {
        if (!PanelOpen) return;
        catalogChanged = null;
        panelLife?.Cancel(); panelLife?.Dispose(); panelLife = null;
        cycleShelf = null; recording = null; endRecording = null; panelKey = null;
        panelPointer = null;
        shade.Visibility = Visibility.Collapsed; shade.Children.Clear();
        if (scene != null) { scene.Panel = default; scene.Switching = false; }
        StyleWindow(); FocusCanvas(); Save(); Invalidate();
    }
    private void Cycle(int delta)
    {
        var choices = lib.VisibleShelves.Where(s => !s.IsCatalogError).ToList();
        int n = choices.IndexOf(cycleShelf ?? lib.View);
        if (n < 0) n = delta > 0 ? -1 : 0;
        cycleShelf = choices[(n + choices.Count + delta) % choices.Count];
        double size = Min(Layout.Width, Layout.Height) / 100;
        double item = Floor(Clamp(16 * size, 96, 144));
        double art = Round(Clamp(12 * size, 56, 96));
        double font = Round(Clamp(1.8 * size, 12, 14));
        double height = art + 32 + Ceiling(font * 1.25) + 2 * Round(Clamp(1.5 * size, 8, 12));
        double available = Layout.Width - 2 * Clamp(.03 * Layout.Width, 16, 20);
        int columns = Clamp((int)Floor((available - 18) / (item + 8)), 1, Min(5, choices.Count));
        int rows = (choices.Count + columns - 1) / columns;
        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        for (int i = 0; i < columns; i++) grid.ColumnDefinitions.Add(new());
        for (int i = 0; i < rows; i++) grid.RowDefinitions.Add(new() { Height = new(height) });
        var scroll = SheetScroll(grid);
        for (int i = 0; i < choices.Count; i++)
        {
            var shelf = choices[i];
            bool active = shelf == cycleShelf;
            string name = shelf == lib.Local ? Tr("本地", "Local") :
                shelf == lib.Online ? Tr("在线播放记录", "Online History") : shelf.Label(Pref.English);
            string glyph = shelf == lib.Local ? Symbols.Drive : shelf == lib.Online ? Symbols.History :
                shelf.IsCloud ? Symbols.Cloud : Symbols.Playlist;
            var icon = Symbols.Icon(glyph, art * .44);
            icon.Opacity = .65;
            var image = ArtworkTile(art);
            image.Children.Add(icon);
            if (shelf.IsCollection && shelf.Cover is { Length: > 0 } path)
                image.Loaded += (_, _) => { if (panelLife != null) LoadThumbnail(image, path, shelf.CoverUrl, panelLife.Token); };
            var label = SingleLine(name, font, 600);
            label.TextAlignment = TextAlignment.Center;
            label.Margin = new(0, 12, 0, 6);
            var count = SingleLine(shelf.CountLabel(Pref.English), 11, 400, .58);
            count.TextAlignment = TextAlignment.Center;
            var stack = Stack(0);
            stack.VerticalAlignment = VerticalAlignment.Center;
            stack.Children.Add(image);
            stack.Children.Add(label);
            stack.Children.Add(count);
            var button = BareButton(name + " " + count.Text, () => Browse(shelf));
            button.HorizontalAlignment = HorizontalAlignment.Stretch;
            button.VerticalAlignment = VerticalAlignment.Stretch;
            button.Content = stack;
            button.Padding = new(7, 0, 7, 0);
            button.CornerRadius = new(20);
            button.BorderThickness = new(1);
            button.BorderBrush = active ? Tone(.22) : ClearBrush();
            button.Background = active ? Tone(.14) : ClearBrush();
            Grid.SetRow(button, i / columns);
            Grid.SetColumn(button, i % columns);
            grid.Children.Add(button);
            if (active) button.Loaded += (_, _) => button.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
        }
        var hint = SingleLine(Tr("松开 Ctrl 确认 · Shift 反向 · Esc 取消", "Release Ctrl to switch · Shift reverses · Esc cancels"), 11, 400, .58);
        hint.TextAlignment = TextAlignment.Center;
        var shell = new Grid { Background = ClearBrush(), Padding = new(13, 16, 13, 10), RowSpacing = 10 };
        shell.RowDefinitions.Add(new());
        shell.RowDefinitions.Add(new() { Height = GridLength.Auto });
        shell.Children.Add(scroll);
        shell.Children.Add(hint);
        Grid.SetRow(hint, 1);
        MountPanel(shell, SheetKind.Default, columns * (item + 8) + 18, rows * (height + 8) + 44);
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
            lib.View.Group = name.Length == 0 ? "" : group; lib.View.Category = name; lib.View.Search = ""; lib.View.Scroll = 0;
            ClosePanel(); Refresh();
        }
        foreach (var g in lib.View.Songs.GroupBy(s => group == "artist" ? s.Artist : s.Album).Where(g => g.Key.Length > 0).OrderBy(g => g.Key))
            rows.Children.Add(Btn(g.Key + "  ·  " + g.Count(), () => Choose(g.Key)));
        ShowPanel(group == "artist" ? Tr("艺术家", "Artists") : Tr("专辑", "Albums"), ScrollBox(rows));
    }
    partial void CloudSettings(StackPanel body, CancellationToken token, Action<bool> setDirty);
    partial void Plugins(StackPanel body, CancellationToken token, string? expandedPlugin);
    partial void Online(string query);
    partial void Shortcuts(StackPanel body);
}
