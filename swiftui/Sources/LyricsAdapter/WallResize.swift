// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Keep both walls at their native sizes, centered on the window. Only the
/// playing occurrence may move between grids, even in a playlist with repeats.
final class WallResize {
    struct Tile: Identifiable {
        let id: Int
        let rect: CGRect
    }

    let source: CGSize
    let target: CGSize
    let songs: [Track]
    let tiles: [Tile]
    let current: Int?
    let landing: CGRect?

    init?(target: CGSize, songs: [Track], viewport: LibraryViewport, preferred: Track.ID?, selecting: Bool = false) {
        let old = viewport.metrics
        guard old.width > 0, old.height > 0, target.width > 0, target.height > 0,
              abs(old.width - target.width) > 1, !songs.isEmpty else { return nil }
        source = CGSize(width: old.width, height: old.height)
        self.target = target
        self.songs = songs
        let oldColumns = WallBand.columns(for: old.width)
        let oldBands = viewport.bands(songs.count, columns: oldColumns)
        let visible = WallBand.visible(in: oldBands, unit: old.width / CGFloat(oldColumns),
                                       offset: old.offset, height: old.height)
        guard !visible.isEmpty else { return nil }
        tiles = visible.map { Tile(id: $0.index, rect: $0.rect) }
        let active = preferred.flatMap { viewport.index(of: $0, in: songs) }
        current = active
        viewport.resizeAnchor = nil
        guard let active, visible.contains(where: { $0.index == active }) else {
            landing = nil
            return
        }
        let columns = WallBand.columns(for: target.width)
        let unit = target.width / CGFloat(columns)
        let bands = viewport.bands(songs.count, columns: columns)
        guard let last = bands.last else { return nil }
        let content = CGFloat(last.top + last.height) * unit + WallBand.controlsInset(selecting: selecting)
        let next = LibraryViewport.Metrics(width: target.width, height: target.height, content: content)
        // Keep the top pinned unless doing so would lose the visible song
        // when a wide band breaks into several narrow ones.
        if old.offset < 1, let top = WallBand.top(of: active, in: bands, unit: unit), top >= target.height {
            viewport.resizeAnchor = WallAnchor(songs: songs, bands: oldBands, viewport: old, preferredIndex: active)
        }
        let offset = viewport.resizedOffset(from: old, to: next, songs: songs, list: false, preferred: preferred) ?? 0
        landing = WallBand.visible(in: bands, unit: unit, offset: min(next.range, offset), height: next.height)
            .first { $0.index == active }?.rect
    }

    struct Frame {
        let plan: WallResize
        let blend: Double
        let outgoingDetails: Double
        let incomingDetails: Double
        let moving: Tile?

        init(_ plan: WallResize, width: CGFloat) {
            self.plan = plan
            // WindowPreset uses smoothstep. 20% and 80% of its duration
            // correspond to 10.4% and 89.6% of the distance. Width also runs
            // backwards on a reversal, so no second clock needs restarting.
            let p = Double((width - plan.source.width) / (plan.target.width - plan.source.width))
            let edge = 0.104
            outgoingDetails = 1 - LibraryFlight.curve(p / edge)
            incomingDetails = LibraryFlight.curve((p - (1 - edge)) / edge)
            let t = min(1, max(0, (p - edge) / (1 - 2 * edge)))
            blend = LibraryFlight.curve(t)
            guard t > 0, t < 1, let index = plan.current, let end = plan.landing,
                  let tile = plan.tiles.first(where: { $0.id == index }) else {
                moving = nil
                return
            }
            // The overlay lives in the destination scroll view's coordinates.
            let start = tile.rect.offsetBy(dx: (plan.target.width - plan.source.width) / 2,
                                           dy: (plan.target.height - plan.source.height) / 2)
            let travel = CGFloat(t * t * (3 - 2 * t))
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * travel }
            moving = Tile(id: index, rect: CGRect(x: mix(start.minX, end.minX), y: mix(start.minY, end.minY),
                                                  width: mix(start.width, end.width), height: mix(start.height, end.height)))
        }
    }
}

/// Reuse the real poster styling at both ends. The outgoing tiles never
/// reflow, and the incoming scroll view is already mounted at its final size.
struct ResizingWallCovers: View {
    let frame: WallResize.Frame
    let palette: CollectionPalette?

    var body: some View {
        let plan = frame.plan
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(plan.tiles) { tile in
                let rect = tile.rect
                WallPoster(track: plan.songs[tile.id], size: rect.size, gap: 0, palette: palette,
                           current: tile.id == plan.current, transitioning: true,
                           detailsOpacity: frame.outgoingDetails) {}
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .opacity(tile.id == frame.moving?.id ? 0 : 1)
            }
        }
        .frame(width: plan.source.width, height: plan.source.height)
        .clipped()
        .opacity(1 - frame.blend)
        .frame(width: plan.target.width, height: plan.target.height)
        .overlay {
            if let tile = frame.moving {
                Cover(track: plan.songs[tile.id], pixels: 896, posterSize: tile.rect.size)
                    .frame(width: tile.rect.width, height: tile.rect.height)
                    .position(x: tile.rect.midX, y: tile.rect.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
