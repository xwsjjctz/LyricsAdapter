// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private sealed record Shortcut(string Id, string Zh, string En, string Default, bool Repeat = false);
    private static readonly Shortcut[] Commands = [
        new("importMusic", "导入音乐…", "Import Music…", "Ctrl+I"),
        new("playPause", "播放/暂停", "Play/Pause", "Space"),
        new("skipForward", "下一首", "Next Track", "Ctrl+Right"),
        new("skipBackward", "上一首", "Previous Track", "Ctrl+Left"),
        new("seekForward5s", "快进5秒", "Seek Forward 5s", "Right", true),
        new("seekBackward5s", "快退5秒", "Seek Backward 5s", "Left", true),
        new("seekForward30s", "快进30秒", "Seek Forward 30s", "Alt+Right", true),
        new("seekBackward30s", "快退30秒", "Seek Backward 30s", "Alt+Left", true),
        new("volumeUp", "音量增加", "Volume Up", "Up", true),
        new("volumeDown", "音量减少", "Volume Down", "Down", true),
        new("volumeUp10", "音量增加10%", "Volume Up 10%", "Alt+Up", true),
        new("volumeDown10", "音量减少10%", "Volume Down 10%", "Alt+Down", true),
        new("toggleMute", "静音切换", "Toggle Mute", "M"),
        new("togglePlaybackMode", "切换播放顺序", "Toggle Playback Mode", "Tab"),
        new("toggleFocusMode", "进入/退出专注模式", "Enter/Exit Focus Mode", "Ctrl+Enter"),
        new("toggleWindowOrientation", "切换横竖屏", "Switch window orientation", "Ctrl+Shift+O"),
        new("toggleCommandPalette", "命令面板", "Command palette", "Ctrl+K"),
        new("cyclePlaylists", "切换歌单", "Switch playlists", "Ctrl+Grave"),
        new("focusSearch", "聚焦搜索框", "Focus Search", "Ctrl+F"),
        new("gotoSettings", "转到设置", "Go to Settings", "Ctrl+,"),
        new("importFolder", "导入文件夹", "Import folder", "Ctrl+Shift+I"),
        new("layout", "切换曲库视图", "Switch library view", "Ctrl+L"),
        new("locate", "定位当前歌曲", "Locate track", "Ctrl+O")
    ];
    private Action<string>? recording;
    private VirtualKey cycleRelease;
    private string Binding(Shortcut c) => Pref.Bindings.GetValueOrDefault(c.Id, c.Default);
    private string DisplayBinding(string id) => DisplayChord(Binding(Commands.First(c => c.Id == id)));
    private static string DisplayChord(string key) => key.Replace("Grave", "\u0060")
        .Replace("Ctrl+", "Cmd/Ctrl+").Replace("Alt+", "Option/Alt+");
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
    private Shortcut? FindConflict(Shortcut next, string key) => key.Length == 0 ? null :
        Commands.FirstOrDefault(c => c != next && (Binding(c) == key ||
            c.Id == "cyclePlaylists" && Binding(c) == key.Replace("Shift+", "") ||
            next.Id == "cyclePlaylists" && Binding(c).Replace("Shift+", "") == key));

    partial void Shortcuts(StackPanel body)
    {
        var refresh = new List<Action>();
        Shortcut? editing = null;
        void Finish()
        {
            recording = null;
            editing = null;
            foreach (var update in refresh) update();
        }
        endRecording = Finish;
        var resetAll = SheetButton(Tr("重置所有", "Reset All"), async () =>
        {
            Finish();
            bool confirmed = await ConfirmSetting(Tr("重置所有快捷键？", "Reset all shortcuts?"),
                Tr("这将把所有快捷键恢复为默认设置。此操作无法撤销。", "All shortcuts will be restored to their defaults. This cannot be undone."),
                Tr("重置所有", "Reset All"));
            if (!confirmed || !body.IsLoaded) return;
            Pref.Bindings.Clear();
            Finish();
            Save();
        });
        resetAll.Margin = new(4, 0, 4, 0);
        resetAll.HorizontalAlignment = HorizontalAlignment.Right;
        body.Children.Add(resetAll);
        var list = Stack(0);
        foreach (var c in Commands)
        {
            string label = Tr(c.Zh, c.En);
            string pending = "";
            var error = StatusLine();
            var replace = SheetButton(Tr("替换", "Replace"), primary: true);
            var warning = Pair(error, replace);
            warning.Padding = new(12, 8, 12, 8);
            warning.BorderThickness = new(0, 0, 0, 1);
            warning.BorderBrush = Tone(.08);
            var key = SheetButton("");
            key.Height = 24;
            key.MinWidth = 50;
            key.Padding = new(8, 0, 8, 0);
            key.FontSize = 12;
            key.FontFamily = new FontFamily("Consolas");
            key.FontWeight = Paint.Weight(600);
            var reset = IconButton(Tr("重置", "Reset") + " " + label, Symbols.Reset, iconOnly: true);
            replace.Click += (_, _) =>
            {
                if (editing == c && pending.Length > 0) Apply(pending);
            };
            key.Click += (_, _) => Begin();
            reset.Click += (_, _) => { Begin(); Record(c.Default); };
            reset.Height = reset.Width = 24;
            var buttons = Stack(6, Orientation.Horizontal);
            buttons.Children.Add(key);
            buttons.Children.Add(reset);
            var row = Pair(Text(label, 12, 400, .8), buttons);
            row.BorderBrush = Tone(.08);
            row.BorderThickness = new(0, 0, 0, 1);
            row.Padding = new(12, 6, 12, 6);
            list.Children.Add(row);
            list.Children.Add(warning);

            void Apply(string chord)
            {
                if (FindConflict(c, chord) is { } owner) Pref.Bindings[owner.Id] = "";
                if (chord == c.Default) Pref.Bindings.Remove(c.Id);
                else Pref.Bindings[c.Id] = chord;
                Finish();
                key.Focus(FocusState.Programmatic);
                Save();
            }
            void Record(string chord)
            {
                if (chord is "Delete" or "Back") chord = "";
                var owner = FindConflict(c, chord);
                bool invalid = chord is "Alt+F4" or "Alt+Tab" or "Alt+Space" or "Ctrl+Escape" or "Home" or "End" ||
                    c.Id == "cyclePlaylists" && chord.Contains("Shift+");
                if (!invalid && (owner == null || pending == chord)) { Apply(chord); return; }

                pending = invalid ? "" : chord;
                replace.Visibility = invalid ? Visibility.Collapsed : Visibility.Visible;
                warning.Visibility = Visibility.Visible;
                string name = owner == null ? "" : Tr(owner.Zh, owner.En);
                error.Text = invalid ? Tr("此组合不可用，Shift 用于反向切换歌单。", "Choose another shortcut. Shift reverses playlist switching.") :
                    Tr($"{DisplayChord(chord)} 已被「{name}」使用。", $"{DisplayChord(chord)} is already used by “{name}”.");
                warning.StartBringIntoView();
            }
            void Begin()
            {
                Finish();
                editing = c;
                recording = Record;
                key.Width = 80;
                key.Content = Tr("按键盘...", "Press key...");
                key.Background = new SolidColorBrush(Accent.Color) { Opacity = .13 };
                key.Foreground = key.BorderBrush = Accent;
                key.BorderThickness = new(1);
                reset.Visibility = Visibility.Collapsed;
                key.Focus(FocusState.Programmatic);
            }
            void OnBlur(object sender, RoutedEventArgs args)
            {
                if (editing != c) return;
                DispatcherQueue.TryEnqueue(() =>
                {
                    if (!key.IsLoaded || editing != c) return;
                    var focused = FocusManager.GetFocusedElement(root.XamlRoot);
                    if (!ReferenceEquals(focused, key) && !ReferenceEquals(focused, replace)) Finish();
                });
            }
            replace.LostFocus += OnBlur;
            key.LostFocus += OnBlur;
            refresh.Add(() =>
            {
                pending = "";
                warning.Visibility = Visibility.Collapsed;
                string chord = Binding(c);
                bool custom = chord != c.Default;
                reset.Visibility = custom ? Visibility.Visible : Visibility.Collapsed;
                reset.Content = Symbols.Icon(chord.Length == 0 ? Symbols.Backspace : Symbols.Reset, 14);
                key.Content = chord.Length == 0 ? "-" : DisplayChord(chord);
                key.Width = double.NaN;
                key.Background = Tone(.06);
                key.BorderThickness = new(0);
                key.Foreground = custom ? Accent : Tone(.78);
                AutomationProperties.SetName(key, label + " " + key.Content);
            });
        }
        body.Children.Add(Card(list, new(0)));
        Finish();
    }
    private void KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Handled) return;
        // PreviewKeyDown tunnels past the sheet before ComboBox, MenuFlyout or
        // ContentDialog can dismiss themselves. Give the topmost popup first use.
        if (root.XamlRoot is { } host && VisualTreeHelper.GetOpenPopupsForXamlRoot(host).Count > 0) return;
        if (panelKey != null && recording == null)
        {
            var action = panelKey(e);
            if (action != false) { e.Handled = action == true; return; }
        }
        if (e.Key == VirtualKey.Escape)
        {
            if (recording != null) endRecording?.Invoke();
            else if (PanelOpen) ClosePanel();
            else if (Focusing) ToggleFocus();
            else if (scene?.Selecting == true) scene.FinishSelection();
            else if (lib.View.Search.Length + lib.View.Category.Length > 0) { lib.View.Search = lib.View.Category = ""; Refresh(); }
            e.Handled = true; Invalidate(); return;
        }
        if (PanelOpen && recording == null && cycleShelf == null)
        {
            if (!e.KeyStatus.WasKeyDown && sheet != Rendering.SheetKind.Default && Down(VirtualKey.Control))
            {
                var binding = Chord(e.Key);
                if (binding.Length == 0) return;
                var command = Commands.FirstOrDefault(c => Binding(c) == binding)?.Id;
                if (command == "toggleCommandPalette")
                {
                    if (sheet == Rendering.SheetKind.Palette) ClosePanel();
                    else Palette(false);
                    e.Handled = true;
                }
                else if (command == "gotoSettings")
                {
                    if (sheet == Rendering.SheetKind.Settings) ClosePanel();
                    else Settings();
                    e.Handled = true;
                }
            }
            return;
        }
        string key = Chord(e.Key);
        if (key.Length == 0) return;
        if (recording != null)
        {
            e.Handled = true;
            if (!e.KeyStatus.WasKeyDown) recording(key);
            return;
        }
        var cmd = Commands.FirstOrDefault(c => Binding(c) == key ||
            c.Id == "cyclePlaylists" && Binding(c) == key.Replace("Shift+", ""));
        bool cycling = cmd?.Id == "cyclePlaylists";
        if (cycling || cycleShelf != null)
        {
            e.Handled = true;
            if (cycling && e.KeyStatus.WasKeyDown) return;
            if (cycleShelf == null)
                cycleRelease = Down(VirtualKey.Control) ? VirtualKey.Control :
                    Down(VirtualKey.Menu) ? VirtualKey.Menu : VirtualKey.None;
            if (cycling || e.Key == VirtualKey.Tab) Cycle(Down(VirtualKey.Shift) ? -1 : 1);
            else if (e.Key is VirtualKey.Left or VirtualKey.Up) Cycle(-1);
            else if (e.Key is VirtualKey.Right or VirtualKey.Down) Cycle(1);
            else if (e.Key == VirtualKey.Enter) CommitCycle();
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
            case "playPause": ActivateTransport("play"); break;
            case "skipBackward": ActivateTransport("previous"); break;
            case "skipForward": ActivateTransport("next"); break;
            case "seekBackward5s": player.Seek(player.Position - 5); break;
            case "seekForward5s": player.Seek(player.Position + 5); break;
            case "seekBackward30s": player.Seek(player.Position - 30); break;
            case "seekForward30s": player.Seek(player.Position + 30); break;
            case "volumeUp": player.SetVolume(Pref.Volume + .01); break;
            case "volumeDown": player.SetVolume(Pref.Volume - .01); break;
            case "volumeUp10": player.SetVolume(Pref.Volume + .1); break;
            case "volumeDown10": player.SetVolume(Pref.Volume - .1); break;
            case "toggleMute": ActivateTransport("mute"); break;
            case "togglePlaybackMode": ActivateTransport("mode"); break;
            case "toggleFocusMode": ToggleFocus(); return;
            case "toggleWindowOrientation": ToggleWindowOrientation(); break;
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
        if (cycleShelf == null || cycleRelease == VirtualKey.None) return;
        VirtualKey key = e.Key switch
        {
            VirtualKey.LeftControl or VirtualKey.RightControl => VirtualKey.Control,
            VirtualKey.LeftMenu or VirtualKey.RightMenu => VirtualKey.Menu,
            _ => e.Key
        };
        if (key == cycleRelease && !Down(cycleRelease)) CommitCycle();
    }
}
