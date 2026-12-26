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

    func corners(_ index: Int, count: Int) -> RectangleCornerRadii {
        func radius(_ corner: Int) -> CGFloat {
            guard count == 4 else { return 12 }
            return 8 * fan + (index == corner ? 12 * (1 - fan) : 0)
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

struct CollectionArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    let tracks: [Track]
    let landscape: Bool
    @State private var flight: Flight?

    private struct Flight {
        let start: TimeInterval
        let poses: [SleevePose]
        func sample(_ index: Int, to target: SleevePose) -> SleevePose {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let t = FocusFrame.curve(min(1, max(0, elapsed / 0.56)), 0.35, 0, 0.15, 1)
            return poses[index].towards(target, fraction: t)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let slot = SleeveSlot(rect: proxy.frame(in: .named("library")), landscape: landscape)
            let targets = slot.poses(count: tracks.count)
            TimelineView(.animation(paused: flight == nil)) { _ in
                ZStack(alignment: .topLeading) {
                    ForEach(tracks.indices, id: \.self) { i in
                        let pose = flight?.sample(i, to: targets[i]) ?? targets[i]
                        let shape = UnevenRoundedRectangle(cornerRadii: pose.corners(i, count: tracks.count), style: .continuous)
                        Cover(track: tracks[i], pixels: tracks.count == 4 ? 256 : 512)
                            .frame(width: pose.edge, height: pose.edge)
                            .clipShape(shape)
                            .overlay(shape.strokeBorder(.white.opacity(0.15 * pose.fan)))
                            .shadow(color: .black.opacity(0.25 * pose.fan), radius: 7, y: 5)
                            .rotationEffect(.degrees(pose.angle))
                            .libraryCue(.sleeve(i, pose.edge))
                            .position(x: pose.center.x - slot.rect.minX, y: pose.center.y - slot.rect.minY)
                    }
                }
                .frame(width: slot.rect.width, height: slot.rect.height)
                .shadow(color: .black.opacity(!landscape && flight == nil ? 0.3 : 0), radius: 15, y: 10)
            }
            .onChange(of: slot) { old, next in
                guard old.landscape != next.landscape, !old.rect.isEmpty, !reduced, phase != .background else { return }
                // Reversing a live resize starts at the painted poses, not the
                // previous destinations. Other resizes only change the targets.
                var poses = old.poses(count: tracks.count)
                if let flight {
                    for i in poses.indices { poses[i] = flight.sample(i, to: poses[i]) }
                }
                flight = Flight(start: ProcessInfo.processInfo.systemUptime, poses: poses)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: reduced || phase == .background) { flight = nil }
        .task(id: flight?.start) {
            guard flight != nil else { return }
            try? await Task.sleep(for: .milliseconds(560))
            if !Task.isCancelled { flight = nil }
        }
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
