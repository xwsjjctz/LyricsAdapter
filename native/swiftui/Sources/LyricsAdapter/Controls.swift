// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension TimeInterval {
    var timestamp: String {
        guard isFinite, self > 0, self < Double(Int.max) else { return "0:00" }
        return String(format: "%d:%02d", Int(self) / 60, Int(self) % 60)
    }
}

extension View {
    @ViewBuilder func playerGlass(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(Color.black.opacity(0.30)), in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.16)))
        }
        #else
        self.background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.16)))
        #endif
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 16
    var side: CGFloat = 32
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: side, height: side)
                .background(.white.opacity(hovering ? 0.16 : 0), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel(label)
        .onHover { hovering = $0 }
    }
}

struct ControlBar: View {
    @Environment(Player.self) private var player
    let width: CGFloat
    let track: Track

    var body: some View {
        let compact = width < 560
        let full = width >= 680
        HStack(spacing: 6) {
            Button {
                player.focus = true
            } label: {
                HStack(spacing: 12) {
                    Cover(track: track, pixels: 128)
                        .clipShape(.rect(cornerRadius: 12))
                        .frame(width: 44, height: 44)
                    TrackLabel(track: track)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .frame(maxWidth: compact ? .infinity : 168)
            .buttonStyle(.plain).focusable(false)
            .accessibilityLabel("进入专注模式：\(track.title)")
            Transport()
            if !compact { SeekBar() }
            if full { VolumeButton(); ModeButton() }
        }
        .padding(.horizontal, 14)
        .frame(width: min(720, width - 40), height: 72)
        .playerGlass(radius: 22)
        .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        .padding(.bottom, 14)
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
                HStack {
                    Spacer()
                    IconButton(symbol: "backward.fill", label: "上一首", size: 32, side: 48) { player.step(-1) }
                    Spacer()
                    IconButton(symbol: player.playing ? "pause.fill" : "play.fill",
                               label: player.playing ? "暂停" : "播放", size: 46, side: 64) { player.toggle() }
                    Spacer()
                    IconButton(symbol: "forward.fill", label: "下一首", size: 32, side: 48) { player.step(1) }
                    Spacer()
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: 8) {
                    mute
                    volume
                    Image(systemName: "speaker.wave.3.fill")
                    ModeButton()
                }.frame(height: 44)
            }
            .frame(maxWidth: 480).frame(height: 210)
            .padding(.horizontal, 20).padding(.bottom, 24)
        } else {
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    ModeButton()
                    Spacer()
                    Transport(large: true)
                    Spacer()
                    mute
                    volume.frame(width: 68).padding(.leading, 10)
                }
                SeekBar()
            }
            .padding(.horizontal, 16).frame(width: 350, height: 96)
            .playerGlass(radius: 24)
            .scaleEffect(scale, anchor: .bottom)
            .padding(.bottom, 24 * scale)
        }
    }

    private var mute: some View {
        let silent = player.preferences.muted || player.preferences.volume == 0
        return IconButton(symbol: silent ? "speaker.slash.fill" : "speaker.wave.1.fill",
                          label: silent ? "取消静音" : "静音", size: portrait ? 19 : 15, side: portrait ? 44 : 32) {
            player.preferences.muted.toggle()
        }
    }

    private var volume: some View {
        Slider(value: Binding(get: { player.preferences.muted ? 0 : player.preferences.volume },
                              set: { player.setVolume($0) }), in: 0...1)
            .controlSize(portrait ? .regular : .small).tint(.white).accessibilityLabel("音量")
            .focused($volumeFocused)
    }
}

private struct Transport: View {
    @Environment(Player.self) private var player
    var large = false

    var body: some View {
        HStack(spacing: large ? 10 : 1) {
            IconButton(symbol: "backward.end.fill", label: "上一首", size: large ? 19 : 16) {
                player.step(-1)
            }
            IconButton(symbol: player.playing ? "pause.fill" : "play.fill",
                       label: player.playing ? "暂停" : "播放",
                       size: large ? 26 : 20, side: large ? 44 : 38) {
                player.toggle()
            }
            IconButton(symbol: "forward.end.fill", label: "下一首", size: large ? 19 : 16) {
                player.step(1)
            }
        }
    }
}

private struct ModeButton: View {
    @Environment(Player.self) private var player

    var body: some View {
        let mode = player.preferences.mode
        IconButton(symbol: mode.symbol, label: "\(mode.rawValue)，切换到\(mode.next.rawValue)", size: 15) {
            player.preferences.mode = mode.next
        }
        .foregroundStyle(mode == .order ? Color.white : .pink)
    }
}

private struct SeekBar: View {
    @Environment(Player.self) private var player
    var portrait = false
    @State private var preview: Double?

    var body: some View {
        let total = max(0.01, player.current?.duration ?? 0)
        let time = preview ?? player.clock.time
        Group {
            if portrait {
                VStack(spacing: 0) {
                    track(time: time, total: total).frame(height: 44)
                    HStack {
                        Text(time.timestamp)
                        Spacer()
                        Text("−" + (total - time).timestamp)
                    }
                    .font(.system(size: 12)).frame(height: 18)
                }
            } else {
                HStack(spacing: 5) {
                    Text(time.timestamp).frame(width: 38)
                    track(time: time, total: total).frame(height: 26)
                    Text(total.timestamp).frame(width: 38)
                }.font(.system(size: 10.5))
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
            let height: CGFloat = portrait ? (preview == nil ? 5 : 10) : 4
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: height)
                Capsule().fill(portrait ? Color.white.opacity(0.85) : Color.accentColor)
                    .frame(width: progress * width, height: height)
                if !portrait {
                    Capsule().fill(.white).frame(width: 16, height: 12)
                        .offset(x: progress * max(0, width - 16))
                }
            }
            .frame(height: geo.size.height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { point in preview = total * max(0, min(point.location.x / max(1, width), 1)) }
                .onEnded { _ in
                    if let preview { player.seek(preview) }
                    preview = nil
                })
        }
    }
}

private struct VolumeButton: View {
    @Environment(Player.self) private var player
    @State private var expanded = false
    @State private var hiding: Task<Void, Never>?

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
                    ZStack(alignment: .bottom) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule().fill(.white.opacity(0.88)).frame(height: value * 108)
                    }
                    .frame(width: 24, height: 108)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { point in
                        player.setVolume(1 - point.location.y / 108)
                    })
                    Text("\(Int(value * 100))%").font(.caption2).monospacedDigit()
                }
                .frame(width: 44, height: 149)
                .playerGlass(radius: 22)
                .padding(.bottom, 60)
                .contentShape(Rectangle())
                .onHover(perform: hover)
                .accessibilityLabel("音量")
            }
        }
        .onDisappear { hiding?.cancel() }
    }

    private func hover(_ inside: Bool) {
        hiding?.cancel()
        if inside {
            expanded = true
        } else {
            hiding = Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { expanded = false }
            }
        }
    }
}
