// SPDX-License-Identifier: GPL-3.0-only
using System.Globalization;
using System.Text.Json;
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private void PluginChange(Action action)
    {
        try { action(); Settings(3); }
        catch (Exception ex) { Paths.Log("plugin change", ex); Notify(Explain(ex)); }
    }
    partial void Plugins(StackPanel body, CancellationToken token)
    {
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
        body.Children.Add(runtime);
        var status = Text("", 12, 400, .8);
        var actions = Stack(7, Orientation.Horizontal);
        var local = Btn(Tr("打开插件包", "Open package"), () => { });
        var catalog = Btn(Tr("官方目录", "Catalog"), () => { });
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
            var items = await PluginManager.Catalog(ct);
            if (!ct.IsCancellationRequested) PluginCatalog(items);
        });
        actions.Children.Add(local); actions.Children.Add(catalog);
        body.Children.Add(ScrollBox(actions, true));
        body.Children.Add(status);
        body.Children.Add(Row(Tr("在线音质", "Online quality"), Quality()));
        try
        {
            var installed = Manager.Installed;
            body.Children.Add(Text(Tr("已安装", "Installed"), 15, 650));
            if (installed.Length == 0) body.Children.Add(Text(Tr("尚未安装。可以导入下方的本机插件。", "No plugins installed. Import an existing package below."), 13, 400, .66));
            foreach (var item in installed)
            {
                var controls = Stack(7, Orientation.Horizontal);
                controls.Children.Add(Btn(Tr("管理", "Manage"), () => PluginDetails(item)));
                var toggle = Switch(item.Enabled, on => PluginChange(() => Manager.SetEnabled(item.Id, on)));
                toggle.IsEnabled = !preview;
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(toggle, item.Name);
                controls.Children.Add(toggle);
                body.Children.Add(Row(item.Name, controls, item.Id + "  ·  " + item.Version));
            }
            var folder = Path.Combine(Paths.Electron, "plugin");
            var found = PluginManager.Discover(folder).ToArray();
            if (found.Length > 0)
            {
                body.Children.Add(Text(Tr("从 Electron 导入", "Import from Electron"), 15, 650));
                body.Children.Add(Text(Tr("仅复制你选中的插件，不会导入登录凭据。", "Only selected plugins are copied. Sign-in details stay in Electron."), 12, 400, .7));
                foreach (var item in found)
                {
                    var examine = Btn(Tr("查看", "Review"), () => { });
                    examine.Click += (_, _) => WithStatus(examine, status, token, async ct =>
                    {
                        var info = await Task.Run(() => PluginManager.Local(item.Directory, ct), ct);
                        if (!ct.IsCancellationRequested) PreviewPlugin(info);
                    });
                    body.Children.Add(Row(item.Id, examine, item.Version));
                }
            }
        }
        catch (Exception ex) { Paths.Log("plugin listing", ex); status.Text = Explain(ex); }
    }
    private void PluginCatalog(CatalogItem[] items)
    {
        var body = Stack();
        var status = Text("", 13); body.Children.Add(status);
        var ct = ShowPanel(Tr("官方插件", "Official catalog"), ScrollBox(body), 452, 566, Btn(Tr("返回", "Back"), () => Settings(3)));
        foreach (var item in items)
        {
            var button = Btn(Tr("查看", "Review"), () => { });
            button.IsEnabled = item.Version != null;
            button.Click += (_, _) => WithStatus(button, status, ct, async stop =>
            {
                var package = await PluginManager.Official(item.Id, stop);
                if (!stop.IsCancellationRequested) PreviewPlugin(package);
            });
            body.Children.Add(Row(item.Name, button, item.Version + "  " + item.Description));
        }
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
        var trust = Btn(Tr("信任并安装", "Trust and install"), () => PluginChange(() => Manager.Install(package)), true);
        trust.IsEnabled = !preview;
        body.Children.Add(Pair(Btn(Tr("取消", "Cancel"), () => Settings(3)), trust));
        ShowPanel(info.Name, ScrollBox(body), 446, 560);
    }
    private void PluginDetails(PluginInfo plugin)
    {
        var body = Stack(11);
        var status = Text("", 13);
        var token = ShowPanel(plugin.Name, ScrollBox(body), 470, 540, Btn(Tr("返回", "Back"), () => Settings(3)));
        body.Children.Add(Text(plugin.Id + "  ·  " + plugin.Version, 13, 500, .7));
        if (preview) { body.Children.Add(Text(Tr("预览模式", "Read-only preview"))); return; }
        if (plugin.Enabled)
        {
            if (plugin.Music)
            {
                body.Children.Add(Btn(Tr("在线搜索", "Search online"), () => { Pref.Provider = plugin.Id; Online(""); }, true));
                bool signed = Manager.HasSecret(plugin.Id, "cookie");
                var cookie = SecretField("Cookie", signed ? Tr("已保存", "Saved") : Tr("手动登录", "Manual sign-in"));
                var save = Btn(Tr("验证并保存", "Verify and save"), () => { });
                save.Click += (_, _) => WithStatus(save, status, token, async ct =>
                {
                    string raw = cookie.Password.Trim();
                    if (raw.Length == 0 || raw.Any(char.IsControl)) throw new InvalidDataException();
                    var result = await Manager.Call(plugin.Id, "validateCookie", [raw], ct);
                    ct.ThrowIfCancellationRequested();
                    if (!result.Flag("valid")) { status.Text = Tr("验证失败", "Verification failed"); return; }
                    Manager.Credentials(plugin.Id, new() { { "cookie", raw }, { "credential", "" } });
                    cookie.Password = ""; status.Text = Tr("登录信息已保存", "Saved");
                    PluginDetails(plugin);
                });
                body.Children.Add(cookie);
                var login = Stack(6, Orientation.Horizontal);
                login.Children.Add(save);
                if (plugin.Id is "qq" or "netease")
                    login.Children.Add(Btn(Tr("扫码登录", "Sign in by QR"), () => LoginQr(plugin)));
                if (signed) login.Children.Add(Btn(Tr("退出登录", "Sign out"), () => PluginChange(() =>
                    Manager.Credentials(plugin.Id, new() { { "cookie", "" }, { "credential", "" } }))));
                body.Children.Add(ScrollBox(login, true));
            }
            if (plugin.Platform && plugin.Manifest.GetProperty("contributes").TryGetProperty("configuration", out var fields))
                body.Children.Add(Btn(Tr("插件配置", "Configuration"), () => ConfigurePlugin(plugin, fields)));
            var verify = Btn(Tr("加载插件", "Load plugin"), () => { });
            verify.Click += (_, _) => WithStatus(verify, status, token, async ct =>
            {
                await Manager.Call(plugin.Id, "load", [], ct);
                if (!ct.IsCancellationRequested) status.Text = Tr("插件加载成功", "Plugin loaded");
            });
            body.Children.Add(verify);
        }
        body.Children.Add(status);
        body.Children.Add(Btn(Tr("清除插件缓存", "Clear cache"), () => PluginChange(() => Manager.ClearCache(plugin.Id))));
        body.Children.Add(Btn(Tr("卸载插件…", "Uninstall…"), () =>
        {
            var confirm = Stack(18);
            confirm.Children.Add(Text(Tr("将删除 Windows 客户端内的插件、设置和登录信息，保留 Electron 版本。",
                "Removes the plugin, settings and sign-in data from this client. The Electron copy is preserved.")));
            confirm.Children.Add(Pair(Btn(Tr("取消", "Cancel"), () => PluginDetails(plugin)),
                Btn(Tr("确认卸载", "Uninstall"), () => PluginChange(() => Manager.Uninstall(plugin.Id)), true)));
            ShowPanel(plugin.Name, ScrollBox(confirm), 230, 474);
        }));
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
                PluginDetails(plugin); return;
            }
            output.Text = Tr("二维码已过期，请刷新。", "QR code expired. Refresh to continue.");
        }
        catch (Exception ex) { if (!ct.IsCancellationRequested) output.Text = Explain(ex); }
    }
}
