// SPDX-License-Identifier: GPL-3.0-only
// Port of focusModeScale.ts, useFocusCoverTransition.ts and focusBackdropAlpha.ts.
// Coordinates are AppKit points, time is monotonic seconds. See NOTICES.md.
import Foundation

struct FocusLayout: Equatable {
    let size: CGSize
    var portrait: Bool { size.width <= size.height }
    var scale: CGFloat {
        if portrait { return 1 }
        return (min(1.35, max(1, min(size.width / 1200, size.height / 800))) * 1000).rounded() / 1000
    }
    var narrow: Bool { size.width < 1080 }
    var bar: CGRect {
        let width = min(720, size.width - 40)
        return CGRect(x: (size.width - width) / 2, y: size.height - 86, width: width, height: 72)
    }
    var source: CGRect { CGRect(x: bar.minX + 14, y: bar.midY - 22.5, width: 44, height: 44) }
    var edge: CGFloat {
        if portrait { return 88 }
        if narrow { return min(340, max(140, max(size.width * 0.27, size.width * 0.75 - 470))) }
        return 340 * scale
    }
    var titleSize: CGFloat { portrait ? 20 : narrow ? 24 : 30 * scale }
    var artistSize: CGFloat { portrait ? 14 : narrow ? 16 : 18 * scale }
    var gap: CGFloat { narrow ? 20 : 28 * scale }
    // Extend the scroll surface behind the controls without moving the
    // current line or the adjacent cover and metadata.
    private var contentHeight: CGFloat { max(0, size.height - 144 * scale) }
    var lyricAnchor: CGFloat {
        portrait ? 0.1 : 0.46 * contentHeight / max(1, lyricFrame.height)
    }
    var lyricFade: (top: CGFloat, bottom: CGFloat) {
        let limit = max(0, lyricFrame.height / 4)
        return (min(portrait ? 24 : 72, limit), min(portrait ? 36 : 72, limit))
    }
    // Keep the scroll viewport and its anchor fixed as controls fade in and out.
    var lyricFooterOverlap: CGFloat {
        guard portrait else { return 0 }
        return max(0, lyricFrame.maxY - max(lyricFrame.minY, footer.minY))
    }
    var footer: CGRect {
        let width = min(480, size.width - 40)
        return CGRect(x: (size.width - width) / 2, y: size.height - 234, width: width, height: 210)
    }
    private var contentWidth: CGFloat { min(size.width, 1280 * scale) }
    private var columnGap: CGFloat { narrow ? min(48, max(20, 0.04 * size.width)) : 64 * scale }
    private var left: CGFloat { (size.width - contentWidth) / 2 + 24 * scale }
    private var firstColumn: CGFloat { (contentWidth - 48 * scale - columnGap) * (narrow ? 0.44 : 0.47) }
    var lyricFrame: CGRect {
        if portrait { return CGRect(x: 20, y: 156, width: size.width - 40, height: size.height - 156) }
        return CGRect(x: left + firstColumn + columnGap, y: 48 * scale,
                      width: contentWidth - 48 * scale - firstColumn - columnGap,
                      height: size.height - 48 * scale)
    }
    func cover(metadataHeight: CGFloat, hasLyrics: Bool) -> CGRect {
        if portrait { return CGRect(x: 20, y: 56, width: 88, height: 88) }
        let center = hasLyrics ? left + firstColumn / 2 : size.width / 2
        return CGRect(x: center - edge / 2, y: lyricFrame.minY + contentHeight / 2 - (edge + gap + metadataHeight) / 2,
                      width: edge, height: edge)
    }
}

/// Presentation time only. Never reschedule this from a playback tick.
struct FocusControlsIdle {
    enum Hold { case hover, drag, focus }
    private var holds = Set<Hold>()
    private var active = false
    private(set) var visible = false
    private(set) var deadline: Double?

    mutating func activate(_ enabled: Bool, portrait: Bool, at now: Double) {
        holds.removeAll()
        active = enabled
        visible = enabled && !portrait
        deadline = visible ? now + FocusMotion.idle : nil
    }

    mutating func activity(at now: Double) {
        guard active else { return }
        visible = true
        deadline = holds.isEmpty ? now + FocusMotion.idle : nil
    }

    mutating func hold(_ reason: Hold, _ protect: Bool, at now: Double) {
        guard active else { return }
        if protect { holds.insert(reason) }
        else if holds.remove(reason) == nil { return }
        activity(at: now)
    }

    mutating func expire(at now: Double) {
        guard let deadline, deadline <= now else { return }
        self.deadline = nil
        visible = false
    }
}

struct FocusMotion {
    static let expansion = 0.45
    static let drawer = 0.6
    static let reveal = 0.7
    static let idle = 1.0
    static let follow = 3.0
    private(set) var entering = false
    private(set) var glass = true
    private var start = 0.0
    private var from = 0.0
    private var alphaStart = 0.0
    private(set) var finish = 0.0

    mutating func set(_ visible: Bool, now: Double, expand: Bool, immediate: Bool) {
        let current = fraction(now)
        let previous = drawerAlpha(now)
        glass = expand
        entering = visible
        from = immediate ? (visible ? 1 : 0) : current
        start = now
        let remaining = visible ? 1 - from : from
        finish = now + remaining * (glass ? Self.expansion : Self.drawer)
        guard !glass, !immediate else { alphaStart = now - Self.reveal; return }
        if visible {
            var low = 0.0, high = 1.0
            for _ in 0..<24 {
                let mid = (low + high) * 0.5
                if Self.revealFactor(mid) < previous { low = mid } else { high = mid }
            }
            alphaStart = now - low * Self.reveal
            finish = max(finish, alphaStart + Self.reveal)
        } else {
            alphaStart = now - (1 - pow(previous, 1 / 2.4)) * Self.drawer
        }
    }

    func fraction(_ now: Double) -> Double {
        let delta = max(0, now - start) / (glass ? Self.expansion : Self.drawer)
        return min(1, max(0, from + (entering ? delta : -delta)))
    }

    static func revealFactor(_ phase: Double) -> Double {
        let t = pow(min(1, max(0, phase)), 1.65)
        return t * t * (3 - 2 * t)
    }

    func drawerAlpha(_ now: Double) -> Double {
        if glass { return fraction(now) }
        let elapsed = max(0, now - alphaStart)
        return entering ? Self.revealFactor(elapsed / Self.reveal) : pow(max(0, 1 - elapsed / Self.drawer), 2.4)
    }
}

/// A single timeline drives all layers, including on reversal. Only the
/// background is clipped; the cover and labels have their own flight paths.
struct FocusFrame {
    static let glassHandoff: CGFloat = 0.90

    let layout: FocusLayout
    let progress: CGFloat
    let glass: Bool
    let factor: CGFloat
    var handoff: CGFloat { Self.glassHandoff }

    init(layout: FocusLayout, motion: FocusMotion, now: Double, displayScale: CGFloat) {
        self.layout = layout
        progress = motion.fraction(now)
        glass = motion.glass
        factor = motion.drawerAlpha(now)
        _ = displayScale
    }

    func fade(_ begin: CGFloat, _ end: CGFloat) -> CGFloat { min(1, max(0, (progress - begin) / (end - begin))) }
    var travel: CGFloat { glass ? Self.curve(progress, 0.45, 0, 0.32, 1) : 1 }
    var drawerY: CGFloat { glass ? 0 : layout.size.height * (1 - Self.curve(progress, 0.4, 0, 0.2, 1)) }
    var backdropOpacity: CGFloat {
        glass ? pow(fade(0.14, handoff), 2.2) : 0.5 + 0.5 * factor
    }
    var glassTintMix: CGFloat {
        glass ? Self.curve(fade(0, handoff), 0.30, 0, 0.45, 1) : 1
    }
    var glassRadius: CGFloat {
        glass ? 22 * (1 - Self.curve(fade(0.30, 1), 0.55, 0, 0.35, 1)) : 0
    }
    var glassVisible: Bool { glass && progress < handoff + 0.04 }
    var glassOpacity: CGFloat { glass ? 1 - fade(handoff, handoff + 0.04) : 0 }
    var glassChromeOpacity: CGFloat {
        glass ? 1 - Self.curve(fade(0.25, handoff), 0.4, 0, 0.6, 1) : 0
    }
    var lyricOpacity: CGFloat { glass ? fade(layout.portrait ? 0.68 : 0.58, 0.92) : progress }
    var controlsOpacity: CGFloat { glass ? fade(layout.portrait ? 0.48 : 0.56, 0.92) : progress }
    var aperture: CGFloat {
        glass ? Self.curve(progress, 0.28, 0, 0.42, 1) : 1
    }

    func rect(from a: CGRect, to b: CGRect, at t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }

    /// Invert cubic-bezier x before sampling y (a keyframe fraction isn't the curve parameter).
    static func curve(_ x: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGFloat {
        guard x > 0, x < 1 else { return x }
        func cubic(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let u = 1 - t
            return 3 * u * t * (u * a + t * b) + t * t * t
        }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<16 {
            let mid = (lo + hi) * 0.5
            if cubic(mid, x1, x2) < x { lo = mid } else { hi = mid }
        }
        return cubic((lo + hi) * 0.5, y1, y2)
    }
}
