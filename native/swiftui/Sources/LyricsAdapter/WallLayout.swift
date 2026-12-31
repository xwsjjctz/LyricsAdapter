// SPDX-License-Identifier: GPL-3.0-only
// Adapted 2026-12-23 from xwsjjctz/LyricsAdapter@70a7380 by its contributors.
// Swift port with local band coordinates; see NOTICES.md for the original files.
import Foundation

/// Direct port of wallLayout.ts / wallPacker.ts. A band is a lazy scrolling
/// unit; tiles in a band are local coordinates, not absolute document offsets.
struct WallBand: Identifiable {
    struct Slot {
        var x, y, w, h: Int
        init(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
            self.x = x; self.y = y; self.w = w; self.h = h
        }
    }
    let id: Int  // first track index
    let slots: [Slot]
    let top: Int
    let height: Int

    private static let compact: [[Slot]] = [
        [], [.init(0,0,6,3)],
        [.init(0,0,4,4), .init(4,0,2,4)],
        [.init(0,0,4,2), .init(4,0,2,4), .init(0,2,4,2)],
        [.init(0,0,4,2), .init(4,0,2,2), .init(0,2,2,2), .init(2,2,4,2)],
        [.init(0,0,4,4), .init(4,0,2,4), .init(0,4,2,2), .init(2,4,2,2), .init(4,4,2,2)],
        [.init(0,0,4,2), .init(4,0,2,2), .init(0,2,2,4), .init(2,2,4,2), .init(2,4,2,2), .init(4,4,2,2)],
        [.init(0,0,2,2), .init(2,0,2,2), .init(4,0,2,4), .init(0,2,4,2),
         .init(0,4,4,4), .init(4,4,2,2), .init(4,6,2,2)]
    ]

    private static func hash(_ seed: Int) -> Double {
        var x = UInt32(truncatingIfNeeded: seed + 1) &* 0x9e3779b1
        x = (x ^ (x >> 16)) &* 0x85ebca6b
        x = (x ^ (x >> 13)) &* 0xc2b2ae35
        return Double(x ^ (x >> 16)) / 4_294_967_296
    }

    private static func block(_ width: Int, hero: Bool) -> [Slot] {
        if hero && width == 7 {
            return [.init(0,0,4,4), .init(4,0,3,3), .init(4,3,3,3), .init(0,4,2,2), .init(2,4,2,2)]
        }
        if hero {
            return [.init(0,0,4,4), .init(4,0,2,2), .init(4,2,2,2),
                    .init(0,4,2,2), .init(2,4,2,2), .init(4,4,2,2)]
        }
        if width == 6 { return [.init(0,0,3,3), .init(3,0,3,3), .init(0,3,3,3), .init(3,3,3,3)] }
        if width == 2 { return [.init(0,0,2,2), .init(0,2,2,2), .init(0,4,2,2)] }
        return [.init(0,0,width,3), .init(0,3,width,3)]
    }

    private static func wide(_ band: Int, columns: Int) -> [Slot] {
        let count = columns < 12 && band % 2 == 1 ? 0 : max(1, Int((Double(columns) / 11).rounded()))
        var heroes = (0..<count).map { hash(band * 31 + $0) < 0.5 ? 7 : 6 }
        if columns - heroes.reduce(0, +) == 1 { heroes[0] = 13 - heroes[0] }
        var left = columns - heroes.reduce(0, +)
        var blocks: [(width: Int, hero: Bool)] = []
        let choices = hash(band * 17 + 3) < 0.3 ? [4, 6, 3, 2] : [6, 3, 2]
        for width in choices {
            while left >= width && left - width != 1 {
                blocks.append((width, false))
                left -= width
                if width == 4 { break }
            }
        }
        let rotate = Int(hash(band * 7) * Double(blocks.count))
        blocks = Array(blocks.dropFirst(rotate)) + Array(blocks.prefix(rotate))
        for (index, width) in heroes.enumerated() {
            let fraction = (Double(index) + (band % 2 == 0 ? 0.2 : 0.7)) / Double(count)
            let position = Int((fraction * Double(blocks.count)).rounded()) + index
            blocks.insert((width, true), at: min(position, blocks.count))
        }
        var origin = 0
        var result: [Slot] = []
        for (index, item) in blocks.enumerated() {
            for var tile in block(item.width, hero: item.hero) {
                if hash(band * 101 + index) < 0.5 { tile.x = item.width - tile.x - tile.w }
                if hash(band * 211 + index) < 0.35 { tile.y = 6 - tile.y - tile.h }
                tile.x += origin
                result.append(tile)
            }
            origin += item.width
        }
        return result
    }

    static func pack(_ count: Int, columns: Int) -> [WallBand] {
        var bands: [WallBand] = []
        var start = 0
        while start < count {
            let remaining = count - start
            var slots: [Slot]
            if columns == 6 {
                slots = count == 1 ? [Slot(0,0,2,2)] : compact[min(remaining, 7)]
                if bands.count % 2 == 1 {
                    for i in slots.indices { slots[i].x = 6 - slots[i].x - slots[i].w }
                }
            } else {
                slots = wide(bands.count, columns: columns)
                if remaining < slots.count {
                    let big = remaining >= 3
                    slots = big ? [Slot(0,0,4,4)] : []
                    var x = big ? 4 : 0, y = 0
                    while slots.count < remaining {
                        if x + 2 > columns {
                            y += 2
                            x = big && y < 4 ? 4 : 0
                        }
                        slots.append(Slot(x,y,2,2))
                        x += 2
                    }
                }
            }
            slots.sort { ($0.y, $0.x) < ($1.y, $1.x) }
            let top = bands.last.map { $0.top + $0.height } ?? 0
            let height = slots.reduce(0) { max($0, $1.y + $1.h) }
            bands.append(WallBand(id: start, slots: slots, top: top, height: height))
            start += slots.count
        }
        return bands
    }
}
