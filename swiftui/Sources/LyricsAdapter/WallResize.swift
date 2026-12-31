// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import QuartzCore

/// The scroll view lays out the destination once. Only the covers that were
/// on screen before the resize need to travel over it during the window zoom.
final class WallResize {
    struct Tile {
        let image: CGImage
        let from: CGRect
        let to: CGRect?
    }

    static let handoff: CGFloat = 0.9
    let source: CGSize
    let target: CGSize
    let songs: [Track]
    let tiles: [Tile]
    private let fullyCached: Bool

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
        let columns = WallBand.columns(for: target.width)
        let unit = target.width / CGFloat(columns)
        let bands = viewport.bands(songs.count, columns: columns)
        guard let last = bands.last else { return nil }
        let content = CGFloat(last.top + last.height) * unit + WallBand.controlsInset(selecting: selecting)
        let next = LibraryViewport.Metrics(width: target.width, height: target.height, content: content)
        let offset = viewport.resizedOffset(from: old, to: next, songs: songs, list: false, preferred: preferred) ?? 0
        let landing = WallBand.visible(in: bands, unit: unit, offset: min(next.range, offset), height: next.height)
        // An index identifies an occurrence even in playlists with repeats.
        let destinations = Dictionary(uniqueKeysWithValues: landing.map { ($0.index, $0.rect) })
        let captured: [Tile] = visible.compactMap { item in
            let song = songs[item.index]
            guard let image = Artwork.shared.cached(song, pixels: 896)
                ?? Artwork.shared.cached(song, pixels: 512)
                ?? Artwork.shared.cached(song, pixels: 128) else { return nil }
            return Tile(image: image, from: item.rect, to: destinations[item.index])
        }
        tiles = captured
        fullyCached = !captured.isEmpty && captured.count == visible.count
    }

    func progress(at width: CGFloat) -> CGFloat {
        min(1, max(0, (width - source.width) / (target.width - source.width)))
    }

    func scale(in size: CGSize) -> CGFloat {
        max(1, max(size.width / target.width, size.height / target.height))
    }

    // Reveal the live wall only near landing. Its oversized labels would
    // otherwise show through gaps between moving covers. Keep uncached tiles
    // visible if the snapshot could not capture the whole viewport.
    func backdropOpacity(at width: CGFloat) -> Double {
        guard !tiles.isEmpty else { return 1 }
        let t = (progress(at: width) - 0.55) / (Self.handoff - 0.55)
        return max(fullyCached ? 0 : 0.25, LibraryFlight.curve(t))
    }

    // The destination wall is centered and scaled to cover the window.
    // Meet it before fading out so the same image never dissolves at two sizes.
    func frame(from start: CGRect, to end: CGRect, in size: CGSize) -> CGRect {
        // Width already eases with the window. A second ease towards the
        // initially oversized backdrop would send covers past their targets.
        let blend = min(1, progress(at: size.width) / Self.handoff)
        let landing = blend == 1 ? size : CGSize(
            width: source.width + (target.width - source.width) * Self.handoff,
            height: source.height + (target.height - source.height) * Self.handoff)
        let zoom = scale(in: landing)
        let x = landing.width / 2 + (end.minX - target.width / 2) * zoom
        let y = landing.height / 2 + (end.minY - target.height / 2) * zoom
        return CGRect(x: start.minX + (x - start.minX) * blend,
                      y: start.minY + (y - start.minY) * blend,
                      width: start.width + (end.width * zoom - start.width) * blend,
                      height: start.height + (end.height * zoom - start.height) * blend)
    }
}

/// Upload each cached cover once. During the resize, Core Animation only
/// needs a new rectangle and opacity for each visible tile.
struct ResizingWallCovers: NSViewRepresentable {
    let resize: WallResize
    let size: CGSize

    final class CoverView: NSView {
        private var plan: WallResize?
        private var covers: [CALayer] = []
        private var lastSize = CGSize.zero

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func present(_ resize: WallResize, in size: CGSize) {
            guard plan !== resize || lastSize != size else { return }
            lastSize = size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            if plan !== resize {
                plan = resize
                covers = resize.tiles.map { tile in
                    let cover = CALayer()
                    cover.contents = tile.image
                    cover.contentsGravity = .resizeAspectFill
                    cover.masksToBounds = true
                    return cover
                }
                layer?.sublayers = covers
            }
            let bounds = CGRect(origin: .zero, size: size)
            let t = resize.progress(at: size.width)
            for (tile, cover) in zip(resize.tiles, covers) {
                let rect: CGRect
                let opacity: CGFloat
                if let end = tile.to {
                    rect = resize.frame(from: tile.from, to: end, in: size)
                    opacity = min(1, (1 - t) / (1 - WallResize.handoff))
                } else {
                    rect = tile.from.offsetBy(dx: (size.width - resize.source.width) / 2, dy: 0)
                    opacity = max(0, 1 - t * 1.6)
                }
                cover.isHidden = opacity <= 0 || !rect.intersects(bounds)
                if !cover.isHidden {
                    cover.frame = rect
                    cover.opacity = Float(opacity)
                }
            }
        }
    }

    func makeNSView(context: Context) -> CoverView {
        let view = CoverView(frame: .zero)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = true
        view.layer = root
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: CoverView, context: Context) {
        view.present(resize, in: size)
    }
}
