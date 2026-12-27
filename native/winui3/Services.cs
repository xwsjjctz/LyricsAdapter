// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using Microsoft.UI.Xaml.Controls;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private TaskbarLyrics? taskbar;
    private double retryAt, startedAt;
    private int retryDelay;
    private void TaskbarSettings(StackPanel body)
    {
        var available = !preview && File.Exists(TaskbarLyrics.Host);
        var toggle = Switch(available && Pref.Taskbar, x =>
        {
            Pref.Taskbar = x;
            retryAt = retryDelay = 0;
            ServiceTick(Now);
            Save();
        });
        AccentControl(toggle);
        toggle.IsEnabled = available;
        string hint = toggle.IsEnabled ?
            Tr("拖动歌词可调整位置。", "Drag the lyrics to reposition them.") :
            Tr("这个构建不包含任务栏组件。", "Taskbar component unavailable in this build.");
        body.Children.Add(FormRow(Tr("Windows 任务栏歌词", "Taskbar lyrics"), toggle, hint));
        if (Pref.TaskbarPosition != null)
            body.Children.Add(FormRow(Tr("歌词位置", "Lyrics position"), SheetButton(Tr("自动", "Auto"), () =>
            {
                Pref.TaskbarPosition = null; Pref.TaskbarPlacement = "auto"; Settings(Section.Labs);
            })));
    }
    private void TaskbarFailed()
    {
        taskbar?.Dispose(); taskbar = null;
        if (closed || !Pref.Taskbar) return;
        // Explorer restarts and another player holding the host are transient.
        retryDelay = Math.Clamp(retryDelay * 2, 1, 30);
        retryAt = Now + retryDelay;
        if (retryDelay == 1)
            Notify(Tr("任务栏歌词暂时不可用，将自动重试。", "Taskbar lyrics unavailable. Retrying automatically."));
    }
    partial void InitializeServices()
    {
        player.OpenRemote = OpenRemote;
        player.RemoteLyrics = RemoteLyrics;
        if (!preview) DispatcherQueue.TryEnqueue(DiscoverPlaylists);
    }
    partial void ServiceTick(double now)
    {
        if (preview || !Pref.Taskbar)
        {
            taskbar?.Dispose(); taskbar = null;
            return;
        }
        if (taskbar == null)
        {
            if (now < retryAt || lib.Current == null) return;
            if (!File.Exists(TaskbarLyrics.Host)) { retryAt = now + 30; return; }
            try
            {
                if (TaskbarLyrics.InUse()) { TaskbarFailed(); return; }
                startedAt = now;
                taskbar = new(DispatcherQueue, lib, player, TaskbarFailed);
            }
            catch (Exception ex) { Paths.Log("taskbar start", ex); TaskbarFailed(); }
            return;
        }
        if (!taskbar.Ready)
        {
            if (now - startedAt >= 5) TaskbarFailed();
            return;
        }
        // Retain backoff across hosts that exit immediately after the handshake.
        if (now - startedAt >= 10) retryDelay = 0;
        taskbar.Tick(now);
    }
    partial void DisposeServices()
    {
        CancelShelfLoad();
        drive?.Retire();
        pluginManager?.Dispose();
        taskbar?.Dispose();
    }
}
