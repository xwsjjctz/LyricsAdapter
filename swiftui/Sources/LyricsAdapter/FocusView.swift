// SPDX-License-Identifier: GPL-3.0-only
// Native focus choreography adapted from LyricsAdapter; see NOTICES.md.
import SwiftUI

extension FocusLayout {
    func lyricShield(controlsVisible: Bool) -> CGRect {
        guard controlsVisible else { return footer }
        return CGRect(x: lyricFrame.minX, y: footer.minY, width: lyricFrame.width, height: size.height - footer.minY)
    }
}

/// Only the 450ms / 600ms transition needs a display timeline. The library
/// stays outside this subtree, and rapid toggles reverse the existing flight.
struct PlaybackSurface: View {
    @Environment(Player.self) private var player
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let size: CGSize
    let track: Track
    let controlsVisible: Bool
    let wake: () -> Void
    let hold: (FocusControlsIdle.Hold, Bool) -> Void
    @State private var sampledTint: (id: Track.ID, tint: CoverTint)?
    @State private var motion = FocusMotion()
    @State private var moving = false
    @State private var settle: Task<Void, Never>?

    var body: some View {
        let layout = FocusLayout(size: size)
        TimelineView(.animation(paused: !moving)) { _ in
            let frame = FocusFrame(layout: layout, motion: motion,
                                   now: ProcessInfo.processInfo.systemUptime, displayScale: displayScale)
            let sharedGlass = frame.glass && moving
            ZStack {
                if !motion.entering || moving {
                    ControlBar(width: size.width, track: track, showGlass: !sharedGlass)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .opacity(frame.glass ? 1 - frame.fade(0, 0.14) : 1)
                        .allowsHitTesting(!player.focus)
                        .accessibilityHidden(player.focus)
                        .zIndex(sharedGlass ? 1 : 0)
                }
                if motion.entering || moving {
                    let tint = sampledTint.flatMap { $0.id == track.id ? $0.tint : nil } ?? .fallback
                    FocusView(track: track, frame: frame, controlsVisible: controlsVisible,
                              ambientDark: colorScheme == .dark, coverTint: tint)
                        .task(id: track.artworkID) { await sampleCover() }
                        .environment(\.colorScheme, .dark)
                        .frame(width: size.width, height: size.height)
                        .offset(y: frame.drawerY)
                        .allowsHitTesting(player.focus)
                        .onContinuousHover { phase in
                            guard player.focus, case .active(let point) = phase else { return }
                            if !layout.portrait || layout.footer.contains(point) { wake() }
                        }
                    if layout.portrait && player.focus {
                        // Alpha masks don't affect hit testing. Always shield the
                        // footer behind the transport and consume a wake-only tap.
                        let footer = layout.lyricShield(controlsVisible: controlsVisible)
                        Color.clear
                            .frame(width: footer.width, height: footer.height)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: wake)
                            .onContinuousHover { phase in if case .active = phase { wake() } }
                            .position(x: footer.midX, y: footer.midY)
                    }
                    if controlsVisible {
                        let scheme = tint.controlScheme(portrait: layout.portrait,
                                                        opacity: player.preferences.backdropOpacity ?? 1,
                                                        flowing: player.preferences.flowingBackdrop ?? true)
                        FocusController(portrait: layout.portrait, scale: layout.scale, hold: hold)
                            .environment(\.colorScheme, scheme)
                            .onHover { hold(.hover, $0) }
                            .opacity(frame.controlsOpacity)
                            .transition(.opacity)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .allowsHitTesting(player.focus)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .onChange(of: player.focus) { transition(immediate: reduceMotion) }
        .onChange(of: size) { if moving { transition(immediate: true) } }
        .onChange(of: track.id) { if moving { transition(immediate: true) } }
        .onChange(of: reduceMotion) { transition(immediate: true) }
        .onChange(of: scenePhase) { if moving { transition(immediate: true) } }
        .onAppear { transition(immediate: true) }
        .onDisappear { settle?.cancel() }
    }

    private func sampleCover() async {
        let cached = Artwork.shared.cached(track, pixels: 128)
            ?? Artwork.shared.cached(track, pixels: 256)
            ?? Artwork.shared.cached(track, pixels: 512)
        if let cached {
            sampledTint = (track.id, CoverTint.sample(cached))
        } else if let artwork = await Artwork.shared.image(for: track, pixels: 128), !Task.isCancelled {
            sampledTint = (track.id, CoverTint.sample(artwork))
        }
    }

    private func transition(immediate: Bool) {
        settle?.cancel()
        let now = ProcessInfo.processInfo.systemUptime
        motion.set(player.focus, now: now, expand: player.preferences.glassExpansion ?? true, immediate: immediate)
        moving = motion.finish > now
        guard moving else { return }
        let delay = motion.finish - now
        settle = Task {
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { moving = false }
        }
    }
}

private struct FocusView: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    let frame: FocusFrame
    let controlsVisible: Bool
    let ambientDark: Bool
    let coverTint: CoverTint
    @State private var titleBounds: CGSize = .zero
    @State private var artistWidth: CGFloat = 0
    private var titleHeight: CGFloat { titleBounds.height }
    @State private var zoom = false
    @State private var windowVisible = true

    private var layout: FocusLayout { frame.layout }
    private var portrait: Bool { layout.portrait }
    private var albumLabel: String {
        [player.audioQuality, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var metadataHeight: CGFloat {
        let title = max(titleHeight, layout.titleSize * 1.2)
        let artist = layout.artistSize * (portrait ? 1.4 : 1.55)
        let album: CGFloat = albumLabel.isEmpty ? 0 : (portrait ? 20 : 24 * layout.scale)
        return title + (portrait ? 4 : 8 * layout.scale) + artist + album
    }

    var body: some View {
        let target = layout.cover(metadataHeight: metadataHeight, hasLyrics: !player.lyrics.isEmpty || player.captionSource.isEmpty)
        let art = frame.rect(from: layout.source, to: target, at: frame.travel)
        let lyric = layout.lyricFrame
        ZStack(alignment: .topLeading) {
            background
            if !player.lyrics.isEmpty {
                // Start the lyric clock at installation. Starting it on the first
                // nonzero alpha would force a seek during the kit's load animation.
                LyricViewport(layout: layout, controlsVisible: controlsVisible,
                              visible: windowVisible && player.focus)
                    .equatable()
                    .id(track.id)
                    .frame(width: lyric.width, height: lyric.height)
                    .position(x: lyric.midX, y: lyric.midY)
                    .opacity(frame.lyricOpacity)
                    .allowsHitTesting(frame.lyricOpacity > 0)
            }
            metadata(at: target)
                .opacity(frame.glass ? frame.fade(0, 0.14) : frame.progress)
            Button { player.focus = false } label: {
                Cover(track: track, pixels: layout.scale > 1.3 ? 1024 : 896)
                    .scaleEffect(zoom ? 1.10 : 1)
                    .frame(width: art.width, height: art.height)
                    .clipShape(.rect(cornerRadius: 12 + ((portrait ? 12 : 16 * layout.scale) - 12) * frame.travel, style: .continuous))
                    .shadow(color: .black.opacity(0.48 * frame.travel), radius: 40 * frame.travel, y: 20 * frame.travel)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .accessibilityLabel("退出专注模式")
            .position(x: art.midX, y: art.midY)
            .opacity(frame.glass ? frame.fade(0, 0.08) : frame.progress)
            .animation(reduceMotion ? nil : .timingCurve(0.45, 0, 0.16, 1, duration: 0.45), value: portrait)
            .onChange(of: player.playing && !reduceMotion, initial: true) { _, playing in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 6)) { zoom = playing }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .clipped()
        .background {
            if MelismaFocus.enabled {
                MelismaVisibility(visible: $windowVisible).allowsHitTesting(false)
            }
        }
    }

    private var background: some View {
        let screen = CGRect(origin: .zero, size: layout.size)
        let aperture = frame.rect(from: layout.bar, to: screen, at: frame.aperture)
        let radius = frame.glassRadius
        return ZStack(alignment: .topLeading) {
            if frame.glassVisible {
                Color.clear
                    .frame(width: aperture.width, height: aperture.height)
                    .playerGlass(
                        radius: radius,
                        style: .playback,
                        tint: coverTint.blended(fromDark: ambientDark, progress: frame.glassTintMix),
                        chromeOpacity: frame.glassChromeOpacity
                    )
                    .position(x: aperture.midX, y: aperture.midY)
                    .opacity(frame.glassOpacity)
            }
            FocusBackdrop(track: track, visible: windowVisible, transitionOpacity: Double(frame.backdropOpacity))
                .frame(width: screen.width, height: screen.height)
                .mask {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .frame(width: aperture.width, height: aperture.height)
                        .position(x: aperture.midX, y: aperture.midY)
                }
        }
        .allowsHitTesting(false)
    }

    private func metadata(at art: CGRect) -> some View {
        let width = portrait ? layout.size.width - 142 : min(340 * layout.scale, layout.size.width * 0.4)
        let x = portrait ? art.maxX + 14 : art.midX
        let y = portrait ? art.midY - metadataHeight * 0.5 : art.maxY + layout.gap
        let artistY = y + max(titleHeight, layout.titleSize * 1.2) + (portrait ? 4 : 8 * layout.scale)
        let albumY = artistY + layout.artistSize * (portrait ? 1.4 : 1.55) + 4
        let drop = portrait ? 0 : 43 + layout.gap
        return Group {
            label(track.title, size: layout.titleSize, weight: .heavy, width: width,
                  x: x, y: y, drop: drop, title: true)
            label(track.artist, size: layout.artistSize, weight: .semibold, width: width,
                  x: x, y: artistY, drop: drop, title: false).opacity(0.8)
            if !albumLabel.isEmpty {
                label(albumLabel, size: portrait ? 12 : 14 * layout.scale, weight: .medium, width: width,
                      x: x, y: albumY, drop: drop, title: false)
                    .opacity(0.52 * (frame.glass ? frame.fade(0.68, 0.93) : 1))
            }
        }
        .allowsHitTesting(false)
    }

    private func label(_ text: String, size: CGFloat, weight: Font.Weight, width: CGFloat,
                       x: CGFloat, y: CGFloat, drop: CGFloat, title: Bool) -> some View {
        let p = frame.travel, rest = 1 - p
        let start = layout.bar.minX + 72
        let sourceTop = layout.bar.midY + (title ? -21.5 : 0.5)
        let measured = title ? titleBounds.width : artistWidth
        let indent = portrait ? 0 : max(0, (width - measured) / 2)
        let turn = portrait ? 0 : (layout.edge * 0.5 + width * 0.5 - indent) * 1.5 * p * rest * rest
        let top = sourceTop * rest + y * p + drop * (rest - pow(rest, 5))
        let initial = (title ? 12.5 : 10.5) / size
        let scale = initial * rest + p
        let sourceWidth = layout.size.width < 560 ? layout.bar.width - 204 : 112
        let reveal = min(1, p / 0.72)
        return Text(verbatim: text)
            .font(.system(size: size, weight: weight)).tracking(title ? -0.025 * size : 0)
            .multilineTextAlignment(portrait ? .leading : .center).lineLimit(title ? 2 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { value in
                if title { titleBounds = value }
                else if size == layout.artistSize { artistWidth = value.width }
            }
            .mask(alignment: .topLeading) {
                Rectangle()
                    .frame(width: sourceWidth / initial + max(0, width - sourceWidth / initial) * reveal,
                           height: size * (1.25 + 1.5 * reveal))
            }
            .frame(width: width, alignment: portrait ? .leading : .center)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: (start - indent * initial) * rest + (x - (portrait ? 0 : width / 2)) * p + turn, y: top)
    }
}
