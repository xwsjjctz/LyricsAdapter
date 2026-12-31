// SPDX-License-Identifier: GPL-3.0-only
// Adapted 2026-12-23 from xwsjjctz/LyricsAdapter@70a7380 by its contributors.
// Swift port with local band coordinates; see NOTICES.md for the original files.
import Foundation

/// A lazy scrolling band stores tile positions in local grid units.
struct WallBand: Identifiable, Equatable {
    struct Slot: Equatable {
        var x, y, w, h: Int
        var gap: CGFloat = 0
        init(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
            self.x = x; self.y = y; self.w = w; self.h = h
        }

        /// Drawing, hit areas, flight endpoints and resize snapshots use the same inset.
        func rect(unit: CGFloat) -> CGRect {
            guard unit > gap else { return .zero }
            return CGRect(x: CGFloat(x) * unit, y: CGFloat(y) * unit,
                          width: CGFloat(w) * unit, height: CGFloat(h) * unit)
                .insetBy(dx: gap / 2, dy: gap / 2)
        }
    }
    let id: Int  // first track index
    let slots: [Slot]
    let top: Int
    let height: Int

    static func controlsInset(selecting: Bool) -> CGFloat { selecting ? 150 : 90 }

    // One six-column panel in portrait, two on a laptop. Intermediate widths
    // get a narrow strip of sleeves instead of stretching the main pictures.
    static func columns(for width: CGFloat) -> Int {
        max(6, Int((width / 300).rounded()) * 3)
    }

    // Each full panel can give any of its five songs a four-cell square.
    // Keep the panel footprint constant so expanding never moves other bands.
    private static let panels: [[Slot]] = [
        [.init(0,0,4,4), .init(4,0,2,2), .init(4,2,2,2), .init(0,4,3,2), .init(3,4,3,2)],
        [.init(0,0,3,3), .init(3,0,3,3), .init(0,3,2,3), .init(2,3,2,3), .init(4,3,2,3)],
        [.init(0,0,2,2), .init(2,0,2,2), .init(4,0,2,2), .init(0,2,3,4), .init(3,2,3,4)],
        [.init(0,0,4,3), .init(4,0,2,3), .init(0,3,2,3), .init(2,3,2,3), .init(4,3,2,3)]
    ]

    private static func panel(_ number: Int, count: Int) -> [Slot] {
        switch count {
        case 1: return [.init(0,0,6,4)]
        case 2: return [.init(0,0,3,3), .init(3,0,3,3)]
        case 3: return [.init(0,0,4,4), .init(4,0,2,2), .init(4,2,2,2)]
        case 4: return [.init(0,0,3,3), .init(3,0,3,3), .init(0,3,3,3), .init(3,3,3,3)]
        default:
            return panels[number % panels.count].map { slot in
                var tile = slot
                if number % 3 == 2 { tile.x = 6 - tile.x - tile.w }
                if number % 5 >= 3 { tile.y = 6 - tile.y - tile.h }
                return tile
            }
        }
    }

    static func pack(_ count: Int, columns: Int) -> [WallBand] {
        precondition(columns >= 6 && columns.isMultiple(of: 3))
        var bands: [WallBand] = []
        var start = 0
        let gap: CGFloat = columns == 6 ? 3 : 5
        while start < count {
            var slots: [Slot] = []
            for x in stride(from: 0, to: columns, by: 6) {
                let left = count - start - slots.count
                guard left > 0 else { break }
                let group: [Slot]
                if columns - x == 3 {
                    let height = left < 3 ? 3 : 2
                    group = (0..<min(left, 3)).map { Slot(0, $0 * height, 3, height) }
                } else {
                    group = panel(bands.count * 3 + x / 6, count: min(5, left))
                }
                for var tile in group {
                    tile.x += x
                    tile.gap = gap
                    slots.append(tile)
                }
            }
            slots.sort { ($0.y, $0.x) < ($1.y, $1.x) }
            let height = slots.reduce(0) { max($0, $1.y + $1.h) }
            bands.append(WallBand(id: start, slots: slots, top: bands.count * 6, height: height))
            start += slots.count
        }
        return bands
    }

    /// Keep each occurrence's array index, even when a playlist repeats a song.
    /// Pick the closest corner for the enlarged artwork and let its neighbours
    /// occupy the remaining rectangles in reading order.
    static func expanding(_ index: Int, in bands: [WallBand]) -> [WallBand] {
        guard let first = bands.first, !first.slots.isEmpty, index >= 0 else { return bands }
        // All bands except the tail have the same capacity.
        let n = index / first.slots.count
        guard bands.indices.contains(n) else { return bands }
        let band = bands[n], i = index - band.id
        var slots = band.slots
        guard slots.indices.contains(i) else { return bands }
        let active = slots[i]
        let origin = active.x / 6 * 6
        let members = slots.indices.filter { slots[$0].x / 6 == active.x / 6 }
        let template: [Slot]
        switch members.count {
        case 5: template = panels[0]
        case 4: template = [.init(0,0,4,4), .init(4,0,2,4), .init(0,4,3,2), .init(3,4,3,2)]
        case 3 where active.w == 3:
            template = [.init(0,0,3,3), .init(0,3,3,2), .init(0,5,3,1)]
        case 3: template = panel(0, count: 3)
        default: return bands
        }
        let width = template.reduce(0) { max($0, $1.x + $1.w) }
        let height = template.reduce(0) { max($0, $1.y + $1.h) }
        let positions = template.map { slot in
            var tile = slot
            if active.x - origin + active.w / 2 >= width / 2 { tile.x = width - tile.x - tile.w }
            if active.y + active.h / 2 >= height / 2 { tile.y = height - tile.y - tile.h }
            tile.x += origin
            tile.gap = active.gap
            return tile
        }
        slots[i] = positions[0]
        let rest = positions.dropFirst().sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        for (j, slot) in zip(members.filter({ $0 != i }), rest) { slots[j] = slot }
        var result = bands
        result[n] = WallBand(id: band.id, slots: slots, top: band.top, height: band.height)
        return result
    }
}
