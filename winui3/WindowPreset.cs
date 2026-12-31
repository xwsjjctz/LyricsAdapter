// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using static LyricsAdapter.WinUI.Rendering.Geometry;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private bool? pendingPortrait;
    private sealed record WindowTransition(RectInt32 From, RectInt32 To, bool Portrait, double Start);
    private WindowTransition? windowTransition;

    private void ToggleWindowOrientation()
    {
        var size = AppWindow.Size;
        RequestWindowPreset(!(pendingPortrait ?? windowTransition?.Portrait ?? (size.Width <= size.Height)));
    }

    private void RequestWindowPreset(bool portrait)
    {
        if (AppWindow.Presenter is not OverlappedPresenter { State: OverlappedPresenterState.Restored })
            StopWindowTransition();
        pendingPortrait = portrait;
        if (AppWindow.Presenter is not OverlappedPresenter)
            AppWindow.SetPresenter(AppWindowPresenterKind.Default);
        if (AppWindow.Presenter is OverlappedPresenter { State: not OverlappedPresenterState.Restored } presenter)
            presenter.Restore();
        // Restore may complete asynchronously. AppWindow.Changed retries once
        // the normal frame is available, using the latest requested preset.
        ApplyWindowPreset();
    }

    private void ApplyWindowPreset()
    {
        if (closed || pendingPortrait is not bool portrait ||
            AppWindow.Presenter is not OverlappedPresenter { State: OverlappedPresenterState.Restored } presenter) return;
        pendingPortrait = null;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        var scale = GetDpiForWindow(hwnd) / 96d;
        int Pixels(int dips) => (int)Math.Round(dips * scale, MidpointRounding.AwayFromZero);
        int width = Math.Min(area.Width, Pixels(portrait ? 385 : 1200));
        int height = Math.Min(area.Height, Pixels(800));
        presenter.PreferredMinimumWidth = Math.Min(area.Width, Pixels(345));
        presenter.PreferredMinimumHeight = Math.Min(area.Height, Pixels(420));
        var position = AppWindow.Position;
        var size = AppWindow.Size;
        // Preserve an integer center when alternating between odd/even widths.
        int x = Math.Clamp(position.X + size.Width / 2 - width / 2, area.X, area.X + area.Width - width);
        int y = Math.Clamp(position.Y + size.Height / 2 - height / 2, area.Y, area.Y + area.Height - height);
        var target = new RectInt32(x, y, width, height);
        var current = new RectInt32(position.X, position.Y, size.Width, size.Height);
        if (current.Equals(target) || !uiSettings.AnimationsEnabled)
        {
            StopWindowTransition();
            AppWindow.MoveAndResize(target);
        }
        else
        {
            // Retarget a running preset without discarding its two wall layouts.
            bool starting = windowTransition == null;
            windowTransition = new(current, target, portrait, Now);
            scene?.SetResizeExtent((float)(Math.Max(current.Width, width) / scale),
                (float)(Math.Max(current.Height, height) / scale));
            var client = AppWindow.ClientSize;
            scene?.PrepareWallResize((float)((client.Width + width - size.Width) / scale),
                (float)((client.Height + height - size.Height) / scale));
            if (starting) CompositionTarget.Rendering += ResizeWindowFrame;
        }
        Activate();
    }

    private void ResizeWindowFrame(object? sender, object args)
    {
        if (windowTransition is not { } transition) return;
        if (closed || AppWindow.Presenter is not OverlappedPresenter { State: OverlappedPresenterState.Restored })
        {
            StopWindowTransition();
            return;
        }
        var (from, to, _, start) = transition;
        float progress = Phase((Now - start) / .5);
        float t = progress * progress * (3 - 2 * progress);
        int Between(int a, int b) => a + (int)Math.Round((b - a) * t);
        int width = Between(from.Width, to.Width), height = Between(from.Height, to.Height);
        var frame = new RectInt32(
            Between(from.X + from.Width / 2, to.X + to.Width / 2) - width / 2,
            Between(from.Y + from.Height / 2, to.Y + to.Height / 2) - height / 2, width, height);
        if (frame.Equals(to) || scene?.Reduced == true)
        {
            StopWindowTransition();
            AppWindow.MoveAndResize(to);
            Invalidate();
            return;
        }
        var size = AppWindow.Size;
        if (frame.Width != size.Width || frame.Height != size.Height)
            AppWindow.MoveAndResize(frame);
    }

    private void StopWindowTransition()
    {
        if (windowTransition == null) return;
        CompositionTarget.Rendering -= ResizeWindowFrame;
        windowTransition = null;
        scene?.SetResizeExtent(0, 0);
    }
}
