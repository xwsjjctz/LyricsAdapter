// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import QuartzCore

enum WindowPreset {
    case landscape, portrait

    static let willResize = Notification.Name("LyricsAdapter.windowPresetWillResize")
    static let didResize = Notification.Name("LyricsAdapter.windowPresetDidResize")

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

    static func interpolatedFrame(from: CGRect, to: CGRect, progress: Double) -> CGRect {
        if progress <= 0 { return from }
        if progress >= 1 { return to }
        let t = progress * progress * (3 - 2 * progress)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * t).rounded() }
        let w = mix(from.width, to.width), h = mix(from.height, to.height)
        return CGRect(x: mix(floor(from.midX), floor(to.midX)) - floor(w / 2),
                      y: mix(floor(from.midY), floor(to.midY)) - floor(h / 2),
                      width: w, height: h)
    }

    @MainActor private static var animation: ResizeAnimation?
    @MainActor private static weak var exitingWindow: NSWindow?
    @MainActor private static var pending: Self?

    @MainActor static func apply(_ requested: Self? = nil) {
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }) else { return }
        let target: Self
        if let requested { target = requested }
        else if window === exitingWindow, let pending { target = pending == .portrait ? .landscape : .portrait }
        else if let animation, animation.window === window { target = animation.preset == .portrait ? .landscape : .portrait }
        else { target = toggled(from: window.frame.size) }
        if window.styleMask.contains(.fullScreen) || window === exitingWindow {
            animation?.stop()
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
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              window.frame != target else {
            Self.animation?.stop()
            window.setFrame(target, display: true)
            return
        }
        // A reversal replaces the clock but keeps the same two wall layouts.
        Self.animation?.stop(replacing: true)
        let animation = ResizeAnimation(window: window, preset: self, target: target)
        Self.animation = animation
        NotificationCenter.default.post(name: Self.willResize, object: target.size)
        animation.start(on: screen)
    }

    // Drive the real window once per refresh, leaving SwiftUI time to commit
    // the destination layout before the first change in size.
    @MainActor private final class ResizeAnimation: NSObject {
        weak var window: NSWindow?
        let preset: WindowPreset
        private let from, to: CGRect
        private var link: CADisplayLink?
        private var began: CFTimeInterval?

        init(window: NSWindow, preset: WindowPreset, target: CGRect) {
            self.window = window
            self.preset = preset
            from = window.frame
            to = target
        }

        func start(on screen: NSScreen) {
            let displayLink = screen.displayLink(target: self, selector: #selector(tick))
            let hz = Float(screen.maximumFramesPerSecond)
            if hz > 0 {
                displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, hz),
                                                                       maximum: hz, preferred: hz)
            }
            link = displayLink
            displayLink.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let window, window.isVisible, !window.isMiniaturized, !window.inLiveResize,
                  !window.styleMask.contains(.fullScreen) else { stop(); return }
            let start = began ?? link.targetTimestamp
            began = start
            let elapsed = link.targetTimestamp - start
            let frame = WindowPreset.interpolatedFrame(from: from, to: to, progress: elapsed / 0.5)
            if frame == to || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                window.setFrame(to, display: false)
                stop()
            } else if window.frame != frame {
                window.setFrame(frame, display: false)
            }
        }

        func stop(replacing: Bool = false) {
            link?.invalidate()
            link = nil
            guard WindowPreset.animation === self else { return }
            WindowPreset.animation = nil
            if !replacing { NotificationCenter.default.post(name: WindowPreset.didResize, object: nil) }
        }
    }
}
