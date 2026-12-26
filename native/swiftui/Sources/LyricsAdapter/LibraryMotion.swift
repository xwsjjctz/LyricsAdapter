// SPDX-License-Identifier: GPL-3.0-only
// Adapted from src/components/library/useLibraryLayoutTransition.ts. See NOTICES.md.
import SwiftUI

/// Keep scrolling out of TrackBrowser's observation scope. Only the thumb reads
/// the live metrics; a layout switch takes one snapshot of each viewport.
@Observable final class LibraryViewport {
    struct Metrics: Equatable {
        var offset: CGFloat = 0
        var height: CGFloat = 0
        var content: CGFloat = 0
        var range: CGFloat { max(0, content - height) }
        var thumb: CGFloat { min(height, max(24, height * height / max(1, content))) }
        var travel: CGFloat { max(1, height - thumb) }
    }
    var metrics = Metrics()
    var scrolling = false
    var hovered = false
    @ObservationIgnored var frame = CGRect.zero

    // Band packing depends on count and columns, not the scroll position, the
    // playing song, the window height or the actual identities in those slots.
    @ObservationIgnored private var packed: (count: Int, columns: Int, bands: [WallBand])?
    func bands(_ count: Int, columns: Int) -> [WallBand] {
        if let packed, packed.count == count, packed.columns == columns { return packed.bands }
        let bands = WallBand.pack(count, columns: columns)
        packed = (count, columns, bands)
        return bands
    }

    func visible(_ tracks: [Track], list: Bool) -> [LibraryTile] {
        let offset = metrics.offset
        guard !frame.isEmpty, !tracks.isEmpty else { return [] }
        var result: [LibraryTile] = []
        if list {
            let height = LibraryListLayout.rowHeight, edge = LibraryListLayout.cover
            let first = max(0, Int(offset / height))
            let end = min(tracks.count, Int(ceil((offset + frame.height) / height)))
            guard first < end else { return [] }
            for index in first..<end {
                let rect = CGRect(x: frame.minX + LibraryListLayout.gutter + LibraryListLayout.rowPadding,
                                  y: frame.minY + CGFloat(index) * height - offset + (height - edge) / 2,
                                  width: edge, height: edge)
                if rect.intersects(frame) { result.append(LibraryTile(id: tracks[index].id, rect: rect)) }
            }
        } else {
            let columns = WallBand.columns(for: frame.width)
            let unit = frame.width / CGFloat(columns)
            var top = frame.minY - offset
            for band in bands(tracks.count, columns: columns) {
                if top >= frame.maxY { break }
                let height = CGFloat(band.height) * unit
                if top + height > frame.minY {
                    for (i, slot) in band.slots.enumerated() {
                        let rect = CGRect(x: frame.minX + CGFloat(slot.x) * unit, y: top + CGFloat(slot.y) * unit,
                                          width: CGFloat(slot.w) * unit, height: CGFloat(slot.h) * unit)
                        if rect.intersects(frame) { result.append(LibraryTile(id: tracks[band.id + i].id, rect: rect)) }
                    }
                }
                top += height
            }
        }
        return result
    }
}

extension WallBand {
    static func columns(for width: CGFloat) -> Int { width < 720 ? 6 : max(8, Int((width / 200).rounded()) * 2) }

    static func top(of index: Int, in bands: [Self], unit: CGFloat) -> CGFloat? {
        var y = 0
        for band in bands {
            if band.slots.indices.contains(index - band.id) {
                return CGFloat(y + band.slots[index - band.id].y) * unit
            }
            y += band.height
        }
        return nil
    }
}

struct LibraryTile {
    let id: Track.ID
    let rect: CGRect
}

/// All cues use a single clock in seconds. Reversing that clock reverses both
/// the stagger and the thumbnail handoff, rather than just reversing each tile.
struct LibraryFlight {
    static let travel = 0.758, stagger = 0.022
    struct Pair {
        let poster: CGRect
        let row: CGRect?
        let delay: Double
        let drift: CGFloat

        func progress(at time: Double) -> Double {
            LibraryFlight.curve((time - delay) / LibraryFlight.travel)
        }

        /// Return a uniform scale and the mask *before* scaling, so the
        /// short edge stays uncropped even for a panoramic source image.
        func geometry(to row: CGRect, at time: Double) -> (scale: CGFloat, mask: CGSize, offset: CGSize, radius: CGFloat) {
            let t = progress(at: time)
            let side = min(poster.width, poster.height)
            let scale = 1 + (row.width / side - 1) * t
            let mask = CGSize(width: poster.width + (side - poster.width) * t,
                              height: poster.height + (side - poster.height) * t)
            let offset = CGSize(width: (row.midX - poster.midX) * t, height: (row.midY - poster.midY) * t)
            return (scale, mask, offset, t * 6 / scale)
        }
    }
    let pairs: [Track.ID: Pair]
    let duration: Double
    var time: Double

    init(wall: [LibraryTile], rows: [LibraryTile], top: CGFloat, toList: Bool) {
        // A legacy playlist can reference the same local song more than once.
        let rowByID = Dictionary(rows.map { ($0.id, $0.rect) }, uniquingKeysWith: { first, _ in first })
        let last = min(1 - Self.travel, Double(max(0, wall.count - 1)) * Self.stagger)
        var pairs: [Track.ID: Pair] = [:]
        for (index, tile) in wall.enumerated() {
            let row = rowByID[tile.id]
            let drift: CGFloat = row.map { min(32, max($0.minY - top < 32 ? 0 : -32, tile.rect.minY - $0.minY)) } ?? 0
            pairs[tile.id] = Pair(poster: tile.rect, row: row, delay: min(last, Double(index) * Self.stagger), drift: drift)
        }
        self.pairs = pairs
        duration = Self.travel + last
        time = toList ? 0 : duration
    }

    static func curve(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * t * (10 + t * (-15 + 6 * t))
    }
}

extension EnvironmentValues {
    @Entry var libraryFlight: LibraryFlight?
}

/// Expand the source image before clipping. A wide poster must reveal its
/// top and bottom on the way to a square row thumbnail (and vice versa).
struct PosterCrop: ViewModifier {
    @Environment(\.libraryFlight) private var flight
    let id: Track.ID
    let box: CGSize
    let image: CGSize

    func body(content: Content) -> some View {
        let fit = max(box.width / image.width, box.height / image.height)
        let painted = min(image.width, image.height) * fit
        let ratio = min(box.width, box.height) / max(1, painted)
        content.frame(width: image.width * fit, height: image.height * fit)
            .modifier(Zoom(time: flight?.time ?? 0, pair: flight?.pairs[id], ratio: ratio))
            .frame(width: box.width, height: box.height)
    }

    private struct Zoom: ViewModifier, Animatable {
        var time: Double
        let pair: LibraryFlight.Pair?
        let ratio: CGFloat
        var animatableData: Double {
            get { time }
            set { time = newValue }
        }
        func body(content: Content) -> some View {
            let t = pair?.row == nil ? 0 : pair?.progress(at: time) ?? 0
            content.scaleEffect(1 + t * (ratio - 1))
        }
    }
}

enum LibraryCue {
    case poster(Track.ID), label(Track.ID), row(Track.ID), thumbnail(Track.ID)
    case surface, sidebar, header, sleeve(Int, CGFloat)
}

extension View {
    func libraryCue(_ cue: LibraryCue) -> some View { modifier(FlightEffect(cue: cue)) }
}

private struct FlightEffect: ViewModifier {
    @Environment(\.libraryFlight) private var flight
    let cue: LibraryCue

    @ViewBuilder func body(content: Content) -> some View {
        if let flight {
            content.modifier(FlightFrame(cue: cue, plan: flight, time: flight.time))
        } else {
            content
        }
    }
}

private struct FlightFrame: ViewModifier, Animatable {
    let cue: LibraryCue
    let plan: LibraryFlight
    var time: Double
    var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    private func ease(_ start: Double, _ span: Double) -> Double { LibraryFlight.curve((time - start) / span) }

    @ViewBuilder func body(content: Content) -> some View {
        let total = plan.duration, travel = LibraryFlight.travel
        switch cue {
        case .surface: content.opacity(ease(0, 380 / 2280.0))
        case .header: content.opacity(ease(total * 0.27, total * 0.59))
        case .sidebar:
            let t = ease(total * 0.26, total * 0.5)
            content.opacity(t).offset(x: -18 * (1 - t))
        case let .sleeve(i, edge):
            let t = ease(total * 0.28 + Double(i) * LibraryFlight.stagger, total * 0.54)
            content.scaleEffect(0.83 + 0.17 * t)
                .offset(x: (1.5 - CGFloat(i)) * 0.6 * edge * (1 - t), y: 0.12 * edge * (1 - t))
        case .row(let id):
            if let pair = plan.pairs[id], pair.row != nil {
                let t = pair.progress(at: time)
                content.offset(y: pair.drift * (1 - t)).opacity(LibraryFlight.curve((t - 0.53) / 0.47))
            } else { content.opacity(ease(total * 0.62, total * 0.32)) }
        case .thumbnail(let id):
            if let pair = plan.pairs[id], pair.row != nil {
                content.opacity(ease(pair.delay + travel - 195 / 2280.0, 80 / 2280.0))
            } else { content }
        case .label(let id):
            if let pair = plan.pairs[id], pair.row != nil {
                content.opacity(1 - LibraryFlight.curve(pair.progress(at: time) * 1.72))
            } else { content }
        case .poster(let id):
            if let pair = plan.pairs[id] {
                if let row = pair.row {
                    let pose = pair.geometry(to: row, at: time)
                    content.mask {
                        RoundedRectangle(cornerRadius: pose.radius, style: .continuous)
                            .frame(width: pose.mask.width, height: pose.mask.height)
                    }
                    .scaleEffect(pose.scale)
                    .offset(pose.offset)
                    .opacity(1 - ease(pair.delay + travel - 115 / 2280.0, 115 / 2280.0))
                } else {
                    let t = ease(pair.delay + 0.14 * travel, 0.64 * travel)
                    content.scaleEffect(1 - 0.2 * t).opacity(1 - t)
                }
            } else { content.opacity(0) }
        }
    }
}
