// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private PluginManager? pluginManager;
    private PluginManager Manager => preview ? throw new InvalidOperationException("Preview") : pluginManager ??= new(Paths.Root);
    private OnlineProvider Providers => new(Manager);
    private ComboBox Choice(string name, string[] labels, int selected = 0)
    {
        var picker = new ComboBox
        {
            ItemsSource = labels,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            SelectedIndex = Math.Clamp(selected, 0, Math.Max(0, labels.Length - 1)),
            CornerRadius = new(9)
        };
        AutomationProperties.SetName(picker, name);
        AccentControl(picker);
        return picker;
    }
    private ComboBox Quality()
    {
        string[] codes = ["128", "320", "flac", "m4a"];
        var picker = Choice(Tr("在线音质", "Audio quality"), ["128 kbps", "320 kbps", "FLAC", "M4A"], Array.IndexOf(codes, Pref.Quality));
        picker.SelectionChanged += (_, _) => { if (picker.SelectedIndex >= 0) Pref.Quality = codes[picker.SelectedIndex]; };
        return picker;
    }
    private void NoProvider(bool translation = false)
    {
        var body = Stack(15);
        body.Children.Add(Text(translation ? Tr("请先启用提供歌词翻译的插件。", "Enable a lyrics translation provider first.") :
            Tr("请先选择一个可信的音乐源插件。可以从本机 Electron 安装目录导入。", "Choose a trusted music source. Existing Electron plugins can be imported.")));
        body.Children.Add(Btn(Tr("插件管理", "Manage plugins"), () => Settings(Section.Plugins), true));
        ShowPanel(translation ? Tr("歌词翻译", "Translation") : Tr("在线音乐", "Online music"), body, 245, 488);
    }
    partial void Online(string query)
    {
        if (preview) { Notify(Tr("预览模式不运行插件", "Plugins are disabled in preview.")); return; }
        PluginInfo[] sources;
        try { sources = Manager.Installed.Where(x => x.Music && x.Enabled).ToArray(); }
        catch (Exception ex) { Notify(Explain(ex)); return; }
        if (!PluginManager.Available || sources.Length == 0) { NoProvider(); return; }
        var body = Stack(12);
        var source = Choice(Tr("音源", "Source"), sources.Select(x => x.Name).ToArray(), Array.FindIndex(sources, s => s.Id == Pref.Provider));
        var input = Field(Tr("歌曲、艺术家或专辑", "Song, artist or album"), query, Tr("输入关键词，留空查看推荐", "Leave blank for recommendations"));
        var status = Text("", 13, 400, .8);
        var search = Btn(Tr("搜索", "Search"), () => { }, true);
        var playlists = Btn(Tr("在线歌单", "Playlists"), () => { });
        var results = Stack(5);
        body.Children.Add(Pair(source, Quality()));
        body.Children.Add(input);
        body.Children.Add(Pair(playlists, search));
        body.Children.Add(status);
        body.Children.Add(results);
        var token = ShowPanel(Tr("在线音乐", "Online music"), ScrollBox(body), 460, 540);
        CancellationTokenSource? pending = null;
        void ResetResults()
        {
            pending?.Cancel();
            pending?.Dispose();
            pending = null;
            catalogChanged = null;
            results.Children.Clear();
            status.Text = "";
            search.IsEnabled = true;
        }
        void Run()
        {
            if (!search.IsEnabled || token.IsCancellationRequested || source.SelectedIndex < 0) return;
            ResetResults();
            var plugin = sources[source.SelectedIndex];
            Pref.Provider = plugin.Id;
            pending = CancellationTokenSource.CreateLinkedTokenSource(token);
            WithStatus(search, status, pending.Token, async ct =>
            {
                var songs = await Providers.Search(plugin.Id, input.Text.Trim(), ct);
                ct.ThrowIfCancellationRequested();
                foreach (var song in songs.Where(CurrentAccount).DistinctBy(s => s.Id))
                {
                    var item = OnlineItem(song, plugin.Name);
                    var row = ResultRow(item, 0, null, item.Run!, AddToHistory, ct);
                    results.Children.Add(row.Face);
                }
                status.Text = results.Children.Count > 0 ? "" : Tr("没有找到匹配的歌曲。", "No matching tracks.");
            });
        }
        search.Click += (_, _) => Run();
        source.SelectionChanged += (_, _) => ResetResults();
        void ListPlaylists()
        {
            if (token.IsCancellationRequested || source.SelectedIndex < 0) return;
            var selected = sources[source.SelectedIndex];
            results.Children.Clear();
            foreach (var shelf in lib.VisibleShelves.Where(s => s.ProviderId == selected.Id))
                results.Children.Add(Btn(shelf.Label(Pref.English), () => Browse(shelf)));
            status.Text = discovery.ContainsKey(selected.Id) ? Tr("正在读取歌单…", "Loading playlists…") :
                results.Children.Count != 0 ? "" : Tr("没有可见歌单", "No visible playlists");
        }
        playlists.Click += (_, _) =>
        {
            if (token.IsCancellationRequested || source.SelectedIndex < 0) return;
            ResetResults();
            var selected = sources[source.SelectedIndex];
            try
            {
                if (!selected.SupportsPlaylists) { status.Text = Tr("此音源不支持歌单", "This source does not support playlists."); return; }
                if (!Manager.CanLoadPlaylists(selected)) { PluginDetails(selected); return; }
                catalogChanged = ListPlaylists;
                if (!discovery.ContainsKey(selected.Id)) RefreshProvider(selected.Id);
                ListPlaylists();
            }
            catch (Exception ex) { status.Text = Explain(ex); }
        };
        input.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; Run(); } };
        DispatcherQueue.TryEnqueue(() => { if (!token.IsCancellationRequested) input.Focus(FocusState.Programmatic); });
    }
    private void Translation()
    {
        if (preview) { Notify(Tr("预览模式不运行插件", "Plugins are disabled in preview.")); return; }
        if (lib.Current is not { } song || player.Captions is not { Lines.Length: > 0 } original) return;
        try
        {
            var options = Manager.Installed.Where(p => p.Enabled).SelectMany(p => p.Translators.Select(id => (Plugin: p, Id: id))).ToArray();
            if (options.Length == 0) { NoProvider(true); return; }
            var picker = Choice(Tr("翻译插件", "Translation provider"), options.Select(p => p.Plugin.Name + " · " + p.Id).ToArray());
            var language = Choice(Tr("目标语言", "Target language"), ["简体中文", "English", "日本語", "한국어"], Pref.English ? 1 : 0);
            var body = Stack(12);
            body.Children.Add(picker);
            body.Children.Add(language);
            body.Children.Add(Text(Tr("翻译会将当前歌曲的歌词文本和时间戳交给所选插件。插件可能会请求外部翻译服务。",
                "Sends this track's lyrics and timing to the selected plugin. It may contact an external translation service."), 13, 400, .82));
            var status = Text("");
            body.Children.Add(status);
            var start = Btn(Tr("翻译当前歌词", "Translate lyrics"), () => { }, true);
            body.Children.Add(Pair(Btn(Tr("恢复原文", "Original"), () => { player.RefreshLyrics(); ClosePanel(); }), start));
            var token = ShowPanel(Tr("歌词翻译", "Lyrics translation"), ScrollBox(body), 364, 506);
            start.Click += (_, _) => WithStatus(start, status, token, async ct =>
            {
                var choice = options[picker.SelectedIndex];
                string target = new[] { "zh", "en", "ja", "ko" }[language.SelectedIndex];
                var translated = await Providers.Translate(choice.Plugin, choice.Id, song, original, target, ct);
                if (ct.IsCancellationRequested) return;
                player.SetTranslation(original, translated);
                ClosePanel();
            });
        }
        catch (Exception ex) { Notify(Explain(ex)); }
    }
}
