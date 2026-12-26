// SPDX-License-Identifier: GPL-3.0-only
using System.Net.Http;
using System.Text.Json;
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Windows.Foundation;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private static void Item(MenuFlyout menu, string label, Action run)
    {
        var item = new MenuFlyoutItem { Text = label };
        item.Click += (_, _) => run();
        menu.Items.Add(item);
    }
    private void ContextMenu(Song song, Point at)
    {
        var menu = new MenuFlyout();
        Item(menu, Tr("播放", "Play"), () => player.Play(lib.View, song, scene?.Visible));
        if (song.Source == Origin.Local)
        {
            Item(menu, Tr("编辑歌曲信息…", "Edit metadata…"), () => EditTags(song));
            Item(menu, Tr("选择歌词文件…", "Choose lyrics…"), () => PickLyrics(song));
            Item(menu, Tr("添加到歌单…", "Add to playlist…"), () => NewList(song));
        }
        else DownloadMenu(menu, song);
        Item(menu, Tr("选择多首歌曲", "Select multiple"), () => { scene?.Selection.Add(song.Id); Invalidate(); });
        if (lib.View != lib.Cloud)
            Item(menu, lib.View == lib.Local ? Tr("从曲库移除", "Remove from library") : Tr("从列表移除", "Remove from list"), () => Remove([song.Id]));
        menu.ShowAt(canvas, at);
    }
    partial void DownloadMenu(MenuFlyout menu, Song song);
    private void ShelfMenu(Shelf shelf, Point point)
    {
        var menu = new MenuFlyout();
        Item(menu, Tr("播放全部", "Play all"), () => { Browse(shelf); PlayAll(false); });
        Item(menu, Tr("新建歌单", "Create playlist"), () => NewList(null));
        if (shelf.IsPlaylist)
        {
            Item(menu, Tr("重命名", "Rename"), () => NewList(null, shelf));
            Item(menu, Tr("移除歌单", "Remove playlist"), () =>
            {
                if (lib.Active == shelf)
                {
                    lib.Select(lib.Local, lib.Local.Current ?? lib.Local.Songs.FirstOrDefault(), resume: true);
                    player.Reconcile();
                }
                lib.Playlists.Remove(shelf);
                Pref.HiddenPlaylists.Remove(shelf.Id);
                Browse(lib.Local); Save();
            });
        }
        menu.ShowAt(canvas, point);
    }
    private void NewList(Song? song, Shelf? rename = null)
    {
        var stack = Stack();
        var input = new TextBox { PlaceholderText = Tr("歌单名称", "Playlist name"), MaxLength = 80, Text = rename?.Name ?? "" };
        AutomationProperties.SetName(input, input.PlaceholderText);
        void AddTo(Shelf list)
        {
            if (song != null && !list.Songs.Any(s => s.Id == song.Id)) list.Songs.Add(song);
            ClosePanel();
            if (song == null) Browse(list);
            else Notify(Tr("已添加至 ", "Added to ") + list.Name);
        }
        var submit = Btn(rename != null ? Tr("保存", "Save") : Tr("创建", "Create"), () =>
        {
            if (string.IsNullOrWhiteSpace(input.Text)) return;
            var list = rename ?? new Shelf { Id = "playlist:" + Guid.NewGuid().ToString("N") };
            list.Name = input.Text.Trim();
            if (rename == null) lib.Playlists.Add(list);
            AddTo(list);
        }, true);
        stack.Children.Add(Pair(input, submit));
        if (song != null)
            foreach (var shelf in lib.Playlists) stack.Children.Add(Btn(shelf.Name, () => AddTo(shelf)));
        ShowPanel(Tr("歌单", "Playlists"), ScrollBox(stack), song == null ? 150 : 360, 460);
    }

    private void ChangeCaption(Song song)
    {
        lib.Update(song);
        Refresh(false);
        if (lib.Current?.Id == song.Id) player.RefreshLyrics();
        Save();
    }
    private async void PickLyrics(Song song)
    {
        try
        {
            var pick = new FileOpenPicker();
            InitializeWithWindow.Initialize(pick, hwnd);
            foreach (string ext in new[] { ".ttml", ".qrc", ".yrc", ".lrc", ".txt" }) pick.FileTypeFilter.Add(ext);
            if (await pick.PickSingleFileAsync() is { } file)
            {
                ChangeCaption(song with { CaptionFile = file.Path });
                if (PanelOpen) Settings(Section.Labs);
            }
        }
        catch (Exception ex) { Paths.Log("pick captions", ex); Notify(Tr("无法打开歌词", "Cannot open lyrics")); }
    }
    private void CaptionSettings(StackPanel body, Song song)
    {
        var label = Text(Tr("歌词提前 ", "Advance ") + song.AdvanceMs + " ms");
        var line = Stack(4, Orientation.Horizontal);
        void Adjust(int delta)
        {
            if (lib.Current?.Id != song.Id) return;
            song = lib.Current with { AdvanceMs = delta == 0 ? 0 : Math.Clamp(lib.Current.AdvanceMs + delta, -60000, 60000) };
            lib.Update(song);
            Refresh(false);
            label.Text = Tr("歌词提前 ", "Advance ") + song.AdvanceMs + " ms";
        }
        line.Children.Add(SheetButton("−100", () => Adjust(-100))); line.Children.Add(SheetButton("+100", () => Adjust(100)));
        line.Children.Add(SheetButton(Tr("重置", "Reset"), () => Adjust(0)));
        body.Children.Add(Pair(label, line));
        var choose = Stack(6, Orientation.Horizontal);
        choose.Children.Add(SheetButton(Tr("选择文件", "Choose file"), () => PickLyrics(song)));
        if (song.CaptionFile != null) choose.Children.Add(SheetButton(Tr("自动", "Auto"), () =>
        {
            ChangeCaption(song with { CaptionFile = null }); Settings(Section.Labs);
        }));
        body.Children.Add(FormRow(Tr("当前歌词", "Current lyrics"), choose, player.Captions.Source));
    }

    private async Task<string?> PickFolder()
    {
        var picker = new FolderPicker(); picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, hwnd);
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private void EditTags(Song song)
    {
        var fields = Stack();
        var title = new TextBox { Header = Tr("标题", "Title"), Text = song.Title, MaxLength = 512 };
        var artist = new TextBox { Header = Tr("艺术家", "Artist"), Text = song.Artist, MaxLength = 512 };
        var album = new TextBox { Header = Tr("专辑", "Album"), Text = song.Album, MaxLength = 512 };
        string ext = Path.GetExtension(song.FilePath);
        var file = new TextBox { Header = Tr("副本文件名", "Copy name"), Text = Path.GetFileNameWithoutExtension(song.FilePath) + " (copy)" + ext };
        foreach (var f in new[] { title, artist, album, file }) fields.Children.Add(f);
        var status = Text(Tr("仅修改新副本，不覆盖已有文件。", "Only a new copy will be written."), 12, 400, .72);
        fields.Children.Add(status);
        async void Export()
        {
            if (Path.GetFileName(file.Text) != file.Text || file.Text.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                !file.Text.EndsWith(ext, StringComparison.OrdinalIgnoreCase)) { status.Text = Tr("请保留原格式", "Keep original extension"); return; }
            try
            {
                if (await PickFolder() is not { } dir) return;
                var target = Path.Combine(dir, file.Text);
                string t = title.Text, a = artist.Text, b = album.Text;
                await Task.Run(() => Metadata.ExportAsync(song, target, t, a, b));
                ClosePanel(); Notify(Tr("副本已导出", "Copy exported"));
            }
            catch (Exception ex)
            {
                Paths.Log("tag export", ex);
                status.Text = Tr("无法写入新副本，请检查名称或文件格式。", "Could not save copy. Check name and format.");
            }
        }
        fields.Children.Add(Btn(Tr("选择目录并导出副本", "Choose folder and export"), Export, true));
        ShowPanel(Tr("编辑歌曲信息", "Edit metadata"), ScrollBox(fields), 478, 510);
    }

    private async void CheckUpdates()
    {
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(12), MaxResponseContentBufferSize = 4_194_304 };
            var current = typeof(App).Assembly.GetName().Version!;
            client.DefaultRequestHeaders.UserAgent.ParseAdd($"LyricsAdapter/{current.ToString(3)}");
            using var doc = JsonDocument.Parse(await client.GetStringAsync("https://api.github.com/repos/xwsjjctz/LyricsAdapter/releases", lifetime.Token));
            foreach (var release in doc.RootElement.EnumerateArray())
            {
                if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean()) continue;
                string tag = release.GetProperty("tag_name").GetString() ?? "";
                string number = tag.TrimStart('v');
                if (!Version.TryParse(number, out var ver) || ver <= current) continue;
                // Build.ps1 uses a stable archive name. The release tag carries
                // the version. An Electron installer alone is not an update.
                if (!release.GetProperty("assets").EnumerateArray().Any(a => a.GetProperty("name").GetString() is
                    "LyricsAdapter-win-x64.zip" or "LyricsAdapter-win-x64.7z" or
                    "LyricsAdapter-win-x64-system.zip" or "LyricsAdapter-win-x64-system.7z")) continue;
                await Launcher.LaunchUriAsync(new Uri("https://github.com/xwsjjctz/LyricsAdapter/releases/tag/" + Uri.EscapeDataString(tag)));
                return;
            }
            Notify(Tr("未找到更新的 LyricsAdapter 正式版", "No newer stable release of LyricsAdapter found"));
        }
        catch (Exception ex) { Paths.Log("update", ex); Notify(Tr("无法检查更新", "Update check failed")); }
    }
}
