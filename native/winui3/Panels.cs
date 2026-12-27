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
    private List<Shelf> cycleOrder = [];
    private Action<Shelf>? highlightCycle;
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
        bool floating = sheet != SheetKind.Default;
        bool switching = cycleShelf != null;
        shell.Width = switching ? panelW : Max(240, Min(panelW, Layout.Width - 32));
        double available = Layout.Height - 84;
        shell.Height = Max(120, Min(panelH, floating ? Layout.Height * .72 : available));
        double top = floating ? Layout.Height * .14 : (Layout.Height - shell.Height) / 2 -
            (switching ? Clamp(Layout.Height * .045, 12, 36) : 0);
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
        cycleOrder.Clear(); highlightCycle = null; cycleRelease = default;
        panelPointer = null;
        shade.Visibility = Visibility.Collapsed; shade.Children.Clear();
        if (scene != null) { scene.Panel = default; scene.Switching = false; }
        StyleWindow(); FocusCanvas(); Save(); Invalidate();
    }
    private void CommitCycle(Shelf? selected = null)
    {
        var destination = selected ?? cycleShelf;
        if (cycleShelf == null) return;
        ClosePanel();
        if (destination != null && lib.VisibleShelves.Contains(destination)) Browse(destination);
    }
    private void Cycle(int delta)
    {
        // Freeze the visit order until release. Refreshes may remove choices,
        // but never move a tile under a held key or change the playing route.
        if (cycleShelf == null) cycleOrder = lib.CycleOrder().ToList();
        else
        {
            var visible = lib.VisibleShelves.ToHashSet();
            if (!visible.Contains(cycleShelf)) { ClosePanel(); return; }
            if (cycleOrder.RemoveAll(s => !visible.Contains(s)) != 0) highlightCycle = null;
        }
        if (cycleOrder.Count == 0) { ClosePanel(); return; }
        int n = cycleOrder.IndexOf(cycleShelf ?? lib.View);
        if (n < 0) n = delta > 0 ? -1 : 0;
        cycleShelf = cycleOrder[(n + cycleOrder.Count + delta) % cycleOrder.Count];
        if (delta != 0 && highlightCycle != null) { highlightCycle(cycleShelf); return; }

        double art = Round(Clamp(Min(Layout.Width, Layout.Height) * .12, 56, 96));
        double well = art + (art >= 84 ? 20 : 16);
        double gap = art < 78 ? 6 : 8;
        double margin = Clamp(Layout.Width * .035, 14, 28);
        double width = Min(1120, Min(Layout.Width - 2 * margin,
            cycleOrder.Count * (well + gap) - gap + 48));
        var stack = Stack(gap, Orientation.Horizontal);
        stack.Padding = new(6, 8, 6, 4);
        var scroll = ScrollBox(stack, true);
        scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden;
        scroll.IsTabStop = false;
        var shell = new Grid { Background = ClearBrush(), Padding = new(18, 16, 18, 16) };
        shell.Children.Add(scroll);
        CancellationToken token = default;
        var tiles = new Dictionary<Shelf, Action<bool>>();
        foreach (var shelf in cycleOrder)
        {
            string name = shelf == lib.Local ? Tr("本地", "Local") :
                shelf == lib.Online ? Tr("在线", "Online") : shelf.Label(Pref.English);
            var plate = ArtworkTile(well, 20);
            plate.Background = new SolidColorBrush(White(.18));
            plate.Children.Add(CycleRim(20, .9, .42, .14));
            var image = ArtworkTile(art, 16);
            image.Children.Add(new Image
            {
                Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(Artwork.Asset("default.webp"))),
                Stretch = Stretch.UniformToFill
            });
            if (shelf.Cover is { Length: > 0 } path)
                image.Loaded += (_, _) => LoadThumbnail(image, path, shelf.CoverUrl, token);
            var holder = ArtworkTile(art, 16);
            holder.Children.Add(image);
            holder.Children.Add(CycleRim(16, .6, .28, .06));
            var tile = new Grid { Width = well, Height = well };
            tile.Children.Add(plate);
            tile.Children.Add(holder);
            var label = SingleLine(name, 11);
            label.TextAlignment = TextAlignment.Center;
            label.Width = well;
            var face = Stack(6);
            face.Children.Add(tile);
            face.Children.Add(label);
            var button = BareButton(name + " " + shelf.CountLabel(Pref.English), () => CommitCycle(shelf));
            button.CornerRadius = new(20);
            button.Content = face;
            button.VerticalAlignment = VerticalAlignment.Top;
            stack.Children.Add(button);
            bool? active = null;
            void Select(bool selected)
            {
                if (active == selected) return;
                CycleHighlight(plate, selected, active != null && scene?.Reduced == false);
                active = selected;
                label.FontWeight = Weight(selected ? 600 : 400);
                label.Opacity = selected ? 1 : .78;
                AutomationProperties.SetItemStatus(button, selected ? Tr("已选中", "Selected") : "");
            }
            Select(cycleShelf == shelf);
            tiles.Add(shelf, Select);
        }
        void Center(Shelf selected, bool immediate)
        {
            if (!scroll.IsLoaded || token.IsCancellationRequested) return;
            double center = 6 + cycleOrder.IndexOf(selected) * (well + gap) + well / 2;
            double offset = Clamp(center - scroll.ViewportWidth / 2, 0, scroll.ScrollableWidth);
            scroll.ChangeView(offset, null, null, immediate || scene?.Reduced == true);
        }
        scroll.Loaded += (_, _) => { if (cycleShelf != null) Center(cycleShelf, true); };
        highlightCycle = selected =>
        {
            foreach (var (shelf, select) in tiles) select(shelf == selected);
            Center(selected, false);
        };
        token = MountPanel(shell, SheetKind.Default, width, well + 66);
    }
    private static Border CycleRim(double radius, double width, double top, double bottom)
    {
        var brush = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
        brush.GradientStops.Add(new GradientStop { Offset = 0, Color = White(top) });
        brush.GradientStops.Add(new GradientStop { Offset = 1, Color = White(bottom) });
        return new Border { BorderBrush = brush, BorderThickness = new(width), CornerRadius = new(radius) };
    }
    private static void CycleHighlight(Grid plate, bool selected, bool animate)
    {
        var visual = ElementCompositionPreview.GetElementVisual(plate);
        float target = selected ? 1 : 0;
        if (!animate) { visual.Opacity = target; return; }
        visual.CenterPoint = new((float)plate.Width / 2, (float)plate.Height / 2, 0);
        var opacity = visual.Compositor.CreateScalarKeyFrameAnimation();
        opacity.InsertKeyFrame(1, target);
        var scale = visual.Compositor.CreateVector3KeyFrameAnimation();
        scale.InsertKeyFrame(0, new(selected ? .94f : 1));
        scale.InsertKeyFrame(1, new(selected ? 1 : .94f));
        opacity.Duration = scale.Duration = TimeSpan.FromMilliseconds(220);
        visual.StartAnimation("Opacity", opacity);
        visual.StartAnimation("Scale", scale);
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
