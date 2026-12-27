// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using System.Diagnostics;
using Windows.Foundation;
using Windows.Graphics;
using Windows.UI.ViewManagement;
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using LyricsAdapter.WinUI.Rendering;
using static LyricsAdapter.WinUI.Rendering.Paint;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow : Window
{
    private readonly Grid root = new() { IsTabStop = true, UseSystemFocusVisuals = false };
    private static bool Flag(string value) => Environment.GetCommandLineArgs().Skip(1).Contains(value, StringComparer.OrdinalIgnoreCase);
    private readonly bool preview = Paths.Preview;
    private bool startInFocus = Flag("--focus");
    private bool previewSwitcher = Flag("--preview") && Flag("--switcher");
    private readonly CanvasControl canvas = new();
    private readonly Grid layers = new() { IsHitTestVisible = false };
    private readonly RenderScheduler frames;
    private bool legacy;
    private bool loadingVisible;
    private readonly Canvas transport = new();
    private readonly Dictionary<string, Button> targets = [];
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly DispatcherQueueTimer timer;
    private readonly UISettings uiSettings = new();
    private readonly AccessibilitySettings access = new();
    private readonly CancellationTokenSource lifetime = new();
    private readonly Library lib;
    private readonly Store? store;
    private readonly Player player;
    private readonly nint hwnd;
    private Scene? scene;
    private bool closed, hidden, dragFiles;
    private bool firstDraw = true;
    private double savedAt, themeAt;
    private double sampledAt = double.NegativeInfinity;
    private double Now => clock.Elapsed.TotalSeconds;
    private Preferences Pref => lib.Options;
    private string Tr(string zh, string en) => Pref.English ? en : zh;
    private bool Focusing => scene?.Focus.Open == true;
    private Rendering.Layout Layout => new((float)canvas.ActualWidth, (float)canvas.ActualHeight, lib.View.Group.Length > 0);
    private string? warning;
    private readonly record struct Theme(bool Light, bool Wall, bool Focus, bool Language, bool Panel);
    private Theme? applied;

    public MainWindow()
    {
        Title = "LyricsAdapter";
        frames = new(DispatcherQueue, RenderLayers);
        legacy = preview && Flag("--legacy-render");
        if (Flag("--render-stats")) RenderStats.Enable();
        hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        try
        {
            if (preview)
            {
#if RENDER_BENCHMARK
                lib = RenderFixture();
#else
                lib = ElectronImport.Read(Paths.Electron, Paths.Roaming);
#endif
                Pref.Muted = true;
                Pref.Taskbar = false;
                if (Flag("--flow")) Pref.Flow = true;
                if (Flag("--wall")) Pref.List = false;
            }
            else
            {
                store = new Store(Paths.Root);
                lib = store.Load();
                RestoreConnections();
            }
        }
        catch (Exception ex)
        {
            Paths.Log("library initialization", ex);
            store?.Dispose(); store = null;
            lib = new Library();
            warning = "曲库读取失败，本次不会保存。请检查数据库或备份。";
        }
        player = new(lib, DispatcherQueue);
        player.Changed += () => { SyncTargets(); Request(RenderDirty.Transport | RenderDirty.Lyrics); };
        player.MetadataChanged += () => { Refresh(false); Request(RenderDirty.Artwork); };
        player.Error += Notify;
        root.Background = new SolidColorBrush(Rgb(21, 18, 29));
        root.Children.Add(canvas);
        root.Children.Add(layers);
        root.Children.Add(transport);
        root.Children.Add(shade);
        root.Children.Add(chrome);
        root.Loaded += (_, _) => FocusCanvas();
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) return;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!closed && root.XamlRoot is { } xaml && FocusManager.GetFocusedElement(xaml) == null)
                    FocusCanvas();
            });
        };
        Content = root;
        ConfigureTitleBar();
        AppWindow.SetIcon(Artwork.Icon);
        var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var scale = (float)GetDpiForWindow(hwnd) / 96;
        bool restore = !preview && !Flag("--portrait") && Pref.WindowWidth > 0 && Pref.WindowHeight > 0;
        int width = restore ? (int)Math.Min(Math.Max(345, Pref.WindowWidth) * scale, work.Width)
            : (int)Math.Min((Flag("--portrait") ? 446 : 1240) * scale, work.Width * .9);
        int height = restore ? (int)Math.Min(Math.Max(420, Pref.WindowHeight) * scale, work.Height)
            : (int)Math.Min(810 * scale, work.Height * .92);
        AppWindow.MoveAndResize(new RectInt32(work.X + (work.Width - width) / 2, work.Y + (work.Height - height) / 2, width, height));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(345 * scale);
            presenter.PreferredMinimumHeight = (int)(420 * scale);
            if (restore && Pref.Maximized) presenter.Maximize();
        }
        AppWindow.Changed += (_, e) =>
        {
            if (!preview && (e.DidSizeChange || e.DidPresenterChange) && AppWindow.Presenter is OverlappedPresenter state)
            {
                if (state.State != OverlappedPresenterState.Minimized)
                    Pref.Maximized = state.State == OverlappedPresenterState.Maximized;
                if (state.State == OverlappedPresenterState.Restored && windowTransition == null)
                {
                    var dpi = GetDpiForWindow(hwnd);
                    if (dpi > 0)
                    {
                        Pref.WindowWidth = (int)Math.Round(AppWindow.Size.Width * 96d / dpi);
                        Pref.WindowHeight = (int)Math.Round(AppWindow.Size.Height * 96d / dpi);
                    }
                }
            }
            bool wasHidden = hidden;
            hidden = AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
            if (hidden) StopWindowTransition();
            if (!wasHidden && hidden) { frames.Stop(); scene?.ReleaseLayers(); }
            if (wasHidden && !hidden && Focusing) scene?.ResetLyrics();
            if (!hidden && (wasHidden || e.DidSizeChange || e.DidPresenterChange)) Invalidate();
        };
        canvas.CreateResources += (sender, _) =>
        {
            frames.Stop();
            bool restoreFocus = Focusing;
            scene?.Dispose();
            scene = new Scene(sender.Device, lib, player, Invalidate);
            scene.Refresh();
            ResizePanel();
            UpdateAccessibility();
            if ((restoreFocus || startInFocus) && lib.Current != null)
            {
                startInFocus = false;
                scene.Focus.Set(true, Now, Pref.Glass, true);
                ActivateControls();
            }
            if (warning != null) Notify(warning);
            StyleWindow();
        };
        canvas.Draw += Render;
        CompositionTarget.SurfaceContentsLost += RestoreSurfaces;
        canvas.SizeChanged += (_, e) =>
        {
            if (Focusing && (e.PreviousSize.Width <= e.PreviousSize.Height) != (e.NewSize.Width <= e.NewSize.Height))
                ActivateControls();
            if (cycleShelf != null) Cycle(0);
            else ResizePanel();
            Invalidate();
        };
        InstallInput();
        Closed += Shutdown;
        timer = DispatcherQueue.CreateTimer();
        // Housekeeping and hidden-window polling are independent of animation.
        timer.Interval = TimeSpan.FromMilliseconds(65);
        timer.Tick += Tick;
        timer.Start();
        InitializeServices();
        InitializeUpdates();
        player.RefreshLyrics();
        RepairMetadata();
#if RENDER_BENCHMARK
        if (preview) RunFixture();
#endif
    }

    internal bool ShowExisting()
    {
        if (closed) return false;
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
            presenter.Restore();
        Activate();
        return store != null;
    }
    private void FocusCanvas()
    {
        if (!closed && !PanelOpen && root.IsLoaded) root.Focus(FocusState.Programmatic);
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(nint hwnd);
    private void UpdateAccessibility()
    {
        if (scene == null) return;
        bool reduced = !uiSettings.AnimationsEnabled;
        bool opaque = access.HighContrast || !uiSettings.AdvancedEffectsEnabled;
        if (scene.Reduced == reduced && scene.Opaque == opaque) return;
        scene.Reduced = reduced;
        scene.Opaque = opaque;
        Invalidate();
    }

    private double SamplePlayback()
    {
        player.Tick();
        return sampledAt = Now;
    }
    private void RestoreSurfaces(object? sender, object args)
    {
        // The device can survive while its retained textures lose content.
        // Recreate the visual tree as well as the CanvasControl fallback.
        frames.Stop();
        scene?.ReleaseLayers();
        if (!closed && !hidden) canvas.Invalidate();
    }
    private void Render(CanvasControl sender, CanvasDrawEventArgs e)
    {
        if (scene == null || closed) return;
        frames.Stop();
        scene.ReleaseLayers();
        RenderStats.Current?.Begin(Now, full: true);
        var time = SamplePlayback();
        if (PanelOpen && scene.PanelOpacity < 1) PlacePanel(time);
        scene.Draw(e.DrawingSession, Layout, time);
        if (dragFiles) e.DrawingSession.DrawRoundedRectangle(Layout.Screen.Inset(6), 20, 20, Blue, 4);
        SyncTargets();
        chrome.Opacity = 1 - scene.StartupOpacity;
        RenderStats.Current?.End();
        if (firstDraw && store != null)
        {
            firstDraw = false;
            Program.WindowReady(this);
        }
        if (hidden) return;
        if (CanCompose) frames.Request(RenderDirty.Content);
        else if (scene.NeedsFrame || player.Playing) canvas.Invalidate();
    }
    private bool CanCompose => !legacy && !dragFiles && scene != null && scene.CanCompose(Layout, Now, canvas.Dpi);
    private void RenderLayers(RenderDirty dirty)
    {
        if (closed || hidden || scene == null) return;
        if (!CanCompose) { canvas.Invalidate(); return; }
        RenderStats.Current?.Begin(Now, full: false);
        try
        {
            var time = SamplePlayback();
            if (PanelOpen && scene.PanelOpacity < 1) PlacePanel(time);
            scene.Compose(layers, canvas.Dpi, time, dirty);
            if ((dirty & RenderDirty.Content) != 0 || scene.TargetsChanged) SyncTargets();
            if (scene.NeedsFrame) frames.Request(RenderDirty.Animation);
            else frames.Schedule(scene.NextWake - Now);
        }
        catch (Exception ex)
        {
            RenderStats.Current?.Fallback(ex);
            Paths.Log("composition", ex);
            frames.Stop();
            scene.ReleaseLayers();
            if (canvas.Device.IsDeviceLost(ex.HResult)) canvas.Device.RaiseDeviceLost();
            else legacy = true;
            canvas.Invalidate();
        }
        finally { RenderStats.Current?.End(); }
    }
    private void Tick(DispatcherQueueTimer sender, object args)
    {
        if (closed) return;
        double now = Now;
        // Continuous word sweeps already sampled the playback session this frame.
        if (now - sampledAt > .03) now = SamplePlayback();
        RenderStats.Current?.Sample(now);
        if (now - themeAt > 1) { themeAt = now; UpdateAccessibility(); }
        if (now - savedAt > 7 && (player.Playing || lib.DirtyTracks)) Save();
        ServiceTick(now);
        if (scene == null || hidden) return;
        if (previewSwitcher && scene.Ready && scene.StartupOpacity == 0)
        {
            previewSwitcher = false;
            if (!PanelOpen && !Focusing) Cycle(1);
        }
        if (scene.VolumePopup && !scene.EditingVolume && !onSpeaker &&
            !scene.VolumeRect.Contains(scene.Pointer) && now > volumeUntil) { scene.HideVolume(); Request(RenderDirty.Transport); }
        if (scene.Due(now)) Request(RenderDirty.Animation);
        if (loadingVisible != player.ShowLoading)
        {
            loadingVisible = player.ShowLoading;
            Request(RenderDirty.Transport);
        }
        if (scene.CheckClock(sampledAt)) Request(RenderDirty.Clock);
    }
    private void Invalidate() => Request(RenderDirty.Content);
    private void Request(RenderDirty dirty)
    {
        if (closed || hidden) return;
        if (CanCompose) frames.Request(dirty);
        else canvas.Invalidate();
    }
    private void Save()
    {
        savedAt = Now;
        if (store == null) return;
        try { store.Save(lib); }
        catch (Exception ex)
        {
            Paths.Log("save", ex);
            Notify(Tr("无法保存曲库，请检查磁盘。", "Could not save library."));
        }
    }
    private void Shutdown(object sender, WindowEventArgs e)
    {
        closed = true;
        StopWindowTransition();
        CompositionTarget.SurfaceContentsLost -= RestoreSurfaces;
        frames.Dispose();
        timer.Stop(); lifetime.Cancel();
        player.Tick(); Save();
        DisposeServices();
        player.Dispose(); store?.Dispose();
        scene?.Dispose(); scene = null;
        RenderStats.Current?.Dispose();
        canvas.RemoveFromVisualTree();
        ApplyPendingUpdate();
    }
    private void Notify(string message)
    {
        if (scene == null) { warning = message; return; }
        scene.Status = message;
        scene.StatusUntil = Now + 3.8;
        Request(RenderDirty.Overlay);
    }
    private void Refresh(bool deselect = true)
    {
        scene?.Refresh(deselect);
        StyleWindow();
        Invalidate();
    }
    private void StyleWindow()
    {
        var theme = new Theme(Pref.Light, !Pref.List, Focusing, Pref.English, PanelOpen);
        if (theme == applied) return;
        applied = theme;
        bool light = Pref.Light && Pref.List && !Focusing;
        root.RequestedTheme = Pref.Light ? ElementTheme.Light : ElementTheme.Dark;
        UpdateCaption(light);
        FocusCanvas();
    }
    private void TransportFeedback(string id, bool? pressed)
    {
        if (closed || scene == null || !Focusing || !Layout.Portrait) return;
        scene.AnimateIcon(id, pressed, Now);
        Request(RenderDirty.Transport);
    }
    private void ActivateTransport(string id)
    {
        TransportFeedback(id, null);
        switch (id)
        {
            case "play": player.Toggle(); break;
            case "previous": player.Step(-1); break;
            case "next": player.Step(1); break;
            case "mute": player.ToggleMute(); break;
            case "mode": player.Mode(); break;
        }
    }
    private void SyncTargets()
    {
        if (scene == null || closed) return;
        // Visible glyphs live on the shared drawing surface. Real WinUI button
        // peers keep pointer, keyboard and narrator activation in sync.
        var current = scene.Buttons().ToArray();
        foreach (string id in targets.Keys)
            if (!current.Any(x => x.Key == id)) targets[id].Visibility = Visibility.Collapsed;
        foreach (var (id, r) in current)
        {
            if (!targets.TryGetValue(id, out var button))
            {
                button = new Button
                {
                    Padding = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new(14),
                    MinWidth = 0,
                    MinHeight = 0
                };
                button.Resources["ButtonBackgroundPointerOver"] = ClearBrush();
                button.Resources["ButtonBackgroundPressed"] = ClearBrush();
                button.PointerEntered += (_, _) =>
                {
                    if (id == "mute" && !Focusing) { onSpeaker = true; ShowVolume(); }
                    Hold(true);
                };
                button.PointerExited += (_, _) =>
                {
                    if (id == "mute") { onSpeaker = false; volumeUntil = Now + .5; }
                    Hold(false);
                };
                button.GotFocus += (_, _) => { if (button.FocusState == FocusState.Keyboard) Hold(true, keyboard: true); };
                button.LostFocus += (_, _) => Hold(false, keyboard: true);
                button.RegisterPropertyChangedCallback(Button.IsPressedProperty,
                    (_, _) => TransportFeedback(id, button.IsPressed));
                button.Click += (_, _) => { ActivateTransport(id); Wake(); };
                transport.Children.Add(button);
                targets[id] = button;
            }
            string name = id switch
            {
                "previous" => Tr("上一首", "Previous"),
                "next" => Tr("下一首", "Next"),
                "play" => player.Playing || player.Pending ? Tr("暂停", "Pause") : Tr("播放", "Play"),
                "mute" => Pref.Muted ? Tr("取消静音", "Unmute") : Tr("静音", "Mute"),
                _ => Tr("切换播放模式", "Change playback mode")
            };
            if (AutomationProperties.GetName(button) != name) AutomationProperties.SetName(button, name);
            if (button.Visibility != Visibility.Visible) button.Visibility = Visibility.Visible;
            if (Canvas.GetLeft(button) != r.X) Canvas.SetLeft(button, r.X);
            if (Canvas.GetTop(button) != r.Y) Canvas.SetTop(button, r.Y);
            if (button.Width != r.Width) button.Width = r.Width;
            if (button.Height != r.Height) button.Height = r.Height;
        }
    }

    private void ToggleFocus()
    {
        if (scene == null || lib.Current == null) return;
        ClosePanel();
        scene.HideVolume();
        scene.Focus.Set(!Focusing, Now, Pref.Glass, scene.Reduced);
        if (Focusing) scene.FinishSelection();
        ActivateControls();
        scene.ResetLyrics();
        StyleWindow(); Invalidate();
    }
    private void ActivateControls()
    {
        pointerHold = keyboardHold = false;
        if (scene != null) scene.ControlsUntil = Focusing && !Layout.Portrait ? Now + 1 : 0;
    }
    private void Wake()
    {
        if (scene != null && Focusing && !pointerHold && !keyboardHold) scene.ControlsUntil = Now + 1;
        Request(RenderDirty.Pointer);
    }
    private bool pointerHold, keyboardHold;
    private void Hold(bool state, bool keyboard = false)
    {
        if (scene == null || !Focusing || (keyboard ? keyboardHold : pointerHold) == state) return;
        if (keyboard) keyboardHold = state;
        else pointerHold = state;
        scene.ControlsUntil = pointerHold || keyboardHold ? double.MaxValue : Now + 1;
        Request(RenderDirty.Pointer);
    }
    private void ToggleLayout()
    {
        ClosePanel();
        if (Focusing) ToggleFocus();
        scene?.ToggleLayout(Now); StyleWindow(); Invalidate();
    }
    private void Browse(Shelf shelf)
    {
        ClosePanel();
        if (shelf.IsCatalogError) { RefreshShelf(shelf); return; }
        if (shelf.IsProvider && !lib.Collections.Contains(shelf)) return;
        if (lib.View != shelf) CancelShelfLoad();
        if (Focusing) ToggleFocus();
        lib.View = shelf;
        Refresh();
        if (shelf.ReadOnly && (!shelf.Loaded || shelf.Failed) && !shelf.Loading) shelfTask = LoadShelf(shelf);
    }
    private void Locate()
    {
        if (lib.Current == null) return;
        if (!CurrentAccount(lib.Current)) return;
        if (lib.Active.IsProvider && !lib.Collections.Contains(lib.Active))
        {
            Notify(Tr("当前歌单已不可用", "This playlist is no longer available."));
            return;
        }
        lib.RestorePlayingShelf();
        Browse(lib.Active);
        if (scene?.Visible.All(t => t.Id != lib.Current.Id) == true)
        {
            lib.View.Search = lib.View.Group = lib.View.Category = "";
            Refresh();
        }
        if (scene == null) return;
        int index = scene.Visible.ToList().FindIndex(t => t.Id == lib.Current.Id);
        if (index >= 0) scene.Locate(index);
        else Notify(Tr("当前歌曲已不在列表中", "This track is no longer in the list."));
    }
    partial void InitializeServices();
    partial void ServiceTick(double now);
    partial void DisposeServices();
}
