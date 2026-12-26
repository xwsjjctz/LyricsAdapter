// SPDX-License-Identifier: GPL-3.0-only
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using LyricsAdapter.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Velopack;
using Velopack.Logging;
using Velopack.Sources;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private const string Repository = "xwsjjctz/LyricsAdapter";
    private const string PackageId = "LyricsAdapter.Desktop";
    private const string Releases = "https://github.com/" + Repository + "/releases";
    private static readonly string AppVersion = typeof(App).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion.Split('+')[0];
    private static readonly bool IncludePreviewReleases = AppVersion.StartsWith("0.", StringComparison.Ordinal) || AppVersion.Contains('-');

    // The GitHub release also contains Electron and macOS builds. Only the
    // native Windows channel can supply packages to the updater.
    private sealed class WindowsFeed() : GithubSource("https://github.com/" + Repository, null, IncludePreviewReleases)
    {
        public override async Task<VelopackAssetFeed> GetReleaseFeed(IVelopackLogger logger, string? appId,
            string channel, Guid? stagingId = null, VelopackAsset? latestLocalRelease = null)
        {
            var feed = await base.GetReleaseFeed(logger, appId, channel, stagingId, latestLocalRelease).ConfigureAwait(false);
            return new VelopackAssetFeed
            {
                Assets = feed.Assets.Where(a => a.PackageId == PackageId && a.Version != null &&
                    (IncludePreviewReleases || !a.Version.IsPrerelease && a.Version.Major > 0) &&
                    a.SHA256 is { Length: 64 } && a.Size > 0 && a.FileName == Path.GetFileName(a.FileName) &&
                    a.FileName.StartsWith(PackageId + "-", StringComparison.OrdinalIgnoreCase) &&
                    a.FileName.EndsWith(".nupkg", StringComparison.OrdinalIgnoreCase)).ToArray()
            };
        }
    }

    private UpdateManager? updater;
    private UpdateInfo? availableUpdate;
    private VelopackAsset? readyUpdate;
    private bool checking, downloading, restartRequested, updateFailed;
    private int downloadPercent;
    private Action? renderUpdate;
    private Uri? portablePage;
    private string? portableVersion;
    private string? releaseNotes;

    private void InitializeUpdates()
    {
        if (preview || store == null) return;
        try
        {
            var manager = new UpdateManager(new WindowsFeed(), new UpdateOptions { ExplicitChannel = "win" });
            if (!manager.IsInstalled || manager.IsPortable || manager.AppId != PackageId) return;
            updater = manager;
            readyUpdate = manager.UpdatePendingRestart;
            _ = CheckPeriodically(lifetime.Token);
        }
        catch (Exception ex) { Paths.Log("initialize updater", ex); }
    }

    private async Task CheckPeriodically(CancellationToken stop)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(20), stop);
            while (!stop.IsCancellationRequested && readyUpdate == null)
            {
                if (Pref.CheckAutomatically) await FindUpdate(true);
                await Task.Delay(TimeSpan.FromHours(6), stop);
            }
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
    }

    private async Task FindUpdate(bool automatic)
    {
        if (preview || closed || checking || downloading || readyUpdate != null) return;
        checking = true;
        updateFailed = false;
        availableUpdate = null;
        portablePage = null;
        portableVersion = releaseNotes = null;
        renderUpdate?.Invoke();
        try
        {
            if (updater == null) await CheckPortable(lifetime.Token);
            else
            {
                availableUpdate = await updater.CheckForUpdatesAsync().WaitAsync(lifetime.Token);
                releaseNotes = availableUpdate?.TargetFullRelease.NotesMarkdown;
            }
        }
        catch (OperationCanceledException) when (closed) { }
        catch (Exception ex)
        {
            Paths.Log("check for updates", ex);
            updateFailed = true;
        }
        finally
        {
            checking = false;
            if (!closed) renderUpdate?.Invoke();
        }
        if (closed || !automatic || !Pref.CheckAutomatically || availableUpdate == null) return;
        if (Pref.DownloadAutomatically) await DownloadUpdate();
        else Notify(Tr("有新版本，可在设置中下载", "Update available in Settings"));
    }

    // Portable copies have no Update.exe. Offer a release page only when
    // a newer native Windows binary has finished uploading.
    private async Task CheckPortable(CancellationToken stop)
    {
        using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 4_194_304 };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("LyricsAdapter/" + AppVersion);
        using var doc = JsonDocument.Parse(await client.GetStringAsync(
            $"https://api.github.com/repos/{Repository}/releases?per_page=30", stop));
        var best = SemanticVersion.Parse(AppVersion);
        foreach (var entry in doc.RootElement.EnumerateArray())
        {
            var tag = entry.Str("tag_name");
            var value = tag.StartsWith('v') ? tag[1..] : tag;
            if (entry.Flag("draft") || value.Length is 0 or > 128 ||
                !SemanticVersion.TryParse(value, out var v) || v <= best ||
                !IncludePreviewReleases && (entry.Flag("prerelease") || v.IsPrerelease || v.Major == 0)) continue;
            if (!entry.Field("assets").Each().Any(a => a.Str("state") == "uploaded" && a.Str("name") is
                "LyricsAdapter-win-x64.zip" or "LyricsAdapter-win-x64.7z" or "LyricsAdapter-win-x64-Setup.exe" or
                "LyricsAdapter-win-x64-system.zip" or "LyricsAdapter-win-x64-system.7z")) continue;
            best = v;
            portableVersion = value;
            portablePage = new Uri(Releases + "/tag/" + Uri.EscapeDataString(tag) + "#assets");
            releaseNotes = entry.Str("body");
        }
    }

    private async Task DownloadUpdate()
    {
        if (updater == null || closed || downloading || checking || availableUpdate == null || readyUpdate != null) return;
        downloading = true;
        updateFailed = false;
        downloadPercent = 0;
        renderUpdate?.Invoke();
        try
        {
            var update = availableUpdate;
            await updater.DownloadUpdatesAsync(update, percent => DispatcherQueue.TryEnqueue(() =>
            {
                if (closed || !downloading || update != availableUpdate) return;
                downloadPercent = Math.Clamp(percent, 0, 100);
                renderUpdate?.Invoke();
            }), lifetime.Token);
            readyUpdate = update.TargetFullRelease;
            if (!closed) Notify(Tr("更新已就绪，退出时安装", "Update ready. It will install on exit."));
        }
        catch (OperationCanceledException) when (closed) { }
        catch (Exception ex)
        {
            Paths.Log("download update", ex);
            updateFailed = true;
        }
        finally
        {
            downloading = false;
            if (!closed) renderUpdate?.Invoke();
        }
    }

    private void ApplyPendingUpdate()
    {
        if (updater == null || readyUpdate == null) return;
        // Shutdown has already saved the session and disposed the player and
        // taskbar host. The updater waits for this process to finish.
        try { updater.WaitExitThenApplyUpdates(readyUpdate, silent: !restartRequested, restart: restartRequested); }
        catch (Exception ex) { Paths.Log("apply update on exit", ex); }
    }

    private void CheckUpdates()
    {
        var body = Stack(14);
        body.Children.Add(Text($"LyricsAdapter v{AppVersion}", 21, 650));
        var status = Text("", 14);
        body.Children.Add(status);
        var progress = new ProgressBar { Minimum = 0, Maximum = 100 };
        AutomationProperties.SetName(progress, Tr("更新进度", "Update progress"));
        body.Children.Add(progress);
        var actions = Stack(8);
        body.Children.Add(actions);
        var notes = Text("", 13, 400, .74);
        notes.IsTextSelectionEnabled = true;
        body.Children.Add(notes);
        var token = ShowPanel(Tr("软件更新", "Software update"), ScrollBox(body), preview ? 170 : 238, 480);

        void Render()
        {
            if (token.IsCancellationRequested) return;
            var version = readyUpdate?.Version.ToString() ?? availableUpdate?.TargetFullRelease.Version.ToString() ?? portableVersion;
            string detail = releaseNotes?.Trim() ?? "";
            if (notes.Text != detail) notes.Text = detail;
            double height = preview ? 170 : detail.Length > 0 ? 404 : 238;
            if (panelH != height) { panelH = height; ResizePanel(); Invalidate(); }
            progress.Visibility = checking || downloading ? Visibility.Visible : Visibility.Collapsed;
            progress.IsIndeterminate = checking;
            progress.Value = downloadPercent;
            actions.Children.Clear();
            if (preview) status.Text = Tr("预览模式下不联网检查或安装更新。", "Update checks and installation are disabled in preview mode.");
            else if (checking) status.Text = Tr("正在检查更新…", "Checking for updates…");
            else if (downloading) status.Text = Tr($"正在下载 v{version} · {downloadPercent}%", $"Downloading v{version} · {downloadPercent}%");
            else if (readyUpdate != null)
            {
                status.Text = Tr($"v{version} 已就绪，将在退出后安装。", $"v{version} is ready and will install on exit.");
                actions.Children.Add(SheetButton(Tr("立即重启并安装", "Restart and install"), () =>
                {
                    restartRequested = true;
                    Close();
                }, true));
                actions.Children.Add(SheetButton(Tr("稍后安装", "Later"), ClosePanel));
            }
            else if (availableUpdate != null)
            {
                status.Text = updateFailed ? Tr("下载失败，请重试。", "Download failed. Try again.") :
                    Tr($"发现新版本 v{version}", $"Version {version} is available");
                actions.Children.Add(SheetButton(Tr("下载更新", "Download update"), () => _ = DownloadUpdate(), true));
            }
            else if (portablePage is { } page)
            {
                status.Text = Tr($"发现新版本 v{version}，便携版请手动升级。", $"Version {version} is available. Update portable copies manually.");
                actions.Children.Add(SheetButton(Tr("查看发布页", "Open release page"), async () =>
                {
                    try { await Launcher.LaunchUriAsync(page); }
                    catch (Exception ex) { Paths.Log("open release", ex); }
                }, true));
            }
            else
            {
                status.Text = updateFailed ? Tr("检查失败，请检查网络后重试。", "Check your connection and try again.") :
                    Tr("未找到更高版本。", "No newer version found.");
                if (updater == null) status.Text += Tr(" 便携版需要手动升级。", " Portable builds update manually.");
                actions.Children.Add(SheetButton(Tr("再次检查", "Check again"), () => _ = FindUpdate(false)));
            }
        }
        renderUpdate = Render;
        token.Register(() => renderUpdate = null);
        if (preview || downloading || checking || readyUpdate != null || availableUpdate != null) Render();
        else _ = FindUpdate(false);
    }
}
