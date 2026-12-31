// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct WallPoster: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var inside = false
    let track: Track
    let size: CGSize
    let gap: CGFloat
    let palette: CollectionPalette?
    let current: Bool
    let transitioning: Bool
    var detailsOpacity: Double = 1
    let activate: () -> Void

    private var hovering: Bool { !transitioning && inside }
    private var featured: Bool { min(size.width, size.height) >= 228 }
    private var compact: Bool { min(size.width, size.height) < 150 }
    private var accent: Color { CollectionPalette.color(palette?.main ?? 33) }
    private var gutter: CGFloat { compact ? 9 : featured ? 19 : 13 }

    var body: some View {
        Button(action: activate) {
            artwork
                .overlay {
                    if player.selecting {
                        SelectionBadge(selected: player.selection.contains(track.id)).opacity(detailsOpacity)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { inside = $0 }
        .accessibilityLabel("\(player.selecting ? "选择" : "播放") \(track.title) · \(track.artist)")
        .accessibilityAddTraits(player.selecting && player.selection.contains(track.id) ? .isSelected : [])
    }

    private var artwork: some View {
        let pixels: Int = max(size.width, size.height) * displayScale <= 512 ? 512 : 896
        let scale = hoverScale
        let motion: Animation? = reduced ? nil : .easeOut(duration: 0.2)
        return Cover(track: track, pixels: pixels, posterSize: size)
            .overlay { details }
            .animation(motion) { view in
                view.scaleEffect(x: scale.width, y: scale.height)
            }
    }

    private var hoverScale: CGSize {
        guard hovering, !player.selecting, !reduced else { return CGSize(width: 1, height: 1) }
        let expansion: CGFloat = 2 * gap * 0.94
        return CGSize(width: 1 + expansion / max(1, size.width),
                      height: 1 + expansion / max(1, size.height))
    }

    private var details: some View {
        let tint: Double = current || hovering ? 0 : (scheme == .dark ? 0.29 : 0.18)
        return ZStack {
            wash.opacity(tint)
            shading
            if current && !player.selecting {
                PosterFrame(accent: accent, animated: !reduced)
            }
        }
        .overlay(alignment: .bottomLeading) {
            caption.padding(gutter)
                .modifier(PosterCaptionScale(target: size, displayed: size))
        }
        .clipped()
        .libraryCue(.label(track.id))
        .opacity(detailsOpacity)
    }

    private var shading: LinearGradient {
        let stops: [Gradient.Stop] = [
            .init(color: .black.opacity(0.09), location: 0),
            .init(color: .clear, location: 0.32),
            .init(color: .black.opacity(current ? 0.26 : 0.17), location: 0.53),
            .init(color: .black.opacity(current ? 0.72 : 0.56), location: 0.76),
            .init(color: .black.opacity(0.92), location: 1)
        ]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    private var wash: some View {
        let a = Color(hue: ((palette?.main ?? -118) + 360).truncatingRemainder(dividingBy: 360) / 360,
                      saturation: 0.46, brightness: 0.32)
        let b = Color(hue: ((palette?.secondary ?? -83) + 360).truncatingRemainder(dividingBy: 360) / 360,
                      saturation: 0.48, brightness: 0.16)
        return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var caption: some View {
        let titleSize = min(current ? 36 : 28, max(15, min(size.width * 0.098, size.height * 0.11)))
        return VStack(alignment: .leading, spacing: featured ? 5 : 2) {
            Text(track.title)
                .font(.system(size: titleSize, weight: .heavy))
                .tracking(-titleSize * 0.027).lineLimit(compact ? 1 : 2)
                .minimumScaleFactor(0.82)
            if !compact || current || hovering {
                Text(track.artist)
                    .font(.system(size: compact ? 11 : featured ? 14 : 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            }
            if current && featured && !player.selecting {
                PosterLyric(title: track.title, artist: track.artist)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lay out the title and artist at the destination width once. Interpolate
/// only their scale, so wrapping cannot flip back and forth during a reflow.
private struct PosterCaptionScale: ViewModifier, Animatable {
    let target: CGSize
    var displayed: CGSize
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(displayed.width, displayed.height) }
        set { displayed = CGSize(width: newValue.first, height: newValue.second) }
    }

    func body(content: Content) -> some View {
        let scale = min(1.25, displayed.width / max(1, target.width), displayed.height / max(1, target.height))
        content.frame(width: target.width, height: target.height, alignment: .bottomLeading)
            .transaction { $0.animation = nil }
            .scaleEffect(scale, anchor: .bottomLeading)
    }
}

/// Keep meter updates inside the active poster. The fixed gradients fade
/// inward so the light cannot spill across the gutters or dim the caption.
private struct PosterFrame: View {
    @Environment(Player.self) private var player
    let accent: Color
    let animated: Bool

    var body: some View {
        let live = animated && player.playing && !player.focus
            && !player.preferences.muted && player.preferences.volume > 0
        let strength = live ? player.clock.posterLevel : 0
        ZStack {
            Rectangle().strokeBorder(.black.opacity(0.52), lineWidth: 3)
            Rectangle().strokeBorder(accent, lineWidth: 2)
            if live {
                glow.opacity(strength)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var glow: some View {
        let falloff = Gradient(stops: [
            .init(color: accent, location: 0),
            .init(color: accent.opacity(0.54), location: 0.18),
            .init(color: accent.opacity(0.14), location: 0.55),
            .init(color: .clear, location: 1)
        ])
        return GeometryReader { proxy in
            let depth = min(36, min(proxy.size.width, proxy.size.height) * 0.12)
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(gradient: falloff, startPoint: .top, endPoint: .bottom).frame(height: depth)
                    Spacer(minLength: 0)
                    LinearGradient(gradient: falloff, startPoint: .bottom, endPoint: .top).frame(height: depth)
                }
                HStack(spacing: 0) {
                    LinearGradient(gradient: falloff, startPoint: .leading, endPoint: .trailing).frame(width: depth)
                    Spacer(minLength: 0)
                    LinearGradient(gradient: falloff, startPoint: .trailing, endPoint: .leading).frame(width: depth)
                }
                Rectangle().strokeBorder(.white.opacity(0.74), lineWidth: 1.5)
            }
        }
    }
}

/// Only the enlarged poster observes line changes. Keep the rest of the
/// wall independent of the playback clock, including during layout flights.
private struct PosterLyric: View {
    @Environment(Player.self) private var player
    let title: String
    let artist: String

    var body: some View {
        let line = player.clock.line
        if player.lyrics.indices.contains(line), !player.lyrics[line].estimated {
            let text = player.lyrics[line].text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Some timed files open with the track credits already on the poster.
            if !text.isEmpty && text != title && text != artist && !text.hasPrefix(title + " - ") {
                Text(text)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2).padding(.top, 5)
            }
        }
    }
}
