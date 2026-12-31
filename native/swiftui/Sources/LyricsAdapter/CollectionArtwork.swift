// SPDX-License-Identifier: GPL-3.0-only
// FLIP geometry and timing from useLibraryBannerTransition.ts. The layout slot
// changes immediately; only its images travel through library coordinates.
import SwiftUI

struct SleevePose {
    var center: CGPoint
    var edge: CGFloat
    var angle: Double
    var fan: CGFloat

    func towards(_ end: Self, fraction t: CGFloat) -> Self {
        Self(center: CGPoint(x: center.x + (end.center.x - center.x) * t,
                             y: center.y + (end.center.y - center.y) * t),
             edge: edge + (end.edge - edge) * t, angle: angle + (end.angle - angle) * t,
             fan: fan + (end.fan - fan) * t)
    }

    func corners(_ index: Int, count: Int, scale: CGFloat = 1) -> RectangleCornerRadii {
        func radius(_ corner: Int) -> CGFloat {
            guard count == 4 else { return 12 / scale }
            return (8 * fan + (index == corner ? 12 * (1 - fan) : 0)) / scale
        }
        return .init(topLeading: radius(0), bottomLeading: radius(2), bottomTrailing: radius(3), topTrailing: radius(1))
    }
}

struct SleeveSlot: Equatable {
    let rect: CGRect
    let landscape: Bool

    func poses(count: Int) -> [SleevePose] {
        (0..<count).map { i in
            if count == 1 {
                return SleevePose(center: .init(x: rect.midX, y: rect.midY), edge: rect.height,
                                  angle: 0, fan: landscape ? 1 : 0)
            }
            if landscape {
                let x = rect.minX + rect.height * (0.5 + 0.7 * CGFloat(i))
                let y = rect.midY - (i == 1 || i == 2 ? rect.height * 0.05 : 0)
                return SleevePose(center: .init(x: x, y: y), edge: rect.height,
                                  angle: [-9, -3, 4, 10][i], fan: 1)
            }
            let edge = rect.height / 2
            return SleevePose(center: .init(x: rect.minX + (CGFloat(i % 2) + 0.5) * edge,
                                            y: rect.minY + (CGFloat(i / 2) + 0.5) * edge),
                              edge: edge, angle: 0, fan: 0)
        }
    }
}

extension SleeveSlot {
    // When a preset shrinks the window, the old fan can be completely
    // outside the new viewport. Keep the whole group together at its edge.
    func fitted(to width: CGFloat) -> Self {
        let x = min(rect.minX, max(0, width - rect.width - LibraryListLayout.gutter))
        return Self(rect: rect.offsetBy(dx: x - rect.minX, dy: 0), landscape: landscape)
    }
}

struct CollectionArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    let tracks: [Track]
    let landscape: Bool
    let windowWidth: CGFloat
    @State private var lastFan: SleeveSlot?
    @State private var lastGrid: SleeveSlot?

    var body: some View {
        GeometryReader { proxy in
            let slot = SleeveSlot(rect: proxy.frame(in: .named("library")), landscape: landscape)
            let fan = landscape ? slot : lastFan?.fitted(to: windowWidth) ?? slot
            let grid = landscape ? lastGrid?.fitted(to: windowWidth) ?? slot : slot
            let spread = fan.poses(count: tracks.count)
            let square = grid.poses(count: tracks.count)
            let motion = reduced || phase == .background ? nil : Animation.timingCurve(0.35, 0, 0.15, 1, duration: 0.56)
            ZStack(alignment: .topLeading) {
                ForEach(tracks.indices, id: \.self) { i in
                    Cover(track: tracks[i], pixels: tracks.count == 4 ? 256 : 512)
                        .modifier(SleeveMotion(grid: square[i], fan: spread[i], origin: slot.rect.origin,
                                               index: i, count: tracks.count, progress: landscape ? 1 : 0))
                        .animation(motion, value: landscape)
                }
            }
            .frame(width: slot.rect.width, height: slot.rect.height)
            .animation(motion) { view in
                view.shadow(color: .black.opacity(landscape ? 0 : 0.3), radius: 15, y: 10)
            }
            .onChange(of: slot, initial: true) { _, next in
                guard !next.rect.isEmpty else { return }
                if next.landscape { lastFan = next } else { lastGrid = next }
            }
        }
        .allowsHitTesting(false)
    }
}

// Animate only the fan fraction. A resize can move the destination without
// restarting the clock, and a reversal continues from the presentation value.
private struct SleeveMotion: ViewModifier, Animatable {
    let grid: SleevePose
    let fan: SleevePose
    let origin: CGPoint
    let index: Int
    let count: Int
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let pose = grid.towards(fan, fraction: progress)
        // Keep the decoded image and its layout fixed throughout the flight.
        let edge: CGFloat = count == 4 ? 128 : 256
        let scale = max(0.001, pose.edge / edge)
        let shape = UnevenRoundedRectangle(cornerRadii: pose.corners(index, count: count, scale: scale), style: .continuous)
        content.frame(width: edge, height: edge)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.15 * pose.fan), lineWidth: 1 / scale))
            .scaleEffect(scale)
            .shadow(color: .black.opacity(0.25 * pose.fan), radius: 7, y: 5)
            .rotationEffect(.degrees(pose.angle))
            .libraryCue(.sleeve(index, pose.edge))
            .position(x: pose.center.x - origin.x, y: pose.center.y - origin.y)
    }
}

struct BannerEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let landscape: Bool
    let title: Bool
    let incoming: Bool

    func body(content: Content) -> some View {
        let entrance = Animation.easeOut(duration: 0.36).delay(title ? 0.155 : 0)
        content.animation(incoming || reduced ? nil : entrance) { view in
            view.opacity(incoming ? (title ? 0 : 0.4) : 1)
                .offset(y: incoming ? (title ? 8 : landscape ? 24 : -24) : 0)
        }
    }
}
