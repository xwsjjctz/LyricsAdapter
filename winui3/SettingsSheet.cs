// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using static System.Math;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private enum Section { General, Plugins, Cloud, Labs, Shortcuts }
    private sealed record SectionInfo(Section Id, string Name, string Title, string Glyph, string Keywords);

    private SectionInfo[] Sections() =>
    [
        new(Section.General, Tr("通用", "General"), Tr("通用", "General"), Symbols.Tune, "general settings download save folder 保存路径 下载"),
        new(Section.Plugins, Tr("插件", "Plugins"), Tr("插件", "Plugins"), Symbols.Plugin, "plugin plugins extension install update online qq netease login cookie 音源 登录 安装 更新"),
        new(Section.Cloud, Tr("云端", "Cloud"), Tr("云端曲库", "Cloud Library"), Symbols.Cloud, "webdav 123pan gdrive google drive cloud 连接"),
        new(Section.Labs, Tr("实验性", "Labs"), Tr("实验性功能", "Experimental"), Symbols.Science, "focus lyrics experimental 专注模式 玻璃 流光 字体 歌词 任务栏"),
        new(Section.Shortcuts, Tr("快捷键", "Shortcuts"), Tr("快捷键", "Keyboard Shortcuts"), Symbols.Keyboard, "shortcuts keyboard hotkey 按键")
    ];

    private void Settings(Section initial = Section.General, string? expandedPlugin = null)
    {
        string name = Tr("设置", "Settings");
        var descriptors = Sections();
        var links = new Dictionary<Section, SheetTab>();
        var blocks = new Dictionary<Section, StackPanel>();
        var tabs = Stack(0, Orientation.Horizontal);
        var nav = ScrollBox(tabs, true);
        nav.HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden;
        nav.Height = 24;
        nav.IsTabStop = false;
        var close = BareButton(Tr("关闭", "Close"), ClosePanel);
        close.Height = close.Width = 28;
        close.CornerRadius = new(14);
        close.Content = Symbols.Icon(Symbols.Close, 17);
        close.HorizontalAlignment = HorizontalAlignment.Left;
        close.Margin = new(12, 0, 0, 0);
        var header = new Grid { Height = 50 };
        var capsule = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new(14), Padding = new(2), Child = nav
        };
        header.Children.Add(close);
        header.Children.Add(capsule);
        header.SizeChanged += (_, e) =>
        {
            double w = e.NewSize.Width;
            bool compact = w < (Pref.English ? 600 : 520);
            capsule.Margin = new(50, 0, compact ? 12 : 50, 0);
            foreach (var link in links.Values)
            {
                if (link.Icon != null) link.Icon.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
                double side = compact ? Clamp((w - (Pref.English ? 345 : 222)) / 10, 3, 14) : 14;
                link.Row.Margin = new(side, 0, side, 0);
                link.Label.FontSize = compact && w < 350 ? 12 : 13;
            }
        };
        Section? active = null, pinned = initial;
        void PlaceNavigation(bool animate = false)
        {
            if (scene == null || sheet != SheetKind.Settings || !header.IsLoaded || capsule.ActualWidth <= 0 || active == null) return;
            Rect FrameOf(FrameworkElement element)
            {
                var pos = element.TransformToVisual(header).TransformPoint(new Point());
                return new(pos.X + 1, pos.Y + 1, element.ActualWidth, element.ActualHeight);
            }
            scene.SetNavigation(FrameOf(capsule), FrameOf(links[active.Value].Button), Now, animate);
            Invalidate();
        }
        header.Loaded += (_, _) => PlaceNavigation();
        header.SizeChanged += (_, _) => PlaceNavigation();
        capsule.SizeChanged += (_, _) => PlaceNavigation();
        nav.ViewChanged += (_, _) => PlaceNavigation();

        var list = Stack(26);
        list.Padding = new(18, 8, 18, 22);
        var view = SheetScroll(list);
        var shell = Frame(name, header, view, true);
        var token = MountPanel(shell, SheetKind.Settings, 640, 560);
        foreach (var section in descriptors)
        {
            var link = Tab(section.Name, section.Glyph);
            link.Button.Click += (_, _) => Jump(section.Id, false);
            links.Add(section.Id, link);
            tabs.Children.Add(link.Button);
            var block = Stack(10);
            var title = SingleLine(section.Title, 14, 700);
            title.Height = 21;
            title.Margin = new(4, 0, 0, 0);
            block.Children.Add(title);
            list.Children.Add(block);
            blocks.Add(section.Id, block);
        }
        // Keep all five sections alive. A tab is an anchor, not a page reload.
        blocks[Section.General].Children.Add(GeneralSettings(token));
        var plugins = Stack(24);
        blocks[Section.Plugins].Children.Add(plugins);
        Plugins(plugins, token, expandedPlugin);
        var cloud = Stack(16);
        blocks[Section.Cloud].Children.Add(cloud);
        AutomationProperties.SetName(links[Section.Cloud].Dot, Tr("未保存", "Unsaved"));
        CloudSettings(cloud, token, dirty =>
            links[Section.Cloud].Dot.Visibility = dirty ? Visibility.Visible : Visibility.Collapsed);
        blocks[Section.Labs].Children.Add(FocusSettings());
        var shortcuts = Stack(8);
        blocks[Section.Shortcuts].Children.Add(shortcuts);
        Shortcuts(shortcuts);

        double Top(Section section) => blocks[section].TransformToVisual(list).TransformPoint(new Point()).Y;
        void Highlight(Section id)
        {
            if (active == id) return;
            active = id;
            foreach (var (key, link) in links) link.Select(key == id);
            PlaceNavigation(true);
            if (nav.ScrollableWidth > 0)
            {
                var tab = links[id].Button;
                var x = tab.TransformToVisual(tabs).TransformPoint(new Point()).X;
                double left = Clamp(x + tab.ActualWidth - nav.ViewportWidth, 0, nav.ScrollableWidth);
                nav.ChangeView(Clamp(nav.HorizontalOffset, left, Max(left, x)), null, null, true);
            }
        }
        void Jump(Section id, bool immediate)
        {
            if (token.IsCancellationRequested) return;
            if (recording != null) endRecording?.Invoke();
            pinned = id;
            Highlight(id);
            if (view.ViewportHeight <= 0) return;
            view.ChangeView(null, Clamp(Top(id) - 12, 0, view.ScrollableHeight), null,
                immediate || scene?.Reduced == true);
        }
        view.AddHandler(UIElement.PointerWheelChangedEvent, new PointerEventHandler((_, _) => pinned = null), true);
        view.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => pinned = null), true);
        view.PreviewKeyDown += (_, _) => pinned = null;
        view.ViewChanged += (_, _) =>
        {
            if (pinned != null || token.IsCancellationRequested) return;
            var id = Section.General;
            foreach (var section in descriptors)
                if (Top(section.Id) <= view.VerticalOffset + 48) id = section.Id;
            Highlight(view.VerticalOffset >= view.ScrollableHeight - 2 ? Section.Shortcuts : id);
        };
        list.SizeChanged += (_, _) =>
        {
            if (pinned is { } id) DispatcherQueue.TryEnqueue(() =>
            {
                if (pinned == id && !token.IsCancellationRequested) Jump(id, true);
            });
        };
        Highlight(initial);
        shell.Loaded += (_, _) =>
        {
            if (token.IsCancellationRequested) return;
            shell.Focus(FocusState.Programmatic);
            Jump(initial, true);
        };
    }

    private Border GeneralSettings(CancellationToken token)
    {
        string language = Tr("语言", "Language");
        var languages = Choice(language, ["中文", "English"], Pref.English ? 1 : 0);
        languages.Width = 112;
        languages.MinHeight = 0;
        languages.Height = 28;
        languages.Padding = new(8, 2, 6, 2);
        languages.FontSize = 13;
        languages.CornerRadius = new(4);
        languages.SelectionChanged += (_, _) =>
        {
            if (languages.SelectedIndex < 0 || token.IsCancellationRequested) return;
            Pref.English = languages.SelectedIndex == 1;
            StyleWindow(); Save(); Settings();
        };
        var path = Field(Tr("保存路径", "Save Path"), Pref.DownloadDirectory, Tr("下载文件夹路径...", "Download folder path..."));
        AccentControl(path);
        path.Header = null;
        path.MinHeight = 0;
        path.Height = 30;
        path.CornerRadius = new(4);
        path.Padding = new(8, 3, 8, 3);
        path.TextChanged += (_, _) => { if (!token.IsCancellationRequested) Pref.DownloadDirectory = path.Text.Trim(); };
        var choose = BareButton(Tr("选择下载文件夹", "Choose download folder"), async () =>
        {
            try
            {
                if (await PickFolder() is { } folder && !token.IsCancellationRequested) path.Text = folder;
            }
            catch (Exception ex) { Paths.Log("choose download directory", ex); Notify(Explain(ex)); }
        });
        choose.Width = 38;
        choose.Height = 28;
        choose.Padding = new(0);
        choose.Content = Symbols.Icon(Symbols.Folder, 18);
        choose.VerticalAlignment = VerticalAlignment.Top;
        var pathRow = new Grid { Padding = new(0, 6, 0, 8) };
        var pathStack = Stack(4);
        var heading = Text(Tr("保存路径", "Save Path"));
        heading.Height = 21;
        pathStack.Children.Add(heading);
        pathStack.Children.Add(Pair(path, choose, 8));
        pathRow.Children.Add(pathStack);
        var rows = new List<FrameworkElement>
        {
            FormRow(language, languages), pathRow,
            FormRow(Tr("关于", "About"), SingleLine("LyricsAdapter v" + AppVersion, 14, 400, .55)),
            FormRow(Tr("软件更新", "Software update"), SheetButton(Tr("检查更新", "Check for updates"), CheckUpdates))
        };
        if (updater != null)
        {
            var download = Option(Tr("自动下载更新", "Download updates automatically"), Pref.DownloadAutomatically,
                value => { Pref.DownloadAutomatically = value; Save(); },
                Tr("下载完成后退出时安装。", "Installs on exit once downloaded."));
            download.Visibility = Pref.CheckAutomatically ? Visibility.Visible : Visibility.Collapsed;
            rows.Add(Option(Tr("自动检查更新", "Check automatically"), Pref.CheckAutomatically, value =>
            {
                Pref.CheckAutomatically = value;
                download.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
                Save();
                if (value) _ = FindUpdate(true);
            }));
            rows.Add(download);
        }
        return Form([.. rows]);
    }

    private Grid Option(string title, bool initial, Action<bool> change, string? hint = null)
    {
        var toggle = Switch(initial, value => { change(value); Invalidate(); });
        AccentControl(toggle);
        return FormRow(title, toggle, hint);
    }

    private Grid SliderRow(string title, double value, int min, int max, Action<int> change,
        bool opacity = false, string? hint = null)
    {
        var slider = new Slider
        {
            Minimum = Min(min, value), Maximum = Max(max, value), Value = value, IsThumbToolTipEnabled = false,
            MinWidth = 0, Width = 80, StepFrequency = 1, VerticalAlignment = VerticalAlignment.Center
        };
        AccentControl(slider);
        AutomationProperties.SetName(slider, title);
        string Format(double n) => opacity ? (n / 100).ToString("F2") : $"{n:F0}px";
        var amount = SingleLine(Format(value), 12, 400, .55);
        amount.Width = 40;
        amount.TextAlignment = TextAlignment.Right;
        slider.ValueChanged += (_, e) =>
        {
            amount.Text = Format(e.NewValue);
            change((int)Round(e.NewValue));
            Invalidate();
        };
        var control = Stack(8, Orientation.Horizontal);
        control.Children.Add(amount);
        control.Children.Add(slider);
        return FormRow(title, control, hint);
    }

    private StackPanel FocusSettings()
    {
        var body = Stack(20);
        var section = Stack(8);
        var title = Text(Tr("专注模式", "Focus Mode"), 14, 500);
        title.Margin = new(4, 0, 0, 0);
        section.Children.Add(title);
        var blur = SliderRow(Tr("Focus Mode 背景模糊", "Focus Mode background blur"), Pref.Blur, 40, 80, x => Pref.Blur = x);
        void Flow(bool value)
        {
            Pref.Flow = value;
            blur.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        }
        Flow(Pref.Flow);
        section.Children.Add(Form(
            Option(Tr("播放栏展开动画", "Expand from the player bar"), Pref.Glass, x => Pref.Glass = x,
                Tr("关闭后，专注模式改为从底部滑入和滑出。", "When off, Focus Mode slides in and out from the bottom.")),
            Option(Tr("动态流光背景", "Animated background"), Pref.Flow, Flow),
            SliderRow(Tr("专注模式背景不透明度", "Focus Mode background opacity"), Pref.BackdropOpacity * 100, 0, 100,
                x => Pref.BackdropOpacity = x / 100d, true),
            blur,
            SliderRow(Tr("主歌词字号", "Main lyric size"), Pref.FontSize, 24, 48, x => Pref.FontSize = x,
                hint: Tr("其他行、和声和译文按比例缩小。", "Other lines, backing vocals and translations scale with this size.")),
            SliderRow(Tr("滚动歌词行间距", "Lyrics line spacing"), Pref.LineGap, 12, 48, x => Pref.LineGap = x),
            Option(Tr("新版 FocusMode 字体", "Enhanced Focus Mode font"), Pref.EnhancedFont, x => Pref.EnhancedFont = x)));
        body.Children.Add(section);
        body.Children.Add(Form(FormRow(Tr("首次启动欢迎页", "First-launch welcome"),
            SheetButton(Tr("预览", "Preview"), WelcomePreview))));

        var extras = Stack(6);
        TaskbarSettings(extras);
        extras.Children.Add(Option(Tr("逐字歌词", "Word-by-word lyrics"), Pref.WordSync, x => Pref.WordSync = x));
        extras.Children.Add(Option(Tr("虚化非当前行", "Blur inactive lines"), Pref.BlurLines, x => Pref.BlurLines = x));
        if (lib.Current is { } track) CaptionSettings(extras, track);
        if (player.Captions.Lines.Length > 0)
            extras.Children.Add(FormRow(Tr("歌词翻译", "Lyrics translation"), SheetButton(Tr("选择插件", "Choose provider"), Translation)));
        body.Children.Add(new Expander
        {
            Header = Tr("Windows 任务栏与歌词", "Windows taskbar and lyrics"),
            Content = extras, HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch
        });
        return body;
    }

    private void WelcomePreview()
    {
        var body = Stack(14);
        body.Children.Add(Text(Tr("从你的音乐开始", "Start with your music"), 26, 650));
        body.Children.Add(Text(Tr("导入音频文件或整个文件夹，也可以直接拖到这里，它们的封面会铺满这面墙。",
            "Import audio files or a folder, or drag them here to fill the wall with artwork."), 15, 400, .8));
        var actions = Stack(10, Orientation.Horizontal);
        actions.Children.Add(SheetButton(Tr("导入文件", "Import files"), () => Import(false), true));
        actions.Children.Add(SheetButton(Tr("导入文件夹", "Import folder"), () => Import(true)));
        body.Children.Add(actions);
        body.Children.Add(Text(Tr("记住这几个键就够了", "A few keys to remember"), 13, 600, .68));
        foreach (string id in new[] { "toggleCommandPalette", "playPause", "toggleFocusMode" })
        {
            var command = Commands.First(c => c.Id == id);
            body.Children.Add(Pair(Text(Tr(command.Zh, command.En)), SingleLine(DisplayBinding(id), 12, 600)));
        }
        ShowPanel("LyricsAdapter", ScrollBox(body), 408, 540);
    }
}
