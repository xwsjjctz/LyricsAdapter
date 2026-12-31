// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private void DriveSettings(StackPanel body, CancellationToken token, Action<bool> dirty)
    {
        var client = drive;
        var saved = client?.Account;
        var fields = Stack(12);
        string secretTitle = Tr("OAuth Client Secret（可选）", "OAuth Client Secret (optional)");
        var id = Field("OAuth Client ID", saved?.ClientId ?? "", "1234567890-abc123.apps.googleusercontent.com");
        var secret = SecretField(secretTitle, saved?.ClientSecret.Length > 0 ?
            Tr("已保存 Secret，留空则保留", "Leave empty to keep the saved secret") :
            Tr("仅在 Google 签发时填写", "Only needed if Google issued one"));
        CloudField(id);
        CloudField(secret);
        fields.Children.Add(Text("OAuth Client ID", 12, 400, .78));
        fields.Children.Add(id);
        fields.Children.Add(Text(secretTitle, 12, 400, .78));
        fields.Children.Add(secret);
        body.Children.Add(fields);
        var folder = Field(Tr("文件夹 ID", "Folder ID"), saved?.FolderId ?? "");
        void Mark() => dirty(id.Text != (saved?.ClientId ?? "") || secret.Password.Length != 0 ||
            folder.Text != (client?.Account.FolderId ?? ""));
        id.TextChanged += (_, _) => Mark();
        secret.PasswordChanged += (_, _) => Mark();
        folder.TextChanged += (_, _) => Mark();

        var status = StatusLine();
        var account = Stack(8);
        account.Children.Add(Text(saved == null ? Tr("尚未连接", "Not connected") :
            Tr("已连接 Google 账号", "Connected to Google Drive"), 12, 400, .78));
        var actions = Stack(8, Orientation.Horizontal);
        var connect = IconButton(saved == null ? Tr("登录 Google Drive", "Sign in to Google Drive") :
            Tr("重新授权", "Sign in again"), Symbols.Login, primary: saved == null);
        var disconnect = IconButton(Tr("断开连接", "Disconnect"), Symbols.Logout, () => ForgetCloud(true));
        connect.IsEnabled = !preview;
        disconnect.IsEnabled = client != null;
        connect.Click += (_, _) => WithStatus(connect, status, token, async ct =>
        {
            string clientId = id.Text.Trim();
            string key = secret.Password;
            if (key.Length == 0 && saved?.ClientId == clientId) key = saved.ClientSecret;
            // A pending browser login must never write into the current account.
            var candidate = new Drive(new DriveAccount(clientId, key), static _ => { });
            status.Text = Tr("等待 Google Drive 只读授权…", "Waiting for read-only access…");
            await candidate.SignIn(async url => await Launcher.LaunchUriAsync(url), ct);
            ct.ThrowIfCancellationRequested();
            if (drive != client) throw new OperationCanceledException();
            var next = new Drive(candidate.Account, KeepDrive);
            if (client != null) client.Retire(() => KeepDrive(next.Account));
            else KeepDrive(next.Account);
            drive = next;
            DisconnectShelf(lib.GoogleDrive);
            Refresh();
            Settings(Section.Cloud);
        });
        actions.Children.Add(connect);
        actions.Children.Add(disconnect);
        account.Children.Add(actions);
        account.Children.Add(status);
        body.Children.Add(account);
        DriveBrowser(body, client, folder, token);
    }

    // Browsing folders must not remount the settings sheet or lose either source's draft.
    private void DriveBrowser(StackPanel body, Drive? client, TextBox folder, CancellationToken token)
    {
        var folders = Stack(8);
        folders.Children.Add(Text(Tr("音乐文件夹", "Music folder"), 12, 500, .78));
        var path = new List<CloudEntry> { new("root", "Google Drive", true) };
        var crumb = Text("Google Drive", 12, 400, .55);
        var row = Stack(8, Orientation.Horizontal);
        var up = IconButton(Tr("返回上一级目录", "Go to the parent folder"), Symbols.Up, iconOnly: true);
        var refresh = IconButton(Tr("刷新目录列表", "Refresh the folder list"), Symbols.Refresh, iconOnly: true);
        row.Children.Add(up);
        row.Children.Add(refresh);
        folders.Children.Add(row);
        folders.Children.Add(crumb);
        var entries = Stack(0);
        var view = SheetScroll(entries);
        view.MaxHeight = 192;
        folders.Children.Add(new Border { Child = view, BorderThickness = new(1), BorderBrush = Tone(.08) });
        var selected = Text("", 12, 400, .58);
        var hint = Text(Tr("点「使用此文件夹」把当前目录设为音乐文件夹", "Select the current folder to use it for music."), 12, 400, .58);
        var info = Stack(0);
        info.Children.Add(selected);
        info.Children.Add(hint);
        var choose = IconButton(Tr("使用此文件夹", "Use this folder"), Symbols.Check);
        folders.Children.Add(Pair(info, choose));
        body.Children.Add(folders);
        var status = StatusLine();
        var sync = IconButton(Tr("立即同步", "Sync now"), Symbols.Sync);
        var syncRow = Stack(8);
        syncRow.Children.Add(sync);
        syncRow.Children.Add(status);
        body.Children.Add(syncRow);
        if (client != null)
        {
            // Retain direct access by ID for shared folders outside My Drive.
            folder.Header = null;
            AccentControl(folder);
            var manual = new Expander
            {
                Header = Tr("文件夹 ID", "Folder ID"), Content = folder,
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch
            };
            body.Children.Add(manual);
        }
        bool busy = false;
        void Update()
        {
            if (token.IsCancellationRequested) return;
            string key = folder.Text.Trim();
            var current = client?.Account;
            string name = current != null && key == current.FolderId ? current.FolderName : key;
            selected.Text = key.Length == 0 ? Tr("尚未选择音乐文件夹", "No music folder selected") :
                Tr("当前选定 ", "Selected ") + name;
            up.IsEnabled = !busy && path.Count > 1;
            refresh.IsEnabled = !busy && client != null;
            choose.IsEnabled = !busy && client != null && current?.FolderId != path[^1].Key;
            hint.Visibility = choose.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
            view.IsEnabled = folder.IsEnabled = !busy;
            sync.IsEnabled = !busy && client != null && Drive.ValidId(key);
        }
        void Choose()
        {
            if (client == null || busy || token.IsCancellationRequested) return;
            try
            {
                var current = path[^1];
                client.SetFolder(current.Key, current.Name);
                folder.Text = current.Key;
                status.Text = Tr("音乐文件夹已保存", "Music folder saved");
                Update();
            }
            catch (Exception ex) { status.Text = Explain(ex); }
        }
        void Message(string message)
        {
            entries.Children.Clear();
            var line = Text(message, 12, 400, .62);
            line.Margin = new(12, 8, 12, 8);
            entries.Children.Add(line);
        }
        async void BrowseTo(CloudEntry? next, bool parent = false)
        {
            if (client == null || busy || token.IsCancellationRequested) return;
            if (parent && path.Count > 1) path.RemoveAt(path.Count - 1);
            if (next != null) path.Add(next);
            crumb.Text = string.Join(" / ", path.Select(s => s.Name));
            busy = true;
            status.Text = "";
            Update();
            Message(Tr("正在加载目录…", "Loading folders…"));
            try
            {
                var found = await client.List(path[^1].Key, token);
                if (token.IsCancellationRequested) return;
                entries.Children.Clear();
                var visible = found.Where(x => x.Folder && !path.Any(p => p.Key == x.Key))
                    .OrderBy(x => x.Name, CloudFiles.Natural).ToArray();
                void Show(int offset)
                {
                    const int batch = 64;
                    foreach (var entry in visible.Skip(offset).Take(batch))
                        entries.Children.Add(FolderButton(entry));
                    if (offset + batch >= visible.Length) return;
                    var more = SheetButton(Tr("查看更多", "Show more"));
                    more.Click += (_, _) =>
                    {
                        entries.Children.Remove(more);
                        Show(offset + batch);
                    };
                    entries.Children.Add(more);
                }
                Button FolderButton(CloudEntry entry)
                {
                    var button = BareButton(Tr("进入文件夹 ", "Open folder ") + entry.Name, () => BrowseTo(entry));
                    var name = SingleLine(entry.Name, 12, 400, .8);
                    var grid = new Grid { Padding = new(12, 8, 12, 8), ColumnSpacing = 8 };
                    grid.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
                    grid.ColumnDefinitions.Add(new() { Width = new(1, GridUnitType.Star) });
                    grid.Children.Add(Symbols.Icon(Symbols.Directory, 14));
                    Grid.SetColumn(name, 1);
                    grid.Children.Add(name);
                    button.Content = grid;
                    button.HorizontalAlignment = HorizontalAlignment.Stretch;
                    return button;
                }
                Show(0);
                view.ChangeView(null, 0, null, true);
                if (entries.Children.Count == 0) Message(Tr("此目录下没有子文件夹", "No subfolders here"));
            }
            catch (Exception ex) { if (!token.IsCancellationRequested) Message(Explain(ex)); }
            finally { busy = false; Update(); }
        }
        up.Click += (_, _) => BrowseTo(null, true);
        refresh.Click += (_, _) => BrowseTo(null);
        choose.Click += (_, _) => Choose();
        sync.Click += (_, _) => WithStatus(sync, status, token, async ct =>
        {
            if (client == null || busy) return;
            var key = folder.Text.Trim();
            busy = true;
            Update();
            try
            {
                var songs = await client.Scan(key, ScanProgress(status, ct), ct);
                ct.ThrowIfCancellationRequested();
                if (key != client.Account.FolderId) client.SetFolder(key, key);
                PresentCloud(lib.GoogleDrive, songs, client.Request);
            }
            finally { busy = false; Update(); }
        });
        folder.TextChanged += (_, _) => Update();
        Message(client == null ? Tr("请先登录 Google Drive 再浏览目录", "Sign in to Google Drive to browse folders") :
            Tr("点击刷新，浏览 Google Drive 文件夹", "Refresh to browse Google Drive folders"));
        Update();
    }
}
