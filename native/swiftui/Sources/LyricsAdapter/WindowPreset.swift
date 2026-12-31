// SPDX-License-Identifier: GPL-3.0-only
import AppKit

enum WindowPreset {
    case landscape, portrait

    static let willResize = Notification.Name("LyricsAdapter.windowPresetWillResize")

    static func toggled(from size: CGSize) -> Self {
        size.width <= size.height ? .landscape : .portrait
    }

    // Match Electron's work-area clamp and preserve the same integer center
    // pixel when alternating between even and odd window widths.
    func frame(from current: CGRect, in area: CGRect) -> CGRect {
        let width = min(area.width, self == .landscape ? 1200 : 385)
        let height = min(area.height, 800)
        let x = current.minX + floor(current.width / 2) - floor(width / 2)
        let y = current.minY + floor(current.height / 2) - floor(height / 2)
        return CGRect(x: min(max(x, area.minX), area.maxX - width),
                      y: min(max(y, area.minY), area.maxY - height),
                      width: width, height: height)
    }

    @MainActor private static weak var exitingWindow: NSWindow?
    @MainActor private static var pending: Self?

    @MainActor static func apply(_ requested: Self? = nil) {
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }) else { return }
        let target: Self
        if let requested { target = requested }
        else if window === exitingWindow, let pending { target = pending == .portrait ? .landscape : .portrait }
        else { target = toggled(from: window.frame.size) }
        if window.styleMask.contains(.fullScreen) || window === exitingWindow {
            pending = target
            guard window !== exitingWindow else { return }
            exitingWindow = window
            window.toggleFullScreen(nil)
            return
        }
        target.resize(window)
    }

    @MainActor static func didExitFullScreen(_ window: NSWindow) {
        guard window === exitingWindow else { return }
        exitingWindow = nil
        let target = pending
        pending = nil
        target?.resize(window)
    }

    @MainActor private func resize(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        guard let screen = window.screen ?? NSScreen.main else { return }
        let target = frame(from: window.frame, in: screen.visibleFrame)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate, target.width != window.frame.width {
            NotificationCenter.default.post(name: Self.willResize, object: target.size)
        }
        window.setFrame(target, display: true, animate: animate)
    }
}
