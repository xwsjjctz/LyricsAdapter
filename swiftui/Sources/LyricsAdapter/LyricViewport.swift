// SPDX-License-Identifier: GPL-3.0-only
// SwiftUI implementation of the presentation rules in FocusAmlLyrics.tsx/.css.
// No DOM, canvas or web lyric player is embedded.
import SwiftUI

private struct LyricPosition: Equatable {
    let line: Int
    let seek: Int
}

struct LyricViewport: View, Equatable {
    @Environment(Player.self) private var player
    let layout: FocusLayout
    let controlsVisible: Bool
    let visible: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.controlsVisible == rhs.controlsVisible && lhs.visible == rhs.visible
    }

    var body: some View {
        Group {
            if layout.portrait {
                lyrics.mask { PortraitLyricMask(layout: layout, controlsVisible: controlsVisible) }
            } else {
                lyrics
            }
        }
        .contentShape(hitRegion, eoFill: true)
    }

    private var lyrics: some View {
        Group {
            // MelismaKit 1.2 fixes vertical padding at 0.4em. Keep the native
            // spacing control functional for users who customized it.
            if MelismaFocus.enabled && player.preferences.lineGap == Preferences().lineGap {
                MelismaLyrics(layout: layout, visible: visible)
            } else {
                LegacyLyricViewport(anchor: layout.lyricAnchor)
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: layout.lyricFade.top)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: layout.lyricFade.bottom)
                        }
                    }
            }
        }
    }

    // An alpha mask alone cannot exclude an AppKit lyric surface from clicks.
    private var hitRegion: Path {
        let frame = layout.lyricFrame
        var path = Path(CGRect(origin: .zero, size: frame.size))
        if layout.portrait {
            let shield = layout.lyricShield(controlsVisible: controlsVisible)
            path.addRect(shield.offsetBy(dx: -frame.minX, dy: -frame.minY))
        }
        return path
    }
}

// Mask the full surface, including the native hover highlight. Vary only
// alpha to preserve lyric layout and playback state when controls wake.
private struct PortraitLyricMask: View {
    let layout: FocusLayout
    let controlsVisible: Bool

    var body: some View {
        let overlap = layout.lyricFooterOverlap
        let fade = min(layout.lyricFade.bottom, max(0, layout.lyricFrame.height - overlap))
        let lower = Color.black.opacity(controlsVisible ? 0 : 1)
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, lower], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
            lower.frame(height: overlap)
        }
    }
}

private struct LegacyLyricViewport: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let anchor: CGFloat
    @State private var browsing = false
    @State private var follow: Task<Void, Never>?
    @State private var wave = 0
    @State private var direction: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            let font = player.preferences.lyricSize
            let gap = max(0, 0.76 * font + player.preferences.lineGap - 24)
            let lines = player.lyrics
            let active = player.clock.line
            let continuing = player.clock.continuing
            let position = LyricPosition(line: active, seek: player.clock.seekGeneration)
            let height = geo.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { i in
                            let line = lines[i]
                            let distance = abs(i - max(0, active))
                            let singing = i == active || continuing.contains(i)
                            LyricRow(line: line, active: singing, browsing: browsing,
                                     distance: distance, font: font, spacing: gap) {
                                follow?.cancel()
                                browsing = false
                                player.seekLyric(line)
                            }
                            .keyframeAnimator(initialValue: CGFloat.zero, trigger: wave) { content, lag in
                                content.offset(y: lag)
                            } keyframes: { _ in
                                // Lines farther from the new anchor trail the lead line.
                                CubicKeyframe(direction * min(1, CGFloat(distance) / 6) * font * 0.70, duration: 0.16)
                                SpringKeyframe(0, duration: 0.48, spring: .smooth)
                            }
                            .id(i)
                        }
                    }
                    .padding(.top, height * anchor)
                    .padding(.bottom, height * (1 - anchor))
                    .padding(.horizontal, max(6, font * 0.22))
                }
                .scrollIndicators(.never)
                .onAppear { center(proxy, animated: false) }
                .onChange(of: position) { old, new in
                    if new.seek != old.seek {
                        follow?.cancel()
                        browsing = false
                        if !player.clock.lastSeekWasLyricTap {
                            center(proxy, animated: false)
                            return
                        }
                    }
                    guard !browsing else { return }
                    let animate = new.seek != old.seek || (player.playing && abs(new.line - old.line) == 1)
                    if animate && new.line != old.line && !reduceMotion {
                        direction = new.line > old.line ? 1 : -1
                        wave &+= 1
                    }
                    center(proxy, animated: animate)
                }
                .onChange(of: geo.size) { if !browsing { center(proxy, animated: false) } }
                .onChange(of: gap) { if !browsing { center(proxy, animated: false) } }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .tracking {
                        follow?.cancel()
                        browsing = true
                    } else if phase == .idle && browsing {
                        follow?.cancel()
                        follow = Task {
                            try? await Task.sleep(for: .seconds(FocusMotion.follow))
                            guard !Task.isCancelled else { return }
                            browsing = false
                            center(proxy, animated: true)
                        }
                    }
                }
            }
        }
        .onDisappear { follow?.cancel() }
    }

    private func center(_ proxy: ScrollViewProxy, animated: Bool) {
        let target = max(0, player.clock.line)
        guard player.lyrics.indices.contains(target) else { return }
        withAnimation(animated && !reduceMotion ? .spring(duration: 0.62, bounce: 0.07) : nil) {
            proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: anchor))
        }
    }
}

private struct LyricRow: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let line: LyricLine
    let active: Bool
    let browsing: Bool
    let distance: Int
    let font: CGFloat
    let spacing: CGFloat
    let seek: () -> Void

    var body: some View {
        let clear = browsing || hovered || active
        Button(action: seek) {
            Group {
                if active && player.preferences.wordSync && !line.words.isEmpty && line.words.count <= 512 {
                    SingingText(text: timedText, clock: player.clock, font: font, reduceMotion: reduceMotion)
                } else {
                    Text(verbatim: line.text)
                }
            }
            .font(.system(size: font, weight: .heavy))
            .tracking(-0.025 * font)
            .foregroundStyle(Color.white.opacity(0.96))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(active ? 1 : 0.97, anchor: .leading)
            .opacity(active ? 1 : hovered ? 0.92 : browsing ? 0.72 : 0.37)
            .blur(radius: clear || !player.preferences.blurLyrics ? 0 : min(5, CGFloat(distance) * 1.2))
            .padding(.vertical, spacing * 0.5)
            .padding(.horizontal, font * 0.32)
            .background(.white.opacity(hovered ? 0.08 : 0), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hovered)
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: active)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: browsing)
        .accessibilityLabel("跳到 \(line.time.timestamp)，\(line.text)")
    }

    private var timedText: Text {
        line.words.enumerated().reduce(Text("")) { result, item in
            let (index, word) = item
            let part = Text(verbatim: word.text)
                .customAttribute(WordTiming(id: index, start: word.time, end: word.end ?? line.end))
            return Text("\(result)\(part)")
        }
    }
}

private struct WordTiming: TextAttribute {
    let id: Int
    let start: Double
    let end: Double
}

/// Only singing rows read the live audio clock. Static lines do not create
/// per-word layers, and pausing never resizes the surrounding rows.
private struct SingingText: View {
    let text: Text
    let clock: PlaybackClock
    let font: CGFloat
    let reduceMotion: Bool

    var body: some View {
        text.textRenderer(WordSweep(time: clock.captionTime, font: font, reduceMotion: reduceMotion))
    }
}

private struct WordSweep: TextRenderer {
    let time: Double
    let font: CGFloat
    let reduceMotion: Bool

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // One timed word may wrap or use multiple fallback fonts. Traverse its
        // total glyph advance once rather than restarting the sweep per run.
        var widths: [Int: CGFloat] = [:]
        for row in layout {
            for run in row {
                if let stamp = run[WordTiming.self] {
                    widths[stamp.id, default: 0] += run.typographicBounds.rect.width
                }
            }
        }
        var offsets: [Int: CGFloat] = [:]
        for row in layout {
            for run in row {
                guard let stamp = run[WordTiming.self] else { context.draw(run); continue }
                let rect = run.typographicBounds.rect
                let before = offsets[stamp.id, default: 0]
                offsets[stamp.id] = before + rect.width
                let duration = max(0.001, stamp.end - stamp.start)
                let t = min(1, max(0, (time - stamp.start) / duration))
                var ctx = context
                if t <= 0 {
                    ctx.opacity *= 0.38
                    ctx.draw(run)
                } else if t >= 1 {
                    ctx.draw(run)
                } else {
                    let accent = reduceMotion ? 0 : sin(t * .pi) * min(1, duration / 0.85)
                    ctx.translateBy(x: 0, y: -font * 0.065 * accent)
                    if duration >= 0.55 && accent > 0 {
                        ctx.addFilter(.shadow(color: .white.opacity(accent * 0.55), radius: font * 0.22))
                    }
                    let fade = font * 0.5
                    let x = rect.minX - before + t * ((widths[stamp.id] ?? rect.width) + fade)
                    ctx.drawLayer { layer in
                        layer.draw(run)
                        layer.blendMode = .sourceIn
                        // Include descenders and accents outside typographic bounds.
                        let bounds = rect.insetBy(dx: -font * 0.35, dy: -font * 0.35)
                        layer.fill(Path(bounds), with: .linearGradient(
                            Gradient(colors: [.white, .white.opacity(0.38)]),
                            startPoint: CGPoint(x: x - fade, y: 0), endPoint: CGPoint(x: x, y: 0)))
                    }
                }
            }
        }
    }
}
