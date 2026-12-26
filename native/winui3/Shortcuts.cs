// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private sealed record Shortcut(string Id, string Zh, string En, string Default, bool Repeat = false);
    private static readonly Shortcut[] Commands = [
        new("playPause","播放 / 暂停","Play / pause","Space"),
        new("skipBackward","上一首","Previous track","Ctrl+Left"),
        new("skipForward","下一首","Next track","Ctrl+Right"),
        new("seekBackward5s","后退 5 秒","Back 5 seconds","Left",true),
        new("seekForward5s","前进 5 秒","Forward 5 seconds","Right",true),
        new("seekBackward30s","后退 30 秒","Back 30 seconds","Alt+Left",true),
        new("seekForward30s","前进 30 秒","Forward 30 seconds","Alt+Right",true),
        new("volumeUp","音量 +1%","Volume +1%","Up",true),
        new("volumeDown","音量 −1%","Volume −1%","Down",true),
        new("volumeUp10","音量 +10%","Volume +10%","Alt+Up",true),
        new("volumeDown10","音量 −10%","Volume −10%","Alt+Down",true),
        new("toggleMute","静音","Mute","M"),
        new("togglePlaybackMode","播放模式","Playback mode","Tab"),
        new("toggleFocusMode","专注模式","Focus mode","Ctrl+Enter"),
        new("toggleCommandPalette","命令面板","Command palette","Ctrl+K"),
        new("focusSearch","搜索曲库","Search library","Ctrl+F"),
        new("importMusic","导入文件","Import files","Ctrl+I"),
        new("importFolder","导入文件夹","Import folder","Ctrl+Shift+I"),
        new("gotoSettings","设置","Settings","Ctrl+,"),
        new("cyclePlaylists","切换曲库","Cycle libraries","Ctrl+Grave"),
        new("layout","切换布局","Change layout","Ctrl+L"),
        new("locate","定位当前歌曲","Locate track","Ctrl+O")
    ];
    private string? recording;
    private TextBlock? shortcutHelp;
    private VirtualKey cycleRelease;
    private string Binding(Shortcut c) => Pref.Bindings.GetValueOrDefault(c.Id, c.Default);
    private string DisplayBinding(string id) => Binding(Commands.First(c => c.Id == id)).Replace("Grave", "\u0060");
    private static string Chord(VirtualKey key)
    {
        var name = key switch
        {
            (VirtualKey)188 => ",",
            (VirtualKey)190 => ".",
            (VirtualKey)192 => "Grave",
            (VirtualKey)189 => "-",
            (VirtualKey)187 => "=",
            (VirtualKey)191 => "/",
            VirtualKey.Control or VirtualKey.LeftControl or VirtualKey.RightControl or
            VirtualKey.Menu or VirtualKey.LeftMenu or VirtualKey.RightMenu or
            VirtualKey.Shift or VirtualKey.LeftShift or VirtualKey.RightShift or
            VirtualKey.LeftWindows or VirtualKey.RightWindows or VirtualKey.None => "",
            _ => key.ToString()
        };
        if (name.Length == 0 || Down(VirtualKey.LeftWindows) || Down(VirtualKey.RightWindows)) return "";
        return (Down(VirtualKey.Control) ? "Ctrl+" : "") + (Down(VirtualKey.Menu) ? "Alt+" : "") +
            (Down(VirtualKey.Shift) ? "Shift+" : "") + name;
    }
    partial void Shortcuts(StackPanel body)
    {
        shortcutHelp = Text(Tr("单击按键后输入新组合，Esc 取消。切换曲库时加 Shift 可反向选择。",
            "Select a key and press a new combination. Esc cancels. Shift cycles in reverse."), 12, 400, .8);
        body.Children.Add(Pair(shortcutHelp, Btn(Tr("恢复默认", "Defaults"), () => { Pref.Bindings.Clear(); Settings(4); })));
        foreach (var c in Commands)
        {
            var button = Btn(DisplayBinding(c.Id), () => { });
            button.MinWidth = 96;
            button.Click += (_, _) =>
            {
                recording = c.Id;
                shortcutHelp.Text = Tr("正在修改 ", "Recording ") + Tr(c.Zh, c.En);
                foreach (var item in body.Children.OfType<Grid>().Skip(1))
                    if (item.Children[^1] is Button b && b.Tag is string id) b.Content = DisplayBinding(id);
                button.Content = "…";
            };
            button.Tag = c.Id;
            body.Children.Add(Row(Tr(c.Zh, c.En), button));
        }
    }
    private void RecordShortcut(string id, string key)
    {
        if (key.Length == 0) return;
        var next = Commands.First(c => c.Id == id);
        var other = Commands.FirstOrDefault(c => c != next && (Binding(c) == key ||
            c.Id == "cyclePlaylists" && Binding(c) == key.Replace("Shift+", "") ||
            id == "cyclePlaylists" && Binding(c).Replace("Shift+", "") == key));
        if (other != null || key is "Alt+F4" or "Alt+Tab" or "Alt+Space" or "Ctrl+Escape" or "Home" or "End" ||
            id == "cyclePlaylists" && (!key.StartsWith("Ctrl+") || key.Contains("Shift+")))
        {
            if (shortcutHelp != null) shortcutHelp.Text = other != null ? Tr("快捷键已用于 ", "Already used for ") + Tr(other.Zh, other.En) :
                Tr("此组合不可用。切换曲库需要 Ctrl，请换一个组合。", "Choose another shortcut. Cycling requires Ctrl without Shift.");
            return;
        }
        if (key == next.Default) Pref.Bindings.Remove(id); else Pref.Bindings[id] = key;
        Settings(4); Save();
    }
    private void KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Handled) return;
        if (e.Key == VirtualKey.Escape)
        {
            if (recording != null) Settings(4);
            else if (PanelOpen) ClosePanel();
            else if (Focusing) ToggleFocus();
            else if (scene?.Selection.Count > 0) scene.Selection.Clear();
            else if (lib.View.Search.Length + lib.View.Category.Length > 0) { lib.View.Search = lib.View.Category = ""; Refresh(); }
            e.Handled = true; Invalidate(); return;
        }
        if (PanelOpen && recording == null && cycleShelf == null) return;
        string key = Chord(e.Key);
        if (key.Length == 0) return;
        if (recording != null)
        {
            e.Handled = true;
            if (!e.KeyStatus.WasKeyDown) RecordShortcut(recording, key);
            return;
        }
        var cmd = Commands.FirstOrDefault(c => Binding(c) == key ||
            c.Id == "cyclePlaylists" && Binding(c) == key.Replace("Shift+", ""));
        if (cmd?.Id == "cyclePlaylists")
        {
            cycleRelease = VirtualKey.Control;
            Cycle(Down(VirtualKey.Shift) ? -1 : 1);
            e.Handled = true;
            return;
        }
        if (PanelOpen) return;
        if (cmd == null)
        {
            if (key == "Home") scene?.Scroll(-double.MaxValue);
            else if (key == "End") scene?.Scroll(double.MaxValue);
            else return;
            e.Handled = true; Invalidate(); return;
        }
        e.Handled = true;
        if (!cmd.Repeat && e.KeyStatus.WasKeyDown) return;
        switch (cmd.Id)
        {
            case "playPause": player.Toggle(); break;
            case "skipBackward": player.Step(-1); break;
            case "skipForward": player.Step(1); break;
            case "seekBackward5s": player.Seek(player.Position - 5); break;
            case "seekForward5s": player.Seek(player.Position + 5); break;
            case "seekBackward30s": player.Seek(player.Position - 30); break;
            case "seekForward30s": player.Seek(player.Position + 30); break;
            case "volumeUp": player.SetVolume(Pref.Volume + .01); break;
            case "volumeDown": player.SetVolume(Pref.Volume - .01); break;
            case "volumeUp10": player.SetVolume(Pref.Volume + .1); break;
            case "volumeDown10": player.SetVolume(Pref.Volume - .1); break;
            case "toggleMute": player.ToggleMute(); break;
            case "togglePlaybackMode": player.Mode(); break;
            case "toggleFocusMode": ToggleFocus(); break;
            case "importMusic": Import(false); break;
            case "importFolder": Import(true); break;
            case "toggleCommandPalette": Palette(false); break;
            case "focusSearch": Palette(true); break;
            case "layout": ToggleLayout(); break;
            case "locate": Locate(); break;
            case "gotoSettings": Settings(); break;
        }
        Wake();
    }
    private void KeyUp(object sender, KeyRoutedEventArgs e)
    {
        if (cycleShelf != null && (e.Key == cycleRelease || e.Key is VirtualKey.LeftControl or VirtualKey.RightControl))
            Browse(cycleShelf);
    }
}
