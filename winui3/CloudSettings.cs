// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private readonly SecretStore secrets = new(Paths.Root);
    private readonly Dictionary<string, Func<string, string, MediaRequest>> connections = [];
    private WebDavAccount? davAccount;
    private Drive? drive;
    private bool usingDrive, davLoaded, driveLoaded;

    private void BindProvider(string provider)
    {
        var session = Manager.Session(provider);
        foreach (var shelf in new[] { lib.Online, lib.PlaylistQueue })
            Bind(shelf, provider, session);
        lib.Select(lib.Active, lib.Active.Current, resume: true);
    }

    private static void Bind(Shelf shelf, string provider, string session)
    {
        for (int i = 0; i < shelf.Songs.Count; i++)
            if (shelf.Songs[i] is { Remote: { } remote } song && remote.Provider == provider)
                shelf.Songs[i] = song with { Remote = remote with { Connection = session } };
    }

    private void RestoreConnections()
    {
        // Rebuild only the in-memory resolvers. No scans, plugin execution or network on restore.
        try
        {
            if (lib.Online.Songs.Count + lib.PlaylistQueue.Songs.Count > 0)
                foreach (var plugin in Manager.Installed.Where(p => p.Music && p.Enabled)) BindProvider(plugin.Id);
        }
        catch (Exception ex) { Paths.Log("restore plugins", ex); }
        foreach (var shelf in lib.Clouds)
        {
            try
            {
                string session = Guid.NewGuid().ToString("N");
                if (shelf == lib.WebDav && secrets.Read<WebDavAccount>("dav") is { } dav)
                {
                    var client = new WebDav(dav);
                    davAccount = dav;
                    davLoaded = true;
                    connections[session] = (key, _) => client.Request(key);
                    Bind(shelf, "webdav", session);
                }
                if (shelf == lib.GoogleDrive && secrets.Read<DriveAccount>("drive") is { } account)
                {
                    drive = new(account, KeepDrive);
                    driveLoaded = true;
                    connections[session] = drive.Request;
                    Bind(shelf, "gdrive", session);
                }
            }
            catch (Exception ex) { Paths.Log("restore cloud", ex); }
        }
        lib.Select(lib.Active, lib.Active.Current, resume: true);
    }

    private static TextBox Field(string name, string initial = "", string placeholder = "")
    {
        var field = new TextBox { Header = name, Text = initial, PlaceholderText = placeholder, CornerRadius = new(8), MaxLength = 8192 };
        AutomationProperties.SetName(field, name);
        return field;
    }
    private static PasswordBox SecretField(string name, string placeholder = "")
    {
        var box = new PasswordBox { Header = name, PlaceholderText = placeholder, MaxLength = 8192, CornerRadius = new(8) };
        AutomationProperties.SetName(box, name);
        return box;
    }
    private string Explain(Exception ex) => ex switch
    {
        PluginRuntimeException { InnerException: InvalidDataException } =>
            Tr("Node.js 校验失败，已停止启动插件。请重试。", "Node.js verification failed. The plugin was not started. Please retry."),
        PluginRuntimeException =>
            Tr("无法准备 Node.js。请检查网络和磁盘空间后重试。", "Could not prepare Node.js. Check your connection and disk space, then retry."),
        OperationCanceledException => Tr("请求超时或已取消。", "Request timed out or cancelled."),
        UnauthorizedAccessException or HttpRequestException { StatusCode: System.Net.HttpStatusCode.Forbidden or System.Net.HttpStatusCode.Unauthorized }
            => Tr("访问被拒绝，请检查账户或重新授权。", "Access denied. Check your account or sign in again."),
        HttpRequestException { StatusCode: { } status } => Tr($"服务器返回 HTTP {(int)status}。", $"Server returned HTTP {(int)status}."),
        HttpRequestException => Tr("连接失败，请检查地址与网络。", "Cannot connect. Check the address and network."),
        InvalidDataException or UriFormatException => Tr("地址、返回格式或数据大小不符合要求。", "Invalid address, format or data size."),
        System.Security.Cryptography.CryptographicException => Tr("此 Windows 账户无法解密保存的凭据。", "Credentials unavailable for this Windows user."),
        _ => Tr("操作未完成，请检查设置。", "Request failed. Check the settings.")
    };
    private async void WithStatus(Button sender, TextBlock status, CancellationToken token, Func<CancellationToken, Task> action)
    {
        if (!sender.IsEnabled || token.IsCancellationRequested) return;
        sender.IsEnabled = false;
        status.Text = Tr("正在连接…", "Connecting…");
        try { await action(token); }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex)
        {
            Paths.Log("account request", ex);
            if (!token.IsCancellationRequested) status.Text = Explain(ex);
        }
        finally { if (!token.IsCancellationRequested) sender.IsEnabled = true; }
    }
    private void KeepDrive(DriveAccount next)
    {
        if (!preview) secrets.Write("drive", next);
    }
    partial void CloudSettings(StackPanel body, CancellationToken token, Action<bool> setDirty)
    {
        // Keep the second provider usable if the first account cannot be
        // decrypted. Never offer an empty draft over an unreadable account.
        Exception? davError = null, driveError = null;
        if (!preview && !davLoaded)
        {
            try { davAccount = secrets.Read<WebDavAccount>("dav"); davLoaded = true; }
            catch (Exception ex) { Paths.Log("webdav account", ex); davError = ex; }
        }
        if (!preview && !driveLoaded)
        {
            try
            {
                if (secrets.Read<DriveAccount>("drive") is { } savedDrive)
                {
                    drive = new(savedDrive, KeepDrive);
                    usingDrive = davAccount == null;
                }
                driveLoaded = true;
            }
            catch (Exception ex) { Paths.Log("drive account", ex); driveError = ex; }
        }
        var selector = Stack(6);
        string label = Tr("云端来源", "Cloud source");
        var name = Text(label, 12, 400, .78);
        name.Margin = new(2, 0, 0, 0);
        selector.Children.Add(name);
        var source = new ComboBox
        {
            Height = 40, HorizontalAlignment = HorizontalAlignment.Stretch, CornerRadius = new(4)
        };
        AccentControl(source);
        AutomationProperties.SetName(source, label);
        foreach (bool google in new[] { false, true })
        {
            var option = Stack(8, Orientation.Horizontal);
            string text = google ? "Google Drive · OAuth 2.0" : lib.WebDav.Label(Pref.English) + " · WebDAV";
            if (google ? drive != null : davAccount != null) text += " ✓";
            var image = new BitmapImage(new Uri("ms-appx:///Assets/" + (google ? "source-gdrive.png" : "source-123pan.png")));
            var icon = ArtworkTile(18);
            icon.Children.Add(new Image { Source = image, Stretch = Microsoft.UI.Xaml.Media.Stretch.UniformToFill });
            option.Children.Add(icon);
            option.Children.Add(SingleLine(text));
            AutomationProperties.SetName(option, text);
            source.Items.Add(option);
        }
        source.SelectedIndex = usingDrive ? 1 : 0;
        selector.Children.Add(source);
        body.Children.Add(selector);
        // Switching sources only changes visibility. The two drafts live as
        // long as the settings panel, including unsaved password fields.
        bool davDirty = false, driveDirty = false;
        var dav = Stack(12);
        var googleDrive = Stack(16);
        if (davError != null) dav.Children.Add(Text(Explain(davError)));
        else DavSettings(dav, token, dirty => { davDirty = dirty; setDirty(davDirty || driveDirty); });
        if (driveError != null) googleDrive.Children.Add(Text(Explain(driveError)));
        else DriveSettings(googleDrive, token, dirty => { driveDirty = dirty; setDirty(davDirty || driveDirty); });
        var server = Card(dav, new(16));
        var account = Card(googleDrive, new(16));
        var forms = new Grid();
        forms.Children.Add(server);
        forms.Children.Add(account);
        body.Children.Add(forms);
        void SelectProvider()
        {
            usingDrive = source.SelectedIndex == 1;
            server.Visibility = usingDrive ? Visibility.Collapsed : Visibility.Visible;
            account.Visibility = usingDrive ? Visibility.Visible : Visibility.Collapsed;
        }
        source.SelectionChanged += (_, _) => SelectProvider();
        SelectProvider();
    }

    private void CloudField(Control field)
    {
        AccentControl(field);
        if (field is TextBox text) text.Header = null;
        if (field is PasswordBox secret) secret.Header = null;
        field.Height = 42;
        field.Padding = new(12, 8, 12, 8);
        field.CornerRadius = new(4);
    }

    private void DavSettings(StackPanel body, CancellationToken token, Action<bool> dirty)
    {
        const string preset = "https://dav.123pan.cn/webdav";
        var saved = davAccount;
        var address = Field(Tr("服务器及音乐目录", "Server and music folder"), saved?.Address ?? "", preset);
        var user = Field(Tr("账号", "Account"), saved?.Username ?? "", Tr("账号", "Account"));
        var pass = SecretField(Tr("应用密码", "App password"), saved == null ?
            Tr("应用密码", "App password") : Tr("已保存，留空继续使用", "Leave blank to retain"));
        foreach (Control field in new Control[] { address, user, pass })
        {
            CloudField(field);
            body.Children.Add(field);
        }
        var unsaved = Text(Tr("有未保存的更改", "Unsaved changes"), 12, 400, .55);
        unsaved.Visibility = Visibility.Collapsed;
        void Mark()
        {
            bool changed = address.Text != (saved?.Address ?? "") || user.Text != (saved?.Username ?? "") || pass.Password.Length != 0;
            unsaved.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
            dirty(changed);
        }
        address.TextChanged += (_, _) => Mark();
        user.TextChanged += (_, _) => Mark();
        pass.PasswordChanged += (_, _) => Mark();
        var status = StatusLine();
        var fill = SheetButton(Tr("使用 123网盘地址", "Use 123Pan URL"), () => address.Text = preset);
        fill.Visibility = Visibility.Collapsed;
        address.GotFocus += (_, _) =>
        {
            if (address.Text.Length == 0) fill.Visibility = Visibility.Visible;
        };
        address.TextChanged += (_, _) => fill.Visibility = address.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var scan = SheetButton(Tr("测试并保存", "Test and save"), primary: true);
        scan.IsEnabled = !preview;
        scan.Click += (_, _) => WithStatus(scan, status, token, async ct =>
        {
            string endpoint = WebDav.Root(address.Text).AbsoluteUri;
            string name = user.Text.Trim();
            string password = pass.Password;
            if (password.Length == 0 && saved != null && WebDav.Root(saved.Address).AbsoluteUri == endpoint && name == saved.Username)
                password = saved.Password;
            var account = new WebDavAccount(endpoint, name, password);
            var client = new WebDav(account);
            var songs = await client.Scan(ScanProgress(status, ct), ct);
            ct.ThrowIfCancellationRequested();
            if (!preview) secrets.Write("dav", account);
            if (davAccount != null && (davAccount.Username != name || davAccount.Address != endpoint))
                DisconnectShelf(lib.WebDav);
            davAccount = account;
            PresentCloud(lib.WebDav, songs, (key, _) => client.Request(key));
        });
        var notes = Stack(0);
        notes.Children.Add(fill);
        if (saved != null)
            notes.Children.Add(SheetButton(Tr("忘记账户", "Forget"), () => ForgetCloud(false)));
        body.Children.Add(Pair(Pair(notes, unsaved), scan));
        body.Children.Add(status);
    }
    private Progress<int> ScanProgress(TextBlock label, CancellationToken ct) => new(n =>
    {
        if (!ct.IsCancellationRequested) label.Text = Tr($"已发现 {n} 首，正在扫描…", $"Scanning… {n} tracks found");
    });
    private void PruneConnections()
    {
        var keep = lib.Clouds.Select(s => s.Songs.FirstOrDefault()?.Remote?.Connection)
            .Append(lib.Current?.Remote?.Connection).ToHashSet();
        foreach (var old in connections.Keys.Where(key => !keep.Contains(key)).ToArray()) connections.Remove(old);
    }
    private void ApplyCloud(Shelf shelf, List<Song> songs, Func<string, string, MediaRequest> resolve)
    {
        if (songs.Count == 0)
        {
            DisconnectShelf(shelf);
            Notify(Tr("该目录中没有可播放的歌曲", "No playable tracks in this folder."));
            return;
        }
        string id = Guid.NewGuid().ToString("N");
        connections[id] = resolve;
        lib.ReplaceRemote(shelf, songs.Select(s => s with { Remote = s.Remote! with { Connection = id } }));
        // A playing snapshot may still use the previous connection after a rescan.
        PruneConnections();
        Notify(shelf.Label(Pref.English) + " · " + Tr($"已同步 {songs.Count} 首", $"Synced {songs.Count} tracks"));
    }
    private void PresentCloud(Shelf shelf, List<Song> songs, Func<string, string, MediaRequest> resolve)
    {
        if (pendingShelf == shelf) CancelShelfLoad();
        ApplyCloud(shelf, songs, resolve);
        if (songs.Count > 0) Browse(shelf);
        else Refresh();
    }
    private void DisconnectShelf(Shelf shelf)
    {
        if (pendingShelf == shelf) CancelShelfLoad();
        if (lib.Active == shelf)
        {
            lib.Select(lib.Local, lib.Local.Current ?? lib.Local.Songs.FirstOrDefault(), resume: true);
            player.Reconcile();
        }
        if (lib.View == shelf) lib.View = lib.Local;
        shelf.Songs.Clear();
        shelf.CurrentId = null;
        shelf.Scroll = shelf.Position = 0;
        shelf.Category = shelf.Search = shelf.Group = "";
        shelf.Loaded = shelf.Failed = false;
        PruneConnections();
    }
    private void ForgetCloud(bool google)
    {
        try
        {
            if (preview) return;
            if (google)
            {
                if (drive is { } client) client.Retire(() => secrets.Forget("drive"));
                else secrets.Forget("drive");
                drive = null;
            }
            else
            {
                secrets.Forget("dav");
                davAccount = null;
            }
            DisconnectShelf(google ? lib.GoogleDrive : lib.WebDav);
            Refresh(); Settings(Section.Cloud);
        }
        catch (Exception ex) { Notify(Explain(ex)); }
    }
}
