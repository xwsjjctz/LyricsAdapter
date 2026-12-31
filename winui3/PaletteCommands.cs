// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private sealed record PaletteItem(string Section, string Title, string Glyph, Action? Run = null,
        string Detail = "", string Subtitle = "", string Keys = "", string Keywords = "",
        Func<IEnumerable<PaletteItem>>? Children = null, bool Keep = false, string? Cover = null,
        Song? Result = null, string? CoverUrl = null);

    private IEnumerable<PaletteItem> Sources(string group)
    {
        PaletteItem Source(Shelf shelf, string label, string icon, string words) =>
            new(group, Tr("切换到", "Switch to ") + label, icon, () => Browse(shelf),
                Detail: shelf.Songs.Count.ToString(), Keywords: words);
        yield return Source(lib.Local, Tr("本地", "Local"), Symbols.Drive, "local library 本地音乐");
        if (lib.Online.Songs.Count > 0)
            yield return Source(lib.Online, Tr("在线播放记录", "Online History"), Symbols.History, "online recent 在线音乐");
    }

    private IEnumerable<PaletteItem> PlaylistItems(bool manage = false)
    {
        foreach (var playlist in lib.Collections)
        {
            string title = playlist.Label(Pref.English);
            string group = Tr("歌单", "Playlists");
            if (playlist.IsCatalogError)
            {
                yield return new(group, title, Symbols.Refresh, () => RefreshProvider(playlist.ProviderId!));
                continue;
            }
            bool hidden = Pref.HiddenPlaylists.Contains(playlist.Id);
            if (!manage && hidden) continue;
            if (manage)
            {
                yield return new("", title, hidden ? Symbols.Hidden : Symbols.Visibility, () =>
                {
                    ToggleVisibility(playlist);
                }, Detail: hidden ? Tr("已隐藏", "Hidden") : Tr("显示中", "Shown"), Subtitle: playlist.Subtitle, Keep: true);
            }
            else yield return new(group, title, playlist.IsCloud ? Symbols.Cloud : Symbols.Playlist, () => Browse(playlist),
                Detail: playlist.Count.ToString(), Subtitle: playlist.Subtitle, Cover: playlist.Cover, CoverUrl: playlist.CoverUrl,
                Keywords: playlist == lib.WebDav ? "123pan webdav 云端" : playlist.IsCloud ? "google drive 云端" : playlist.Subtitle);
        }
    }

    private IEnumerable<PaletteItem> PaletteCommands()
    {
        string library = Tr("曲库", "Library"), playback = Tr("播放", "Playback");
        string appearance = Tr("外观", "Appearance"), settings = Tr("设置", "Settings");
        yield return new(Tr("页面", "Pages"),
            Pref.List ? Tr("切换到瀑布流", "Switch to poster wall view") : Tr("切换到列表视图", "Switch to list view"),
            Pref.List ? Symbols.Wall : Symbols.ViewList, ToggleLayout, Keys: DisplayBinding("layout"),
            Keywords: "wall list poster cover grid layout 列表视图 瀑布流 海报墙 布局");
        yield return new(Tr("页面", "Pages"), Tr("切换横竖屏", "Switch window orientation"),
            Symbols.Rotate, ToggleWindowOrientation, Keys: DisplayBinding("toggleWindowOrientation"),
            Keywords: "横屏 竖屏 窗口 portrait landscape orientation window");
        foreach (var entry in Sources(library)) yield return entry;
        yield return new(library, Tr("打开歌单", "Open playlist"), Symbols.Playlist,
            Detail: lib.VisibleShelves.Count(s => s.IsCollection && !s.IsCatalogError).ToString(),
            Children: () => PlaylistItems(), Keywords: "playlist");
        yield return new(library, Tr("管理歌单显示", "Manage playlist visibility"), Symbols.Visibility,
            Children: () => PlaylistItems(true), Keywords: "playlist hide show 隐藏");
        if (lib.View == lib.Local)
        {
            yield return new(library, Tr("导入文件", "Import files"), Symbols.Import, () => Import(false),
                Keys: DisplayBinding("importMusic"), Keywords: "import add files");
            yield return new(library, Tr("导入文件夹", "Import folder"), Symbols.AddFolder, () => Import(true),
                Keywords: "import add folder directory scan 目录");
        }
        if (!lib.View.ReadOnly && scene?.Visible.Count > 0)
            yield return new(library, Tr("选择多首歌曲", "Select multiple songs"), Symbols.Select, () =>
            {
                if (Focusing) ToggleFocus();
                if (scene != null) scene.MultiSelect = true;
                Invalidate();
            }, Keywords: "select multiple remove batch 多选");
        if (lib.View.ReadOnly)
            yield return new(library, lib.View.IsCloud ? Tr("刷新云端曲库", "Refresh cloud library") : Tr("刷新当前歌单", "Refresh playlist"),
                Symbols.Sync, () => RefreshShelf(lib.View), Keywords: "refresh sync cloud webdav playlist");
        if (!preview && PluginManager.Available)
            yield return new(library, Tr("刷新在线歌单", "Refresh online playlists"), Symbols.Refresh, DiscoverPlaylists,
                Keywords: "refresh sync qq netease 网易云");
        yield return new(library, Tr("自动匹配歌词", "Find Lyrics Automatically"), Symbols.Lyrics, () =>
        {
            Pref.AutoMatchLyrics = !Pref.AutoMatchLyrics;
            player.RefreshLyrics();
        }, Detail: Pref.AutoMatchLyrics ? Tr("开", "On") : Tr("关", "Off"), Keep: true, Keywords: "lyrics lrc match find auto online 歌词");
        if (scene?.Visible.Count > 0)
        {
            yield return new(playback, Tr("播放全部", "Play All"), Symbols.Play, () => PlayAll(false), Keywords: "play all");
            yield return new(playback, Tr("随机播放", "Shuffle"), Symbols.Shuffle, () => PlayAll(true), Keywords: "shuffle");
        }
        if (lib.Current != null)
            yield return new(playback, Tr("定位到当前播放", "Locate to current"), Symbols.Locate, Locate, Keywords: "locate now playing");
        yield return new(playback, Tr("进入专注模式", "Enter Focus Mode"), Symbols.Fullscreen, ToggleFocus,
            Keys: DisplayBinding("toggleFocusMode"), Keywords: "focus lyrics immersive 全屏");
        yield return new(playback, Tr("切换播放顺序", "Toggle playback mode"), Symbols.Repeat, player.Mode,
            Keys: DisplayBinding("togglePlaybackMode"), Keep: true, Keywords: "repeat shuffle mode 循环");
        yield return new(playback, Tr("静音切换", "Toggle mute"), Symbols.Muted, player.ToggleMute,
            Keys: DisplayBinding("toggleMute"), Keep: true, Keywords: "mute volume 音量");
        yield return new(appearance, Tr("黑白切换", "Toggle light/dark mode"), Pref.Light ? Symbols.Dark : Symbols.Light,
            () => { Pref.Light = !Pref.Light; StyleWindow(); Invalidate(); },
            Detail: Pref.Light ? Tr("浅色", "Light") : Tr("深色", "Dark"), Keep: true,
            Keywords: "dark light theme night day 深色 浅色 夜间 白天 主题");
        yield return new(appearance, Tr("语言", "Language"), Symbols.Language, Detail: Pref.English ? "English" : "中文",
            Children: () => new[] { false, true }.Select(english => new PaletteItem("", english ? "English" : "中文",
                english == Pref.English ? Symbols.Check : Symbols.Language,
                () => { Pref.English = english; StyleWindow(); Invalidate(); Save(); })), Keywords: "language locale");
        yield return new(settings, settings, Symbols.Settings, () => Settings(), Keys: DisplayBinding("gotoSettings"),
            Keywords: "settings preferences");
        foreach (var section in Sections())
            yield return new(settings, settings + " › " + section.Title, section.Glyph, () => Settings(section.Id),
                Keywords: section.Keywords);
        yield return new(settings, Tr("关于", "About"), Symbols.Info, () => Settings(), Keywords: "about version update 版本");

        // Additional native actions follow the shared Electron groups.
        string more = Tr("更多", "More");
        yield return new(more, Tr("按艺术家浏览", "Browse artists"), Symbols.Artist, () => Groups("artist"));
        yield return new(more, Tr("按专辑浏览", "Browse albums"), Symbols.Album, () => Groups("album"));
        yield return new(more, Tr("新建歌单", "New playlist"), Symbols.Add, () => NewList(null));
        yield return new(more, Tr("在线搜索", "Online search"), Symbols.Online, () => Online(""));
        yield return new(more, Tr("检查更新", "Check for updates"), Symbols.Info, CheckUpdates);
    }

    private static bool Matches(string text, string query) =>
        query.Split(' ', StringSplitOptions.RemoveEmptyEntries).All(word => text.Contains(word, StringComparison.OrdinalIgnoreCase));

    private IEnumerable<PaletteItem> FindCommands(PaletteItem? parent, string query)
    {
        foreach (var entry in parent?.Children?.Invoke() ?? PaletteCommands())
        {
            if (query.Length == 0 || Matches($"{entry.Title} {entry.Keys} {entry.Keywords}", query))
                yield return parent == null ? entry : entry with { Section = parent.Title };
            else if (entry.Children != null)
                foreach (var child in entry.Children().Where(c => Matches($"{c.Title} {c.Keywords}", query)))
                    yield return child with { Title = entry.Title + " › " + child.Title, Section = entry.Section };
        }
    }
}
