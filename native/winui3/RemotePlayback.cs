// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Streams;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private Func<string, string, MediaRequest> Connection(Song song)
    {
        if (song.Remote?.Connection is not { } key || !connections.TryGetValue(key, out var resolve))
            throw new UnauthorizedAccessException();
        return resolve;
    }
    private Task<MediaRequest> Resolve(Song song, CancellationToken ct, string? quality = null)
    {
        if (preview) throw new UnauthorizedAccessException();
        if (song.Source == Origin.Online) return Providers.Resolve(song, quality ?? Pref.Quality, ct);
        return Task.FromResult(Connection(song)(song.Remote!.Key, song.FilePath));
    }
    private async Task<(IRandomAccessStream Stream, string Mime, Task<M4AMetadata?>? Metadata)> OpenRemote(Song song, CancellationToken ct)
    {
        var request = await Resolve(song, ct);
        var (data, mime) = await MediaStream.Open(request, ct).ConfigureAwait(false);
        try
        {
            ct.ThrowIfCancellationRequested();
            var metadata = mime == "audio/mp4" ? MediaStream.Inspect(data, song.Duration, ct) : null;
            return (data.AsRandomAccessStream(), mime, metadata);
        }
        catch { data.Dispose(); throw; }
    }
    private Task<Captions> RemoteLyrics(Song song, CancellationToken ct)
    {
        if (preview) return Task.FromResult(Captions.Empty);
        if (song.Source == Origin.Online) return Providers.CaptionsFor(song, ct);
        if (!Pref.AutoMatchLyrics) return Task.FromResult(Captions.Empty);
        return CloudFiles.Sidecar(song, key => Connection(song)(key, song.FilePath), ct);
    }
    private void AddDownloadOptions(MenuFlyout menu, Song song)
    {
        foreach (var quality in new[] { "128", "320", "flac", "m4a" })
        {
            string label = quality is "flac" or "m4a" ? quality.ToUpperInvariant() : quality + " kbps";
            Item(menu, Tr("下载 ", "Download ") + label, () => DownloadTrack(song, quality), Symbols.Download);
        }
    }
    partial void DownloadMenu(MenuFlyout menu, Song song)
    {
        if (song.Source == Origin.Online) AddDownloadOptions(menu, song);
        else Item(menu, Tr("保存音频副本…", "Save audio copy…"), () => DownloadTrack(song), Symbols.Download);
        Item(menu, Tr("选择歌词文件…", "Choose lyrics…"), () => PickLyrics(song), Symbols.Lyrics);
    }
    private async void DownloadTrack(Song song, string? quality = null)
    {
        if (preview || !CurrentAccount(song)) return;
        try
        {
            var folder = Pref.DownloadDirectory;
            if (!Path.IsPathFullyQualified(folder) || !Directory.Exists(folder))
            {
                folder = await PickFolder();
                if (folder == null || closed || !CurrentAccount(song)) return;
            }
            var bar = new ProgressBar { IsIndeterminate = true };
            var body = Stack(14);
            body.Children.Add(Text(song.Title, 16, 600)); body.Children.Add(bar);
            body.Children.Add(Btn(Tr("取消", "Cancel"), ClosePanel));
            var ct = ShowPanel(Tr("保存音频副本", "Save audio copy"), body, 218, 480);
            var media = await Resolve(song, ct, quality);
            var ext = media.Mime.ToLowerInvariant() switch
            {
                "audio/flac" or "audio/x-flac" => ".flac",
                "audio/aac" => ".aac",
                "audio/mp4" or "audio/x-m4a" or "audio/m4a" => ".m4a",
                "audio/wav" or "audio/x-wav" => ".wav",
                "audio/ogg" => ".ogg",
                "audio/aiff" => ".aiff",
                "audio/x-ms-wma" => ".wma",
                _ => ".mp3"
            };
            var baseName = string.Join(" - ", new[] { song.Artist, song.Title }.Where(s => s.Length > 0));
            foreach (var c in Path.GetInvalidFileNameChars()) baseName = baseName.Replace(c, '_');
            baseName = baseName[..Math.Min(baseName.Length, 140)].Trim(' ', '.');
            if (baseName.Length == 0) baseName = "Track";
            var path = Path.Combine(folder, baseName + ext);
            for (int i = 2; File.Exists(path) && i < 1000; i++) path = Path.Combine(folder, baseName + " (" + i + ")" + ext);
            var progress = new Progress<double>(fraction => { if (!ct.IsCancellationRequested) { bar.IsIndeterminate = false; bar.Value = fraction * 100; } });
            await RemoteHttp.Download(media, path, progress, ct);
            if (ct.IsCancellationRequested) return;
            ClosePanel();
            if (Metadata.CanImport(path)) ImportPaths([path]);
            else Notify(Tr("副本已保存", "Audio copy saved"));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { Paths.Log("download", ex); if (!closed) { ClosePanel(); Notify(Explain(ex)); } }
    }
}
