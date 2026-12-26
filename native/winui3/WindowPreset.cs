// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Windowing;
using Windows.Graphics;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private bool? pendingPortrait;

    private void ToggleWindowOrientation()
    {
        var size = AppWindow.Size;
        RequestWindowPreset(!(pendingPortrait ?? (size.Width <= size.Height)));
    }

    private void RequestWindowPreset(bool portrait)
    {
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
        AppWindow.MoveAndResize(new RectInt32(x, y, width, height));
        Activate();
    }
}
