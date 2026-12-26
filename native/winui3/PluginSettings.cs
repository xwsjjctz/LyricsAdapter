// SPDX-License-Identifier: GPL-3.0-only
using System.Globalization;
using System.Text.Json;
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private void PluginChange(Action action, string? provider = null)
    {
        try
        {
            action();
            if (provider != null) RefreshProvider(provider, reset: true);
            Settings(Section.Plugins);
        }
        catch (Exception ex) { Paths.Log("plugin change", ex); Notify(Explain(ex)); }
    }
    partial void Plugins(StackPanel body, CancellationToken token, string? expandedPlugin)
    {
        if (preview)
        {
            body.Children.Add(Text(Tr("预览模式不加载或运行个人插件。", "Personal plugins are disabled in preview.")));
            return;
        }
        if (!PluginManager.Available)
        {
            body.Children.Add(Text(Tr("此构建未启用插件。", "Plugin support is disabled in this build.")));
            return;
        }
        var runtime = Text("", 12, 400, .75);
        void UpdateRuntime(int? percent)
        {
            runtime.Text = percent switch
            {
                100 => Tr("正在校验并解压 Node.js…", "Verifying and extracting Node.js…"),
                int n => Tr($"正在下载 Node.js  ·  {n}%", $"Downloading Node.js  ·  {n}%"),
                _ when PluginRuntime.Cached => Tr($"已缓存 Node.js {PluginRuntime.Version}", $"Node.js {PluginRuntime.Version} cached"),
                _ => Tr("首次检查或运行插件时将从 nodejs.org 下载 Node.js（约 36 MiB）。",
                    "The first plugin check or run downloads Node.js from nodejs.org (about 36 MiB).")
            };
        }
        var queue = DispatcherQueue;
        void Changed(int? percent) => queue.TryEnqueue(() => { if (!token.IsCancellationRequested) UpdateRuntime(percent); });
        PluginRuntime.DownloadProgress += Changed;
        token.Register(() => PluginRuntime.DownloadProgress -= Changed);
        UpdateRuntime(null);
        var status = StatusLine();
        var local = SheetButton(Tr("安装本地插件", "Install local plugin"));
        var catalog = SheetButton(Tr("刷新", "Refresh"));
        var installedGroup = Stack(12);
        installedGroup.Children.Add(Pair(Text(Tr("已安装插件", "Installed plugins"), 14, 500), local));
        var catalogGroup = Stack(12);
        catalogGroup.Children.Add(Pair(Text(Tr("官方插件", "Official plugins"), 14, 500), catalog));
        var entries = Stack(12);
        entries.Visibility = Visibility.Collapsed;
        catalogGroup.Children.Add(runtime);
        catalogGroup.Children.Add(entries);
        body.Children.Add(installedGroup);
        body.Children.Add(catalogGroup);
        body.Children.Add(status);
        var extra = Stack(10);
        extra.Children.Add(FormRow(Tr("在线音质", "Audio quality"), Quality()));
        local.Click += (_, _) => WithStatus(local, status, token, async ct =>
        {
            var picker = new FileOpenPicker(); picker.FileTypeFilter.Add(".laplugin");
            InitializeWithWindow.Initialize(picker, hwnd);
            var file = await picker.PickSingleFileAsync();
            if (file == null || ct.IsCancellationRequested) { status.Text = ""; return; }
            var item = await Task.Run(() => PluginManager.Local(file.Path, ct), ct);
            if (!ct.IsCancellationRequested) PreviewPlugin(item);
        });
        catalog.Click += (_, _) => WithStatus(catalog, status, token, async ct =>
        {
            status.Text = Tr("正在获取官方插件…", "Loading official plugins…");
            var catalogItems = await PluginManager.Catalog(ct);
            if (ct.IsCancellationRequested) return;
            var installed = Manager.Installed.Select(p => p.Id).ToHashSet();
            var items = catalogItems.Where(item => !installed.Contains(item.Id)).ToArray();
            entries.Children.Clear();
            entries.Visibility = items.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var item in items)
            {
                var button = SheetButton(Tr("下载安装", "Download and install"));
                button.IsEnabled = item.Version != null;
                button.Click += (_, _) => WithStatus(button, status, token, async stop =>
                {
                    var package = await PluginManager.Official(item.Id, stop);
                    if (!stop.IsCancellationRequested) PreviewPlugin(package);
                });
                var description = Stack(4);
                description.Children.Add(Text(item.Name, 12, 500));
                string kind = item.Kind == "lyrics.translation" ? Tr("歌词翻译", "Lyrics translation") : Tr("音乐源", "Music source");
                string version = item.Version == null ? Tr("暂无可下载版本", "No release available") :
                    Tr("官方版本", "Official version") + " · " + item.Version;
                description.Children.Add(Text(kind + " · " + version, 12, 400, .55));
                if (!string.IsNullOrWhiteSpace(item.Description)) description.Children.Add(Text(item.Description, 12, 400, .78));
                entries.Children.Add(Card(Pair(description, button), new(16)));
            }
            status.Text = items.Length > 0 ? "" : catalogItems.Length == 0 ?
                Tr("暂无可用插件。", "No plugins available.") : Tr("官方插件都已安装。", "All official plugins are installed.");
        });
        try
        {
            var installed = Manager.Installed;
            if (installed.Length == 0)
                installedGroup.Children.Add(Text(Tr("暂无已安装插件。安装音乐插件后即可配置在线音乐。",
                    "No plugins installed. Install a music plugin to set up online music."), 12, 400, .78));
            foreach (var item in installed)
                installedGroup.Children.Add(InstalledCard(item, token, expandedPlugin == item.Id));
            var folder = Path.Combine(Paths.Electron, "plugin");
            var found = PluginManager.Discover(folder).ToArray();
            if (found.Length > 0)
            {
                extra.Children.Add(Text(Tr("从 Electron 导入", "Import from Electron"), 14, 500));
                extra.Children.Add(Text(Tr("仅复制你选中的插件，不会导入登录凭据。", "Only selected plugins are copied. Sign-in details stay in Electron."), 12, 400, .7));
                foreach (var item in found)
                {
                    var examine = SheetButton(Tr("查看", "Review"));
                    examine.Click += (_, _) => WithStatus(examine, status, token, async ct =>
                    {
                        var info = await Task.Run(() => PluginManager.Local(item.Directory, ct), ct);
                        if (!ct.IsCancellationRequested) PreviewPlugin(info);
                    });
                    extra.Children.Add(Form(FormRow(item.Id, examine, item.Version)));
                }
            }
        }
        catch (Exception ex) { Paths.Log("plugin listing", ex); status.Text = Explain(ex); }

        string folderPath = Path.Combine(Paths.Root, "Plugins");
        var storage = Stack(8);
        storage.Children.Add(Text(Tr("插件保存位置", "Plugin location"), 12, 400, .78));
        var path = Text(folderPath, 12, 400, .78);
        path.IsTextSelectionEnabled = true;
        path.TextWrapping = TextWrapping.Wrap;
        storage.Children.Add(path);
        var open = SheetButton(Tr("打开插件文件夹", "Open plugins folder"), async () =>
        {
            try
            {
                if (!preview) Directory.CreateDirectory(folderPath);
                var directory = await Windows.Storage.StorageFolder.GetFolderFromPathAsync(folderPath);
                if (!token.IsCancellationRequested) await Windows.System.Launcher.LaunchFolderAsync(directory);
            }
            catch (Exception ex) { if (!token.IsCancellationRequested) status.Text = Explain(ex); }
        });
        open.IsEnabled = !preview || Directory.Exists(folderPath);
        var repo = BareButton(Tr("查看官方插件仓库", "Official plugin repository"), async () =>
        {
            try { await Windows.System.Launcher.LaunchUriAsync(new Uri("https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins")); }
            catch (Exception ex) { if (!token.IsCancellationRequested) status.Text = Explain(ex); }
        });
        var link = Text((string)repo.Content, 12);
        link.Foreground = Accent;
        link.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
        repo.Content = link;
        var actions = Stack(12, Orientation.Horizontal);
        actions.Children.Add(open);
        actions.Children.Add(repo);
        storage.Children.Add(ScrollBox(actions, true));
        body.Children.Add(storage);
        body.Children.Add(extra);
    }
    private void PreviewPlugin(Package package)
    {
        var info = package.Info;
        var body = Stack(12);
        body.Children.Add(Text(info.Id + "  ·  " + info.Version, 15, 600));
        var features = string.Join("   ", info.Capabilities.Concat(info.Translators));
        if (features.Length > 0) body.Children.Add(Text(features, 13, 400, .8));
        if (info.Manifest.TryGetProperty("permissions", out var permission))
            body.Children.Add(Text(permission.GetRawText(), 12, 400, .75));
        body.Children.Add(Text(Tr("此插件将在独立的 Node.js 进程中运行，可访问网络和你为它保存的配置与凭据。仅安装你信任的代码。",
            "This plugin runs in a Node.js process and can access the network, its settings and saved credentials. Install trusted code only.")));
        body.Children.Add(Text("SHA-256  " + info.Digest, 12, 400, .68));
        bool replace = Manager.Installed.Any(x => x.Id == info.Id);
        if (replace) body.Children.Add(Text(Tr("同名插件将被替换，并保留其原有凭据。", "This replaces the existing plugin and retains its credentials.")));
        if (preview) body.Children.Add(Text(Tr("预览模式只检查清单，不能安装插件。", "Preview is read-only. Installation is unavailable."), 13));
        var trust = Btn(Tr("信任并安装", "Trust and install"), () => PluginChange(() => Manager.Install(package), info.Id), true);
        trust.IsEnabled = !preview;
        body.Children.Add(Pair(Btn(Tr("取消", "Cancel"), () => Settings(Section.Plugins)), trust));
        ShowPanel(info.Name, ScrollBox(body), 446, 560);
    }
    private void PluginDetails(PluginInfo plugin) => Settings(Section.Plugins, plugin.Id);

    private Border InstalledCard(PluginInfo plugin, CancellationToken token, bool expanded)
    {
        var card = Stack(12);
        var label = Stack(4);
        label.Children.Add(Text(plugin.Name + " · " + plugin.Version, 12));
        if (!plugin.Enabled) label.Children.Add(Text(Tr("已禁用", "Disabled"), 12, 400, .78));
        else if (!preview && (plugin.Music && plugin.RequiresCookie || plugin.SupportsPlaylists))
        {
            bool signed = Manager.HasSecret(plugin.Id, "cookie");
            label.Children.Add(Text(signed ? Tr("已登录", "Signed in") : Tr("未登录", "Signed out"), 12, 400, .78));
        }
        var controls = Stack(8, Orientation.Horizontal);
        controls.VerticalAlignment = VerticalAlignment.Center;
        var remove = SheetButton(Tr("卸载", "Uninstall"), async () =>
        {
            bool confirm = await ConfirmSetting(Tr($"卸载 {plugin.Name}？", $"Uninstall {plugin.Name}?"),
                Tr("将删除 Windows 客户端内的插件、设置和登录信息，保留 Electron 版本。",
                    "Removes the plugin, settings and sign-in data from this client. The Electron copy is preserved."),
                Tr("卸载", "Uninstall"));
            if (confirm && !token.IsCancellationRequested) PluginChange(() => Manager.Uninstall(plugin.Id), plugin.Id);
        });
        remove.IsEnabled = !preview;
        controls.Children.Add(remove);
        string name = Tr("设置", "Settings");
        var details = BareButton(Tr(plugin.Name + " 的设置", "Settings for " + plugin.Name));
        var title = Stack(4, Orientation.Horizontal);
        var glyph = Symbols.Icon(Symbols.ExpandMore, 16);
        title.Margin = new(8, 0, 8, 0);
        title.Children.Add(SingleLine(name, 13));
        title.Children.Add(glyph);
        details.Content = title;
        details.Height = 28;
        controls.Children.Add(details);
        var toggle = Switch(plugin.Enabled, on => PluginChange(() =>
        {
            Manager.SetEnabled(plugin.Id, on);
            if (on) { BindProvider(plugin.Id); RefreshProvider(plugin.Id); }
        }, on ? null : plugin.Id));
        toggle.IsEnabled = !preview;
        AccentControl(toggle);
        AutomationProperties.SetName(toggle, Tr("启用 ", "Enable ") + plugin.Name);
        controls.Children.Add(toggle);
        var heading = Pair(label, controls);
        heading.SizeChanged += (_, e) =>
        {
            bool narrow = e.NewSize.Width < 360;
            if (narrow == (heading.RowDefinitions.Count > 0)) return;
            if (narrow)
            {
                heading.RowDefinitions.Add(new() { Height = GridLength.Auto });
                heading.RowDefinitions.Add(new() { Height = GridLength.Auto });
                heading.RowSpacing = 8;
            }
            else heading.RowDefinitions.Clear();
            Grid.SetColumnSpan(label, narrow ? 2 : 1);
            Grid.SetRow(controls, narrow ? 1 : 0);
            Grid.SetColumn(controls, narrow ? 0 : 1);
            Grid.SetColumnSpan(controls, narrow ? 2 : 1);
        };
        card.Children.Add(heading);
        var options = Stack(12);
        options.Visibility = Visibility.Collapsed;
        options.BorderBrush = Tone(.08);
        options.BorderThickness = new(0, 1, 0, 0);
        options.Padding = new(0, 12, 0, 0);
        card.Children.Add(options);
        CancellationTokenSource? editing = null;
        void Collapse()
        {
            editing?.Cancel();
            editing?.Dispose();
            editing = null;
        }
        token.Register(Collapse);
        void Expand(bool show)
        {
            Collapse();
            options.Children.Clear();
            glyph.Glyph = show ? Symbols.ExpandLess : Symbols.ExpandMore;
            options.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (!show || token.IsCancellationRequested) return;
            editing = new CancellationTokenSource();
            try { PluginOptions(plugin, options, editing.Token); }
            catch (Exception ex) { options.Children.Add(Text(Explain(ex), 12)); }
        }
        if (expanded) Expand(true);
        details.Click += (_, _) => Expand(options.Visibility != Visibility.Visible);
        return Card(card, new(16));
    }

    private void PluginOptions(PluginInfo plugin, StackPanel body, CancellationToken token)
    {
        var status = StatusLine();
        if (preview) { body.Children.Add(Text(Tr("预览模式", "Read-only preview"))); return; }
        if (plugin.Enabled)
        {
            if (plugin.Music || plugin.SupportsPlaylists)
            {
                if (plugin.Music)
                    body.Children.Add(SheetButton(Tr("在线搜索", "Search online"), () => { Pref.Provider = plugin.Id; Online(""); }, true));
                bool signed = Manager.HasSecret(plugin.Id, "cookie");
                var cookie = SecretField("Cookie", signed ? Tr("已保存", "Saved") : Tr("手动登录", "Manual sign-in"));
                AccentControl(cookie);
                var save = SheetButton(Tr("验证并保存", "Verify and save"));
                save.Click += (_, _) => WithStatus(save, status, token, async ct =>
                {
                    string raw = cookie.Password.Trim();
                    if (raw.Length == 0 || raw.Any(char.IsControl)) throw new InvalidDataException();
                    var result = await Manager.Call(plugin.Id, "validateCookie", [raw], ct);
                    ct.ThrowIfCancellationRequested();
                    if (!result.Flag("valid")) { status.Text = Tr("验证失败", "Verification failed"); return; }
                    Manager.Credentials(plugin.Id, new() { { "cookie", raw }, { "credential", "" } });
                    RefreshProvider(plugin.Id, reset: true);
                    cookie.Password = ""; status.Text = Tr("登录信息已保存", "Saved");
                    PluginDetails(plugin);
                });
                body.Children.Add(cookie);
                var login = Stack(6, Orientation.Horizontal);
                login.Children.Add(save);
                if (plugin.Id is "qq" or "netease")
                    login.Children.Add(SheetButton(Tr("扫码登录", "Sign in by QR"), () => LoginQr(plugin)));
                if (signed) login.Children.Add(SheetButton(Tr("退出登录", "Sign out"), () => PluginChange(() =>
                    Manager.Credentials(plugin.Id, new() { { "cookie", "" }, { "credential", "" } }), plugin.Id)));
                if (signed && plugin.SupportsPlaylists)
                    login.Children.Add(SheetButton(Tr("刷新歌单", "Refresh playlists"), () => RefreshProvider(plugin.Id)));
                body.Children.Add(ScrollBox(login, true));
            }
            if (plugin.Platform && plugin.Manifest.GetProperty("contributes").TryGetProperty("configuration", out var fields))
                body.Children.Add(SheetButton(Tr("插件配置", "Configuration"), () => ConfigurePlugin(plugin, fields)));
            var verify = SheetButton(Tr("加载插件", "Load plugin"));
            verify.Click += (_, _) => WithStatus(verify, status, token, async ct =>
            {
                await Manager.Call(plugin.Id, "load", [], ct);
                if (!ct.IsCancellationRequested) status.Text = Tr("插件加载成功", "Plugin loaded");
            });
            body.Children.Add(verify);
        }
        body.Children.Add(status);
        body.Children.Add(SheetButton(Tr("清除插件缓存", "Clear cache"), () => PluginChange(() => Manager.ClearCache(plugin.Id))));
    }
    private async void ConfigurePlugin(PluginInfo item, JsonElement fields)
    {
        var body = Stack();
        var status = Text(Tr("读取配置…", "Reading settings…"), 13);
        var token = ShowPanel(item.Name, ScrollBox(body), 492, 558, Pair(Btn(Tr("返回", "Back"), () => PluginDetails(item)), status));
        try
        {
            var values = await Manager.Call(item.Id, "configuration", [], token);
            if (token.IsCancellationRequested) return;
            status.Text = "";
            var reads = new Dictionary<string, Func<object?>>();
            foreach (var field in fields.EnumerateObject())
            {
                var spec = field.Value;
                string title = spec.Str("title"), key = field.Name;
                var value = values.GetProperty(key);
                if (spec.Str("format") == "secret")
                {
                    var password = SecretField(title, Manager.HasSecret(item.Id, key) ? Tr("留空继续使用", "Leave blank to retain") : "");
                    var erase = new CheckBox { Content = Tr("清除", "Clear") };
                    body.Children.Add(Pair(password, erase));
                    reads[key] = () => erase.IsChecked == true ? "" : password.Password.Length > 0 ? password.Password : null;
                }
                else if (spec.TryGetProperty("enum", out var choices))
                {
                    var options = choices.EnumerateArray().ToArray();
                    var names = options.Select(c => c.ToString()).ToArray();
                    var picker = Choice(title, names, Array.IndexOf(names, value.ToString()));
                    picker.MaxWidth = 235; body.Children.Add(Row(title, picker));
                    reads[key] = () => options[picker.SelectedIndex];
                }
                else if (spec.Str("type") == "boolean")
                {
                    var toggle = Switch(value.ValueKind == JsonValueKind.True, _ => { });
                    AccentControl(toggle);
                    body.Children.Add(Row(title, toggle));
                    reads[key] = () => toggle.IsOn;
                }
                else
                {
                    var fieldBox = Field(title, value.ToString());
                    body.Children.Add(fieldBox);
                    reads[key] = () => spec.Str("type") == "number" ? double.Parse(fieldBox.Text, CultureInfo.InvariantCulture) : fieldBox.Text;
                }
                if (spec.Str("description") is { Length: > 0 } help) body.Children.Add(Text(help, 12, 400, .7));
            }
            var save = Btn(Tr("保存配置", "Save settings"), () => { }, true);
            save.Click += (_, _) => WithStatus(save, status, token, async ct =>
            {
                var updates = reads.Select(pair => (pair.Key, Value: pair.Value())).Where(p => p.Value != null).ToDictionary(p => p.Key, p => p.Value);
                await Manager.Call(item.Id, "configuration", [updates], ct);
                // A successful save rotated the account even if the panel was
                // dismissed while the completed call awaited UI dispatch.
                if (item.Music || item.SupportsPlaylists) RefreshProvider(item.Id, reset: true);
                if (!ct.IsCancellationRequested) PluginDetails(item);
            });
            body.Children.Add(save);
        }
        catch (Exception ex) { if (!token.IsCancellationRequested) status.Text = Explain(ex); }
    }
    private async void LoginQr(PluginInfo plugin)
    {
        bool qq = plugin.Id == "qq";
        var output = Text(Tr("获取二维码…", "Requesting QR code…"));
        var image = new Image { Width = 204, Height = 204 };
        var body = Stack(12);
        body.Children.Add(image); body.Children.Add(output);
        body.Children.Add(Pair(Btn(Tr("返回", "Back"), () => PluginDetails(plugin)), Btn(Tr("刷新", "Refresh"), () => LoginQr(plugin))));
        var ct = ShowPanel(plugin.Name, ScrollBox(body), 410, 384);
        async Task<JsonElement> Invoke(string method, string? key = null)
        {
            var result = await Manager.Call(plugin.Id, "action", key == null ? [method] : [method, key], ct);
            if (!result.Flag("success")) throw new InvalidDataException("QR");
            return result;
        }
        try
        {
            var first = await Invoke(qq ? "qq-login-qr-start" : "netease-qr-key");
            string key = first.Str(qq ? "token" : "unikey");
            if (key.Length is 0 or > 4096) throw new InvalidDataException("QR token");
            var qr = qq ? first : await Invoke("netease-qr-create", key);
            string url = qr.Str("qrcode");
            if (url.Length > 2 * 1024 * 1024 || !(url.StartsWith("data:image/png;base64,", StringComparison.OrdinalIgnoreCase) ||
                url.StartsWith("data:image/jpeg;base64,", StringComparison.OrdinalIgnoreCase))) throw new InvalidDataException("QR image");
            var bitmap = new BitmapImage { DecodePixelWidth = 408 };
            using (var stream = new MemoryStream(Convert.FromBase64String(url[(url.IndexOf(',') + 1)..])).AsRandomAccessStream())
                await bitmap.SetSourceAsync(stream);
            ct.ThrowIfCancellationRequested();
            image.Source = bitmap;
            output.Text = Tr("请使用对应的手机应用扫码", "Scan with the provider's mobile app");
            for (int n = 0; n < 60; n++)
            {
                await Task.Delay(2000, ct);
                var poll = await Invoke(qq ? "qq-login-qr-poll" : "netease-qr-check", key);
                string state = qq ? poll.Str("status") : poll.GetProperty("code").GetInt32() switch
                { 800 => "expired", 801 => "waiting", 802 => "confirming", 803 => "done", _ => "error" };
                ct.ThrowIfCancellationRequested();
                if (state == "waiting") continue;
                if (state == "confirming") { output.Text = Tr("请在手机上确认", "Confirm on your phone"); continue; }
                if (state == "expired") break;
                if (state != "done" || poll.Str("cookie") is not { Length: > 0 } cookie) throw new InvalidDataException("QR result");
                string credential = poll.TryGetProperty("credential", out var details) ? details.ToString() : "";
                Manager.Credentials(plugin.Id, new() { { "cookie", cookie }, { "credential", credential } });
                RefreshProvider(plugin.Id, reset: true);
                PluginDetails(plugin); return;
            }
            output.Text = Tr("二维码已过期，请刷新。", "QR code expired. Refresh to continue.");
        }
        catch (Exception ex) { if (!ct.IsCancellationRequested) output.Text = Explain(ex); }
    }
}
