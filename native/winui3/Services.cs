// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using Microsoft.UI.Xaml.Controls;
using System.Diagnostics;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private TaskbarLyrics? taskbar;
    private void TaskbarSettings(StackPanel body)
    {
        var toggle = Switch(Pref.Taskbar, x => { Pref.Taskbar = x; UpdateTaskbar(); Save(); });
        AccentControl(toggle);
        toggle.IsEnabled = !preview && File.Exists(TaskbarLyrics.Host);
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
    private void UpdateTaskbar()
    {
        if (preview || !Pref.Taskbar)
        {
            taskbar?.Dispose(); taskbar = null;
            return;
        }
        void Failed()
        {
            taskbar?.Dispose(); taskbar = null; Pref.Taskbar = false;
            Notify(Tr("任务栏组件不可用或已在运行。", "Taskbar component unavailable or already running."));
        }
        if (taskbar != null) return;
        try
        {
            var hosts = Process.GetProcessesByName("LyricsAdapter.TaskbarHost");
            foreach (var host in hosts) host.Dispose();
            if (hosts.Length > 0) { Failed(); return; }
            taskbar = new(DispatcherQueue, lib, player, Failed);
        }
        catch (Exception ex) { Paths.Log("taskbar start", ex); Failed(); }
    }
    partial void InitializeServices()
    {
        player.OpenRemote = OpenRemote;
        player.RemoteLyrics = RemoteLyrics;
        UpdateTaskbar();
        if (!preview) DispatcherQueue.TryEnqueue(DiscoverPlaylists);
    }
    partial void ServiceTick(double now)
    {
        taskbar?.Tick(now);
    }
    partial void DisposeServices()
    {
        CancelShelfLoad();
        drive?.Retire();
        pluginManager?.Dispose();
        taskbar?.Dispose();
    }
}
