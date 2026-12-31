// SPDX-License-Identifier: GPL-3.0-only
// First two hues of src/services/covers/coverPalette.ts, sampled on the artwork
// actor from the same 128px thumbnail as the list. No full-size background blur.
import SwiftUI

struct CollectionPalette: Sendable {
    let main: Double
    let secondary: Double

    static func sample(_ image: CGImage) -> Self? {
        let size = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        var buckets = Array(repeating: (weight: 0.0, x: 0.0, y: 0.0), count: 12)
        for i in stride(from: 0, to: size * size * 4, by: 4) where pixels[i + 3] >= 128 {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            let high = max(r, g, b), delta = high - min(r, g, b)
            let value = high / Double(pixels[i + 3])
            guard value >= 0.12, delta / high >= 0.18 else { continue }
            let sector = high == r ? (g - b) / delta : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4
            let hue = (sector + 6).truncatingRemainder(dividingBy: 6)
            let weight = delta / high * sqrt(value)
            let index = Int(hue * 2) % 12
            buckets[index].weight += weight
            buckets[index].x += cos(hue * .pi / 3) * weight
            buckets[index].y += sin(hue * .pi / 3) * weight
        }
        let ranked = buckets.sorted { $0.weight > $1.weight }
        guard ranked[0].weight > 0 else { return nil }
        let hues = ranked.prefix(2).map { atan2($0.y, $0.x) * 180 / .pi }
        let other = ranked[1].weight >= ranked[0].weight * 0.12 ? hues[1] : hues[0] + 28
        return Self(main: hues[0], secondary: other)
    }

    static func color(_ degrees: Double) -> Color {
        // hsl(hue 88% 64%) converted to SwiftUI's hue/saturation/brightness.
        let hue = (degrees.rounded() + 360).truncatingRemainder(dividingBy: 360)
        return Color(hue: hue / 360, saturation: 0.6336 / 0.9568, brightness: 0.9568)
    }
}

private extension Artwork {
    func palette(for track: Track) async -> CollectionPalette? {
        guard track.url.isFileURL || track.artworkURL != nil || track.embeddedCover != nil,
              let image = await image(for: track, pixels: 128), !Task.isCancelled else { return nil }
        return CollectionPalette.sample(image)
    }
}

struct CollectionTint: View {
    @Environment(\.libraryColors) private var colors
    let track: Track
    @State private var palette: CollectionPalette?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            glow(palette?.secondary)
                .frame(width: size.width * 1.16, height: size.height * 1.84)
                .position(x: size.width * 0.04, y: 0)
            glow(palette?.main)
                .frame(width: size.width * 1.44, height: size.height * 1.96)
                .position(x: size.width * 0.95, y: 0)
        }
        .clipped().opacity(0.13).allowsHitTesting(false)
        .task(id: track.artworkID) {
            palette = nil
            let next = await Artwork.shared.palette(for: track)
            if !Task.isCancelled { palette = next }
        }
    }

    private func glow(_ hue: Double?) -> some View {
        let color = hue.map(CollectionPalette.color) ?? colors.accent
        return Rectangle().fill(EllipticalGradient(colors: [color, color.opacity(0)]))
    }
}
