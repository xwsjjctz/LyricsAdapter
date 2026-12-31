// SPDX-License-Identifier: GPL-3.0-only
// Native artwork layers share the focus aperture and color treatment.
import AppKit
import CoreImage
import SwiftUI

enum BackdropFade {
    static let duration: TimeInterval = 1.5

    static func progress(elapsed: TimeInterval) -> Double {
        min(1, max(0, elapsed / duration))
    }
}

struct FocusBackdrop: View {
    @Environment(Player.self) private var player

    let track: Track
    let visible: Bool
    var transitionOpacity: Double = 1

    var body: some View {
        let userOpacity = player.preferences.backdropOpacity ?? 1
        Group {
            if player.preferences.flowingBackdrop ?? true {
                if MelismaFocus.enabled {
                    // Keep the last Metal frame available for the window's restore
                    // animation. Removing the view here discards its textures.
                    if userOpacity > 0 {
                        MelismaBackdrop(track: track, visible: visible)
                    } else {
                        Color.black
                    }
                } else {
                    FlowingArtwork(track: track)
                }
            } else {
                GeometryReader { geo in
                    ClassicBackdrop(track: track, size: geo.size, radius: player.preferences.blur)
                }
            }
        }
        .opacity(userOpacity * transitionOpacity)
        .background {
            if userOpacity < 1 {
                Color.black.opacity(transitionOpacity)
            }
        }
        .overlay {
            LinearGradient(colors: [.black.opacity(0.30), .clear, .black.opacity(0.50)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(transitionOpacity * transitionOpacity)
        }
        .allowsHitTesting(false)
    }
}

/// Match the canvas backing-store budget, not the Retina window size. A cached
/// bitmap avoids applying a live full-window blur on every lyric animation frame.
struct BackdropPlan: Equatable {
    let size: CGSize
    let scale: CGFloat
    var width: Int { max(1, Int(size.width * scale)) }
    var height: Int { max(1, Int(size.height * scale)) }

    init(window: CGSize) {
        size = CGSize(width: window.width + 200, height: window.height + 200)
        scale = min(0.5, sqrt(512_000 / (size.width * size.height)))
    }
}

private actor BackdropRenderer {
    static let shared = BackdropRenderer()
    private let context = CIContext(options: [.cacheIntermediates: false,
                                             .workingColorSpace: NSNull()])

    func render(_ track: Track, plan: BackdropPlan, blur: CGFloat) async -> CGImage? {
        guard let image = await Artwork.shared.image(for: track, pixels: 256), !Task.isCancelled else { return nil }
        let dest = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        let factor = max(dest.width / CGFloat(image.width), dest.height / CGFloat(image.height))
        let scaled = CIImage(cgImage: image).transformed(by: .init(scaleX: factor, y: factor))
        let fitted = scaled.transformed(by: .init(translationX: dest.midX - scaled.extent.midX,
                                                   y: dest.midY - scaled.extent.midY))
        let blurred = fitted.cropped(to: dest).clampedToExtent()
            .applyingGaussianBlur(sigma: blur * plan.scale)
            .cropped(to: dest)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5])
        return context.createCGImage(blurred, from: dest)
    }
}

private struct ClassicBackdrop: View {
    let track: Track
    let size: CGSize
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var paintedID: Track.ID?
    @State private var previous: CGImage?
    @State private var current: CGImage?
    @State private var began: Double = 0

    var body: some View {
        let plan = BackdropPlan(window: size)
        ZStack {
            if let current {
                if let previous {
                    // Blend above a fully opaque base, not two fading layers.
                    surface(previous)
                    TimelineView(.animation) { _ in
                        surface(current).opacity(progress)
                    }
                } else {
                    surface(current)
                }
            } else {
                // First opening can precede Core Image initialization. Use
                // the bar thumbnail at 1/8 scale only until the bitmap is ready.
                Cover(track: track, pixels: 128)
                    .frame(width: plan.size.width / 8, height: plan.size.height / 8)
                    .blur(radius: radius / 8, opaque: true)
                    .saturation(1.5)
                    .scaleEffect(8)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay(.black.opacity(0.45))
        .compositingGroup()
        .task(id: "\(plan.width):\(plan.height):\(radius):\(track.artworkID)") {
            if paintedID == track.id { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled,
                  let next = await BackdropRenderer.shared.render(track, plan: plan, blur: radius),
                  !Task.isCancelled else { return }
            let fade = current != nil && paintedID != track.id && !reduceMotion
            previous = fade ? snapshot() : nil
            current = next
            paintedID = track.id
            began = ProcessInfo.processInfo.systemUptime
            guard fade else { return }
            try? await Task.sleep(for: .seconds(BackdropFade.duration))
            if !Task.isCancelled { previous = nil }
        }
    }

    private var progress: Double {
        BackdropFade.progress(elapsed: ProcessInfo.processInfo.systemUptime - began)
    }

    /// A third track can interrupt the blend. Bake the visible
    /// mixture only then, without retaining a growing stack of old covers.
    private func snapshot() -> CGImage? {
        guard let previous, let current, progress < 1,
              let context = CGContext(data: nil, width: current.width, height: current.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return current }
        let rect = CGRect(x: 0, y: 0, width: current.width, height: current.height)
        context.draw(previous, in: rect)
        context.setAlpha(progress)
        context.draw(current, in: rect)
        return context.makeImage() ?? current
    }

    private func surface(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable()
            .frame(width: size.width + 200, height: size.height + 200)
    }
}

/// Cover-sampled tint used to morph the expanding liquid glass toward the
/// track's artwork atmosphere before the opaque backdrop finishes settling.
struct CoverTint: Equatable, Sendable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    let luminance: Double

    static let fallback = Self(red: 0.12, green: 0.12, blue: 0.15, luminance: 0.12)

    func controlScheme(portrait: Bool, opacity: Double, flowing: Bool) -> ColorScheme {
        // Only the landscape glass panel adapts to the artwork.
        guard !portrait else { return .dark }
        // The classic artwork has an additional 45% black overlay.
        let brightness = luminance * opacity * (flowing ? 1 : 0.55)
        return brightness >= 0.5 ? .light : .dark
    }

    static func sample(_ image: CGImage) -> Self {
        let side = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return .fallback }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var buckets = Array(repeating: (w: 0.0, r: 0.0, g: 0.0, b: 0.0), count: 12)
        var avgR = 0.0, avgG = 0.0, avgB = 0.0, avgW = 0.0
        for i in stride(from: 0, to: side * side * 4, by: 4) where pixels[i + 3] >= 128 {
            let a = Double(pixels[i + 3])
            let r = Double(pixels[i]) / a
            let g = Double(pixels[i + 1]) / a
            let b = Double(pixels[i + 2]) / a
            avgR += r; avgG += g; avgB += b; avgW += 1
            let high = max(r, g, b), delta = high - min(r, g, b)
            guard high >= 0.12, delta / high >= 0.18 else { continue }
            let sector = high == r ? (g - b) / delta : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4
            let hue = (sector + 6).truncatingRemainder(dividingBy: 6)
            let index = Int(hue * 2) % 12
            let weight = (delta / high) * sqrt(high)
            buckets[index].w += weight
            buckets[index].r += r * weight
            buckets[index].g += g * weight
            buckets[index].b += b * weight
        }
        let best = buckets.max(by: { $0.w < $1.w })
        let r0, g0, b0: Double
        if let best, best.w > 0 {
            r0 = best.r / best.w; g0 = best.g / best.w; b0 = best.b / best.w
        } else if avgW > 0 {
            r0 = avgR / avgW; g0 = avgG / avgW; b0 = avgB / avgW
        } else {
            return .fallback
        }
        let luma = 0.2126 * r0 + 0.7152 * g0 + 0.0722 * b0
        let boost = 1.45
        let r = min(1, max(0, luma + (r0 - luma) * boost))
        let g = min(1, max(0, luma + (g0 - luma) * boost))
        let b = min(1, max(0, luma + (b0 - luma) * boost))
        // Use the mean including neutrals, not the saturated hue chosen for glass.
        // Match electron/ipc/focusGlassHandlers.ts without a second image read.
        let average = (0.1424 * (avgR + avgB) + 0.7152 * avgG) / avgW
        return Self(red: r, green: g, blue: b, luminance: average)
    }

    func blended(fromDark dark: Bool, progress t: CGFloat) -> NSColor {
        let p = min(1, max(0, t))
        let base: CGFloat = dark ? 0 : 1
        let alpha: CGFloat = 0.30 + 0.12 * p
        return NSColor(
            srgbRed: base + (red - base) * p,
            green: base + (green - base) * p,
            blue: base + (blue - base) * p,
            alpha: alpha
        )
    }
}

private struct FlowingArtwork: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let track: Track
    @State private var sampled: (id: Track.ID, colors: [Color])?
    @State private var previous: [Color]?
    @State private var began: TimeInterval = 0

    var body: some View {
        // The mesh follows playback. Its separate fade clock runs only during
        // an artwork change, including while the player is paused.
        let animate = !reduceMotion && scenePhase == .active
        let phase = animate ? Float(player.clock.time * 0.36) : 0
        let beat = animate ? Float(player.clock.level * 0.05) : 0
        let x = 0.5 + (0.20 + beat) * sin(phase)
        let y = 0.5 + (0.18 + beat) * cos(phase * 0.83)
        let points: [SIMD2<Float>] = [
            [0, 0], [y, 0], [1, 0],
            [0, x], [x, y], [1, 1 - x],
            [0, 1], [1 - y, 1], [1, 1]
        ]
        return TimelineView(.animation(paused: previous == nil || !animate)) { _ in
            MeshGradient(width: 3, height: 3, points: points, colors: activeColors)
        }
        .saturation(1.6)
        .task(id: track.artworkID) {
            let artwork: CGImage?
            if let cached = cachedArtwork {
                artwork = cached
            } else {
                artwork = await Artwork.shared.image(for: track, pixels: 256)
            }
            guard !Task.isCancelled, let artwork, let colors = Self.sampleMesh(artwork) else { return }
            let fade = sampled != nil && sampled?.id != track.id && !reduceMotion
            previous = fade ? activeColors : nil
            sampled = (track.id, colors)
            began = ProcessInfo.processInfo.systemUptime
        }
        .task(id: began) {
            guard previous != nil else { return }
            try? await Task.sleep(for: .seconds(BackdropFade.duration))
            if !Task.isCancelled { previous = nil }
        }
    }

    private var cachedArtwork: CGImage? {
        Artwork.shared.cached(track, pixels: 256)
            ?? Artwork.shared.cached(track, pixels: 512)
            ?? Artwork.shared.cached(track, pixels: 128)
    }

    private var activeColors: [Color] {
        guard let sampled else {
            return cachedArtwork.flatMap(Self.sampleMesh) ?? Array(repeating: Color(white: 0.15), count: 9)
        }
        guard let previous, !reduceMotion else { return sampled.colors }
        let progress = BackdropFade.progress(elapsed: ProcessInfo.processInfo.systemUptime - began)
        return zip(previous, sampled.colors).map { from, to in from.mix(with: to, by: progress) }
    }

    private static func sampleMesh(_ artwork: CGImage) -> [Color]? {
        // Downsample once per song, not once per frame.
        var pixels = [UInt8](repeating: 0, count: 36)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 3, height: 3,
                bitsPerComponent: 8, bytesPerRow: 12, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: 3, height: 3))
            return true
        }
        guard rendered else { return nil }
        return stride(from: 0, to: pixels.count, by: 4).map { i in
            Color(red: Double(pixels[i]) / 255, green: Double(pixels[i + 1]) / 255,
                  blue: Double(pixels[i + 2]) / 255)
        }
    }
}
