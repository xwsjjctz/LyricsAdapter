// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private readonly SecretStore secrets = new(Paths.Root);
    private readonly Dictionary<string, Func<string, string, MediaRequest>> connections = [];
    private WebDavAccount? davAccount;
    private Drive? drive;
    private bool usingDrive, accountsLoaded;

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
    partial void CloudSettings(StackPanel body, CancellationToken token)
    {
        if (!accountsLoaded)
        {
            try
            {
                if (!preview)
                {
                    davAccount = secrets.Read<WebDavAccount>("dav");
                    if (secrets.Read<DriveAccount>("drive") is { } account)
                    {
                        drive = new(account, KeepDrive);
                        usingDrive = davAccount == null;
                    }
                }
                accountsLoaded = true;
            }
            catch (Exception ex) { Paths.Log("accounts", ex); body.Children.Add(Text(Explain(ex))); return; }
        }
        var modes = Stack(6, Orientation.Horizontal);
        modes.Children.Add(Btn("WebDAV", () => { usingDrive = false; Settings(2); }, !usingDrive));
        modes.Children.Add(Btn("Google Drive", () => { usingDrive = true; Settings(2); }, usingDrive));
        body.Children.Add(ScrollBox(modes, true));
        if (usingDrive) DriveSettings(body, token);
        else DavSettings(body, token);
        body.Children.Add(Text(preview ? Tr("预览模式不会保存账户。", "Accounts are temporary in preview.") :
            Tr("凭据由当前 Windows 账户加密。关闭面板会取消扫描。", "Credentials are protected by your Windows account. Close to cancel scanning."), 12, 400, .72));
    }
    private void DavSettings(StackPanel body, CancellationToken token)
    {
        const string preset = "https://dav.123pan.cn/webdav";
        var saved = davAccount;
        var address = Field(Tr("服务器及音乐目录", "Server and folder"), saved?.Address ?? "", "https://example.org/dav/music/");
        var user = Field(Tr("用户名", "Username"), saved?.Username ?? "");
        var pass = SecretField(Tr("密码或应用专用密码", "Password or app password"),
            saved == null ? "" : Tr("已保存，留空继续使用", "Leave blank to retain"));
        body.Children.Add(Pair(address, Btn(Tr("123 网盘", "123Pan"), () => address.Text = preset)));
        body.Children.Add(Text(Tr("使用 HTTPS，只有本机地址允许 HTTP。", "Use HTTPS. HTTP is allowed only on localhost."), 12, 400, .67));
        body.Children.Add(user);
        body.Children.Add(pass);
        var status = Text("", 13);
        var scan = Btn(Tr("连接并同步", "Connect and sync"), () => { }, true);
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
            davAccount = account;
            PresentCloud(songs, (key, _) => client.Request(key));
        });
        body.Children.Add(status);
        body.Children.Add(saved == null ? scan : Pair(scan, Btn(Tr("忘记账户", "Forget"), () => ForgetCloud(false))));
    }
    private void DriveSettings(StackPanel body, CancellationToken token)
    {
        var saved = drive?.Account;
        var id = Field(Tr("桌面应用 OAuth 客户端 ID", "Desktop OAuth client ID"), saved?.ClientId ?? "", "…apps.googleusercontent.com");
        var secret = SecretField(Tr("客户端密钥", "Client secret"), saved == null ? "" : Tr("留空继续使用已保存的密钥", "Leave blank to retain"));
        var status = Text("", 13);
        var connect = Btn(saved == null ? Tr("在浏览器中授权", "Sign in via browser") : Tr("重新授权", "Sign in again"), () => { }, true);
        connect.Click += (_, _) => WithStatus(connect, status, token, async ct =>
        {
            string clientId = id.Text.Trim();
            string key = secret.Password;
            if (key.Length == 0 && saved?.ClientId == clientId) key = saved.ClientSecret;
            var candidate = new Drive(new DriveAccount(clientId, key), KeepDrive);
            status.Text = Tr("等待 Google Drive 只读授权…", "Waiting for read-only access…");
            await candidate.SignIn(async url => await Launcher.LaunchUriAsync(url), ct);
            ct.ThrowIfCancellationRequested();
            drive?.Retire(); drive = candidate;
            Settings(2);
        });
        body.Children.Add(id); body.Children.Add(secret);
        body.Children.Add(Text(Tr("仅请求 Google Drive 只读权限。请使用已启用 Drive API 的桌面应用凭据。",
            "Uses read-only Drive access. Enter desktop credentials with Drive API enabled."), 12, 400, .76));
        body.Children.Add(saved == null ? connect : Pair(connect, Btn(Tr("断开账户", "Disconnect"), () => ForgetCloud(true))));
        body.Children.Add(status);
        if (drive is not { } client || saved == null) return;
        var folder = Field(Tr("文件夹 ID", "Folder ID"), saved.FolderId);
        var name = Text(saved.FolderName, 14, 600);
        body.Children.Add(Pair(name, Btn(Tr("选择文件夹", "Choose folder"), () => DriveFolders(client, [new("root", "Google Drive", true)]))));
        body.Children.Add(folder);
        var scan = Btn(Tr("扫描并同步", "Scan and sync"), () => { }, true);
        scan.Click += (_, _) => WithStatus(scan, status, token, async ct =>
        {
            string key = folder.Text.Trim();
            var songs = await client.Scan(key, ScanProgress(status, ct), ct);
            ct.ThrowIfCancellationRequested();
            client.SetFolder(key, key == saved.FolderId ? saved.FolderName : key);
            PresentCloud(songs, client.Request);
        });
        body.Children.Add(scan);
    }
    private async void DriveFolders(Drive client, List<CloudEntry> path)
    {
        var current = path[^1];
        var body = Stack();
        var message = Text(Tr("正在读取文件夹…", "Loading folders…"));
        body.Children.Add(message);
        var choose = Btn(Tr("使用此文件夹", "Select this folder"), () =>
        {
            try { client.SetFolder(current.Key, current.Name); Settings(2); }
            catch (Exception ex) { message.Text = Explain(ex); }
        }, true);
        var back = Btn(Tr("返回", "Back"), () => { if (path.Count == 1) Settings(2); else DriveFolders(client, path[..^1]); });
        var token = ShowPanel(current.Name, ScrollBox(body), 474, 540, Pair(back, choose));
        try
        {
            var entries = await client.List(current.Key, token);
            if (token.IsCancellationRequested) return;
            foreach (var folder in entries.Where(x => x.Folder && !path.Any(s => s.Key == x.Key)).OrderBy(x => x.Name, CloudFiles.Natural))
                body.Children.Add(Btn(folder.Name, () => DriveFolders(client, [.. path, folder])));
            message.Text = body.Children.Count == 1 ? Tr("没有子文件夹", "No subfolders") : "";
        }
        catch (Exception ex) { if (!token.IsCancellationRequested) message.Text = Explain(ex); }
    }
    private Progress<int> ScanProgress(TextBlock label, CancellationToken ct) => new(n =>
    {
        if (!ct.IsCancellationRequested) label.Text = Tr($"已发现 {n} 首，正在扫描…", $"Scanning… {n} tracks found");
    });
    private void PresentCloud(List<Song> songs, Func<string, string, MediaRequest> resolve)
    {
        string id = Guid.NewGuid().ToString("N");
        // Keep the resolver of a playing queue even if another account is browsed.
        foreach (string old in connections.Keys.Where(key => key != lib.Current?.Remote?.Connection).ToArray()) connections.Remove(old);
        connections[id] = resolve;
        lib.ReplaceRemote(lib.Cloud, songs.Select(s => s with { Remote = s.Remote! with { Connection = id } }));
        Browse(lib.Cloud);
        Notify(Tr($"云端曲库已同步 {songs.Count} 首", $"Synced {songs.Count} tracks"));
    }
    private void ForgetCloud(bool google)
    {
        try
        {
            if (!preview) secrets.Forget(google ? "drive" : "dav");
            if (google) { drive?.Retire(); drive = null; } else davAccount = null;
            var origin = google ? Origin.Drive : Origin.WebDav;
            if (lib.Current?.Source == origin)
            {
                lib.Select(lib.Local, lib.Local.Current ?? lib.Local.Songs.FirstOrDefault(), resume: true);
                player.Reconcile();
            }
            if (lib.Cloud.Songs.FirstOrDefault()?.Source == origin) lib.ReplaceRemote(lib.Cloud, []);
            foreach (var key in connections.Keys.Where(key => key != lib.Current?.Remote?.Connection &&
                key != lib.Cloud.Songs.FirstOrDefault()?.Remote?.Connection).ToArray()) connections.Remove(key);
            Refresh(); Settings(2);
        }
        catch (Exception ex) { Notify(Explain(ex)); }
    }
}
