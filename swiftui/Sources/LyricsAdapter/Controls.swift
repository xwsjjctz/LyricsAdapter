// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension TimeInterval {
    var timestamp: String {
        guard isFinite, self > 0, self < Double(Int.max) else { return "0:00" }
        return String(format: "%d:%02d", Int(self) / 60, Int(self) % 60)
    }
}

// Keep the AppKit symbol's optical insets and point size, just like the
// NSButton and NSImageView controls in the macOS Electron add-on.
private extension NSImage {
    static func playerSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
        image?.isTemplate = true
        return image
    }
}

extension Image {
    init(playerSymbol name: String, size: CGFloat, weight: NSFont.Weight = .regular) {
        if let image = NSImage.playerSymbol(name, size: size, weight: weight) {
            self = Image(nsImage: image).renderingMode(.template)
        } else {
            self = Image(systemName: "circle.dashed")
        }
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 16
    var side: CGFloat = 32
    var height: CGFloat?
    var symbolBox: CGFloat?
    let action: () -> Void
    var body: some View {
        if symbolBox != nil {
            button.buttonStyle(PortraitPressStyle())
        } else {
            button.buttonStyle(.plain)
        }
    }

    private var button: some View {
        Button(action: action) {
            Group {
                if let symbolBox { PortraitSymbol(name: symbol, size: symbolBox) }
                else { Image(playerSymbol: symbol, size: size, weight: .semibold) }
            }
            .frame(width: side, height: height ?? side).contentShape(Rectangle())
        }
        .focusable(false)
        .accessibilityLabel(label)
    }
}

private struct PortraitPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .scaleEffect(down && !reduceMotion ? 0.93 : 1)
            .opacity(down ? 0.72 : 1)
            .animation(reduceMotion ? nil : down ? .easeOut(duration: 0.1) : .spring(duration: 0.42, bounce: 0.42),
                       value: down)
            .contentShape(Rectangle())
    }
}

/// Match PlaybackSymbols() in focusGlass.mm. SwiftUI's resizable SF Symbols
/// fit the visible glyph instead of the padded NSImage used by the web mask.
private struct PortraitSymbol: View {
    let name: String
    let size: CGFloat

    @MainActor private static var masks: [String: CGImage] = [:]

    @MainActor private static func mask(_ name: String) -> CGImage? {
        if let cached = masks[name] { return cached }
        guard let symbol = NSImage.playerSymbol(name, size: 20, weight: .semibold),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let scale = 80 / max(symbol.size.width, symbol.size.height)
        let width = symbol.size.width * scale, height = symbol.size.height * scale
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: 96, height: 96))
        symbol.draw(in: CGRect(x: (96 - width) / 2, y: (96 - height) / 2, width: width, height: height),
                    from: .zero, operation: .copy, fraction: 1)
        let mask = bitmap.cgImage
        masks[name] = mask
        return mask
    }

    var body: some View {
        if let mask = Self.mask(name) {
            Image(decorative: mask, scale: 1).renderingMode(.template).resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: name).resizable().scaledToFit().fontWeight(.semibold)
                .frame(width: size * 5 / 6, height: size * 5 / 6)
                .frame(width: size, height: size)
        }
    }
}

struct ControlBar: View {
    @Environment(Player.self) private var player
    let width: CGFloat
    let track: Track
    var showGlass = true

    var body: some View {
        let compact = width < 560
        let full = width >= 680
        HStack(spacing: 0) {
            Button {
                player.focus = true
            } label: {
                HStack(spacing: 12) {
                    Cover(track: track, pixels: 128)
                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        .frame(width: 44, height: 44)
                    PlaybackLabel(track: track, quality: player.audioQuality).id(track)
                }
                .contentShape(Rectangle())
            }
            .frame(maxWidth: compact ? .infinity : 172)
            .buttonStyle(.plain).focusable(false)
            .accessibilityLabel("进入专注模式：\(track.title)，\(track.artist) \(player.audioQuality)")
            Transport(compact: compact).padding(.leading, compact ? 10 : 6)
            if !compact { SeekBar().padding(.leading, 4) }
            if full { VolumeButton().padding(.leading, 4); ModeButton() }
        }
        .padding(.leading, 14).padding(.trailing, full ? 12 : 14)
        .offset(y: -0.5)
        .frame(width: min(720, width - 40), height: 72)
        .playerGlass(radius: 22, style: .playback, active: showGlass)
        .padding(.bottom, 14)
    }
}

/// LAMarqueeGroup timing from playerControlbar.mm. Use two copies of each
/// overflowing line and animate their offset, not the playback clock or list.
private struct PlaybackLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var titleWidth: CGFloat = 0
    @State private var artistWidth: CGFloat = 0
    @State private var moving = false
    let track: Track
    let quality: String

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let title = distance(titleWidth, in: width)
            let artist = distance(artistWidth, in: width)
            VStack(alignment: .leading, spacing: 4) {
                line(track.title, width: $titleWidth, distance: title)
                    .font(.system(size: 12.5, weight: .semibold)).frame(height: 18)
                line([track.artist, quality].filter { !$0.isEmpty }.joined(separator: " · "),
                     width: $artistWidth, distance: artist)
                    .font(.system(size: 10.5)).foregroundStyle(.secondary).frame(height: 16)
            }
            .task(id: [title, artist]) {
                moving = false
                let longest = max(title, artist)
                guard longest > 0 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    moving = true
                    try? await Task.sleep(for: .seconds(travel(longest)))
                    if !Task.isCancelled { moving = false }
                }
            }
        }
        .frame(height: 38)
        .background { MelismaVisibility(visible: $visible).allowsHitTesting(false) }
        .allowsHitTesting(false)
    }

    private func distance(_ text: CGFloat, in width: CGFloat) -> CGFloat {
        visible && !reduceMotion && text > width + 1 ? ceil(text) + 32 : 0
    }

    private func travel(_ distance: CGFloat) -> Double { max(5, distance / 28) }

    @ViewBuilder private func line(_ value: String, width: Binding<CGFloat>, distance: CGFloat) -> some View {
        // Don't measure an unbounded strip for a malformed multi-megabyte tag.
        if !visible || reduceMotion || value.utf8.count > 4096 {
            Text(verbatim: value).lineLimit(1)
        } else {
            let text = Text(verbatim: value).lineLimit(1).fixedSize()
            text
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width.wrappedValue = $0 }
                .overlay(alignment: .leading) {
                    if distance > 0 { text.offset(x: distance).accessibilityHidden(true) }
                }
                .offset(x: moving ? -distance : 0)
                .animation(moving ? .linear(duration: travel(distance)) : nil, value: moving)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
    }
}

struct FocusController: View {
    @Environment(Player.self) private var player
    let portrait: Bool
    let scale: CGFloat
    let hold: (FocusControlsIdle.Hold, Bool) -> Void
    @GestureState private var dragging = false
    @FocusState private var volumeFocused: Bool

    var body: some View {
        transport
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($dragging) { _, active, _ in active = true })
            .onChange(of: dragging) { hold(.drag, dragging) }
            .onChange(of: volumeFocused) { hold(.focus, volumeFocused) }
            .onDisappear {
                hold(.drag, false)
                hold(.focus, false)
                hold(.hover, false)
            }
    }

    @ViewBuilder private var transport: some View {
        if portrait {
            VStack(spacing: 12) {
                SeekBar(portrait: true)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    IconButton(symbol: "backward.fill", label: "上一首", side: 44, symbolBox: 42) { player.step(-1) }
                    Spacer(minLength: 0)
                    IconButton(symbol: player.playing ? "pause.fill" : "play.fill",
                               label: player.playing ? "暂停" : "播放", side: 58, symbolBox: 58) { player.toggle() }
                    Spacer(minLength: 0)
                    IconButton(symbol: "forward.fill", label: "下一首", side: 44, symbolBox: 42) { player.step(1) }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: 8) {
                    mute
                    PortraitSlider(value: volumeValue, continuous: true, set: player.setVolume)
                        .accessibilityLabel("音量").accessibilityValue("\(Int((volumeValue * 100).rounded()))%")
                        .accessibilityAdjustableAction { player.setVolume(volumeValue + ($0 == .increment ? 0.01 : -0.01)) }
                        .focusable(interactions: .activate).focused($volumeFocused)
                    PortraitSymbol(name: "speaker.wave.2.fill", size: 28).accessibilityHidden(true)
                    ModeButton(portrait: true)
                }.frame(height: 44)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: 480).frame(height: 210)
            .padding(.horizontal, 20).padding(.bottom, 24)
        } else {
            // focusGlass.mm uses unflipped AppKit coordinates; y=74 in
            // AppKit is 22 points below the top of this 350 x 96 panel.
            ZStack(alignment: .topLeading) {
                SeekBar(focus: true, hold: hold).frame(width: 326, height: 18).position(x: 175, y: 22)
                ModeButton(focus: true).position(x: 32, y: 64)
                Transport(large: true).position(x: 138, y: 64)
                mute.position(x: 240, y: 64)
                FocusSlider(value: volumeValue, continuous: true, label: "音量", hold: hold, set: player.setVolume)
                    .frame(width: 68, height: 20).position(x: 300, y: 64)
                    .focused($volumeFocused)
            }
            .frame(width: 350, height: 96)
            .playerGlass(radius: 24, style: .focus)
            .scaleEffect(scale, anchor: .bottom)
            .padding(.bottom, 24 * scale)
        }
    }

    private var volumeValue: Double { player.preferences.muted ? 0 : player.preferences.volume }

    private var mute: some View {
        let silent = volumeValue == 0
        return IconButton(symbol: silent ? "speaker.slash.fill" : portrait ? "speaker.wave.1.fill" : "speaker.wave.2.fill",
                          label: silent ? "取消静音" : "静音", size: 17, side: portrait ? 44 : 32,
                          height: portrait ? 44 : 36, symbolBox: portrait ? 26 : nil) {
            player.preferences.muted.toggle()
        }
    }
}

private struct Transport: View {
    @Environment(Player.self) private var player
    var large = false
    var compact = false

    var body: some View {
        HStack(spacing: large ? 8 : 2) {
            IconButton(symbol: "backward.end.fill", label: "上一首", size: large ? 17 : 16,
                       side: large ? 36 : compact ? 32 : 30, height: large ? 36 : 32) {
                player.step(-1)
            }
            IconButton(symbol: player.playing ? "pause.fill" : "play.fill",
                       label: player.playing ? "暂停" : "播放",
                       size: large ? 23 : 20, side: large ? 44 : 38) {
                player.toggle()
            }
            IconButton(symbol: "forward.end.fill", label: "下一首", size: large ? 17 : 16, side: large ? 36 : 32) {
                player.step(1)
            }
        }
    }
}

private struct ModeButton: View {
    @Environment(Player.self) private var player

    var portrait = false
    var focus = false

    var body: some View {
        let mode = player.preferences.mode
        IconButton(symbol: mode.symbol, label: "\(mode.rawValue)，切换到\(mode.next.rawValue)",
                   size: focus ? 17 : 15, side: portrait ? 44 : 32, height: focus ? 36 : nil,
                   symbolBox: portrait ? 26 : nil) {
            player.preferences.mode = mode.next
        }
        .foregroundStyle(portrait ? Color.primary : mode == .order ? Color(nsColor: .secondaryLabelColor) : Color.accentColor)
    }
}

private struct SeekBar: View {
    @Environment(Player.self) private var player
    var portrait = false
    var focus = false
    var hold: (FocusControlsIdle.Hold, Bool) -> Void = { _, _ in }
    @GestureState private var preview: Double?

    var body: some View {
        let total = max(0.01, player.current?.duration ?? 0)
        let time = preview ?? player.clock.time
        Group {
            if portrait {
                VStack(spacing: 0) {
                    PortraitSlider(value: time / total, preview: $preview, span: total) { player.seek($0 * total) }
                        .id(player.current?.id)
                    HStack {
                        Text(time.timestamp)
                        Spacer()
                        Text("−" + (total - time).timestamp)
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.65)).frame(height: 18)
                }
            } else if focus {
                HStack(spacing: 4) {
                    Text(time.timestamp).frame(width: 40)
                    FocusSlider(value: time / total, continuous: false, label: "播放进度", hold: hold) {
                        player.seek($0 * total)
                    }
                    .id(player.current?.id)
                    Text(total.timestamp).frame(width: 40)
                }.font(.system(size: 10, weight: .medium))
            } else {
                HStack(spacing: 0) {
                    Text(time.timestamp).frame(width: 36).padding(.trailing, 2)
                    track(time: time, total: total).frame(height: 24)
                    Text(total.timestamp).frame(width: 38).padding(.leading, 4)
                }.font(.system(size: 10, weight: .medium))
            }
        }
        .monospacedDigit().foregroundStyle(.secondary)
        .disabled((player.current?.duration ?? 0) <= 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(time.timestamp) / \(total.timestamp)")
        .accessibilityAdjustableAction { direction in
            player.seek(time + (direction == .increment ? 5 : -5))
        }
    }

    private func track(time: Double, total: Double) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let progress = max(0, min(time / total, 1))
            let height: CGFloat = 4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18)).frame(height: height)
                Capsule().fill(Color.accentColor)
                    .frame(width: progress * width, height: height)
                Capsule().fill(.white).frame(width: 16, height: 12)
                    .shadow(color: .black.opacity(0.24), radius: 1, y: 0.5)
                    .offset(x: progress * max(0, width - 16))
            }
            .frame(height: geo.size.height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($preview) { point, value, _ in
                    value = total * max(0, min(point.location.x / max(1, width), 1))
                }
                .onEnded { point in player.seek(total * max(0, min(point.location.x / max(1, width), 1))) })
        }
    }
}

private struct VolumeButton: View {
    @Environment(Player.self) private var player
    @State private var expanded = false
    @State private var hiding: Task<Void, Never>?
    @GestureState private var dragging = false
    @State private var inside = false

    var body: some View {
        let value = player.preferences.muted ? 0 : player.preferences.volume
        IconButton(symbol: value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                   label: player.preferences.muted ? "取消静音" : "静音", size: 15) {
            player.preferences.muted.toggle()
        }
        .onHover(perform: hover)
        .overlay(alignment: .bottom) {
            if expanded {
                VStack(spacing: 6) {
                    VolumeCapsule(value: value)
                        .frame(width: 24, height: 108)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($dragging) { _, active, _ in active = true }
                            .onChanged { point in player.setVolume(1 - point.location.y / 108) })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("音量")
                        .accessibilityValue("\(Int((value * 100).rounded()))%")
                        .accessibilityAdjustableAction { player.setVolume(value + ($0 == .increment ? 0.01 : -0.01)) }
                    Text("\(Int((value * 100).rounded()))%").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(width: 44, height: 149)
                .playerGlass(radius: 22, style: .playback)
                .padding(.bottom, 60)
                .contentShape(Rectangle())
                .onHover(perform: hover)
            }
        }
        .onChange(of: dragging) { if !dragging && !inside { hover(false) } }
        .onDisappear { hiding?.cancel() }
    }

    private func hover(_ inside: Bool) {
        self.inside = inside
        hiding?.cancel()
        if inside {
            expanded = true
        } else {
            hiding = Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled && !dragging { expanded = false }
            }
        }
    }
}
