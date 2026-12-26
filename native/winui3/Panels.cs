// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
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
        shell.Height = Max(120, Min(panelH, floating ? Layout.Height * .72 : Layout.Height - 84));
        double top = floating ? Layout.Height * .14 : (Layout.Height - shell.Height) / 2;
        shell.Margin = new(0, top, 0, 0);
        panelFrame = new((Layout.Width - shell.Width) / 2, top, shell.Width, shell.Height);
        scene.Switching = cycleShelf != null;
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
        if (shell.RenderTransform is CompositeTransform transform)
        {
            transform.ScaleX = transform.ScaleY = scale;
            transform.TranslateY = y;
        }
        scene.Panel = Box(panelFrame.MidX(), panelFrame.MidY() + y, panelFrame.Width * scale, panelFrame.Height * scale);
    }
    private CancellationToken MountPanel(Grid shell, SheetKind kind, double width, double height)
    {
        panelLife?.Cancel(); panelLife?.Dispose();
        panelLife = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        recording = null; endRecording = null; panelKey = null;
        panelW = width; panelH = height;
        if (!PanelOpen && scene != null)
        {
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
        return MountPanel(shell, SheetKind.Default, width, height);
    }
    private void Dismiss(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, shade)) ClosePanel();
    }
    private void ClosePanel()
    {
        if (!PanelOpen) return;
        panelLife?.Cancel(); panelLife?.Dispose(); panelLife = null;
        cycleShelf = null; recording = null; endRecording = null; panelKey = null;
        panelPointer = null;
        shade.Visibility = Visibility.Collapsed; shade.Children.Clear();
        if (scene != null) { scene.Panel = default; scene.Switching = false; }
        StyleWindow(); FocusCanvas(); Save(); Invalidate();
    }
    private void Cycle(int delta)
    {
        var choices = lib.VisibleShelves.Where(s => s.Songs.Count > 0 || s == lib.Local).ToList();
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
    partial void CloudSettings(StackPanel body, CancellationToken token, Action<bool> setDirty);
    partial void Plugins(StackPanel body, CancellationToken token, string? expandedPlugin);
    partial void Online(string query);
    partial void Shortcuts(StackPanel body);
}
