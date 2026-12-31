// SPDX-License-Identifier: GPL-3.0-only
// Adapted from src/components/library/useLibraryLayoutTransition.ts. See NOTICES.md.
import SwiftUI

/// Keep live scroll metrics out of TrackBrowser's observation scope.
@Observable final class LibraryViewport {
    struct Metrics: Equatable {
        var offset: CGFloat = 0
        var width: CGFloat = 0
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
    @ObservationIgnored var resizeAnchor: WallAnchor?

    // Keep the tapped occurrence when a legacy playlist repeats a track.
    var expandedPoster: Int? {
        didSet {
            currentIndex = expandedPoster
            resizeAnchor = nil
            expanded = nil
        }
    }

    // Window resizing can invalidate the surrounding layout many times.
    // Validate the hint against the live array after filtering or reordering.
    @ObservationIgnored private var currentIndex: Int?
    func index(of id: Track.ID, in songs: [Track]) -> Int? {
        if let currentIndex, songs.indices.contains(currentIndex), songs[currentIndex].id == id {
            return currentIndex
        }
        currentIndex = songs.firstIndex { $0.id == id }
        return currentIndex
    }

    // Band packing depends on count and columns, not the scroll position, the
    // playing song, the window height or the actual identities in those slots.
    @ObservationIgnored private var packed: [(count: Int, columns: Int, bands: [WallBand])] = []
    @ObservationIgnored private var expanded: (count: Int, columns: Int, index: Int, bands: [WallBand])?

    func bands(_ count: Int, columns: Int) -> [WallBand] {
        let base = baseBands(count, columns: columns)
        guard let expandedPoster else { return base }
        if let expanded, expanded.count == count, expanded.columns == columns, expanded.index == expandedPoster {
            return expanded.bands
        }
        let result = WallBand.expanding(expandedPoster, in: base)
        expanded = (count, columns, expandedPoster, result)
        return result
    }

    private func baseBands(_ count: Int, columns: Int) -> [WallBand] {
        // Keep both ends of a preset switch. Measuring the outgoing wall
        // must not evict the layout the incoming scroll view just prepared.
        if let hit = packed.first(where: { $0.count == count && $0.columns == columns }) { return hit.bands }
        let bands = WallBand.pack(count, columns: columns)
        packed.removeAll { $0.count != count }
        if packed.count == 2 { packed.removeFirst() }
        packed.append((count, columns, bands))
        return bands
    }

    func resizedOffset(from old: Metrics, to next: Metrics, songs: [Track], list: Bool,
                       preferred: Track.ID?) -> CGFloat? {
        // A fixed-height list keeps the pixel within its first row even
        // when the header or sidebar changes the size of its viewport.
        if list { return min(old.offset, next.range) }
        if let anchor = resizeAnchor,
           !songs.indices.contains(anchor.index) || songs[anchor.index].id != anchor.id {
            resizeAnchor = nil
        }
        if resizeAnchor == nil {
            guard old.offset >= 1 else { return 0 }
            let previous = bands(songs.count, columns: WallBand.columns(for: old.width))
            let preferredIndex = preferred.flatMap { index(of: $0, in: songs) }
            resizeAnchor = WallAnchor(songs: songs, bands: previous, viewport: old, preferredIndex: preferredIndex)
        }
        let columns = WallBand.columns(for: next.width)
        return resizeAnchor?.offset(songs: songs, bands: bands(songs.count, columns: columns),
                                    unit: next.width / CGFloat(columns), height: next.height)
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
            let packed = bands(tracks.count, columns: columns)
            for tile in WallBand.visible(in: packed, unit: unit, offset: offset, height: frame.height) {
                let rect = tile.rect.offsetBy(dx: frame.minX, dy: frame.minY)
                result.append(LibraryTile(id: tracks[tile.index].id, rect: rect))
            }
        }
        return result
    }
}

extension WallBand {
    // Binary search skips all bands above the visible window. Coordinates
    // stay relative to the scroll viewport, including partially visible art.
    static func visible(in bands: [Self], unit: CGFloat, offset: CGFloat, height: CGFloat)
        -> [(index: Int, rect: CGRect)] {
        guard unit > 0, height > 0 else { return [] }
        var lo = 0, hi = bands.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if CGFloat(bands[mid].top + bands[mid].height) * unit <= offset { lo = mid + 1 } else { hi = mid }
        }
        var result: [(Int, CGRect)] = []
        for band in bands.dropFirst(lo) {
            if CGFloat(band.top) * unit >= offset + height { break }
            for (i, slot) in band.slots.enumerated() {
                let rect = slot.rect(unit: unit).offsetBy(dx: 0, dy: CGFloat(band.top) * unit - offset)
                if rect.maxY > 0, rect.minY < height { result.append((band.id + i, rect)) }
            }
        }
        return result
    }

    static func top(of index: Int, in bands: [Self], unit: CGFloat) -> CGFloat? {
        bounds(of: index, in: bands, unit: unit)?.lowerBound
    }

    static func bounds(of index: Int, in bands: [Self], unit: CGFloat) -> ClosedRange<CGFloat>? {
        var lo = 0, hi = bands.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bands[mid].id <= index { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let band = bands[lo - 1]
        guard band.slots.indices.contains(index - band.id) else { return nil }
        let slot = band.slots[index - band.id]
        let rect = slot.rect(unit: unit).offsetBy(dx: 0, dy: CGFloat(band.top) * unit)
        return rect.minY...rect.maxY
    }
}

/// Hold one song across the entire resize. Re-picking a tile from each
/// intermediate packing would walk the viewport through the collection.
struct WallAnchor {
    let index: Int
    let id: Track.ID
    let fraction: CGFloat

    init?(songs: [Track], bands: [WallBand], viewport: LibraryViewport.Metrics, preferredIndex: Int? = nil) {
        guard viewport.width > 0, viewport.height > 0, !songs.isEmpty else { return nil }
        let unit = viewport.width / CGFloat(WallBand.columns(for: viewport.width))
        let middle = viewport.height / 2
        let visible = WallBand.visible(in: bands, unit: unit, offset: viewport.offset, height: viewport.height)
        let playing = preferredIndex.flatMap { index in visible.first { $0.index == index } }
        let nearest = visible.min { abs($0.rect.midY - middle) < abs($1.rect.midY - middle) }
        guard let best = playing ?? nearest, songs.indices.contains(best.index) else { return nil }
        index = best.index
        id = songs[index].id
        fraction = min(1, max(0, best.rect.midY / viewport.height))
    }

    func offset(songs: [Track], bands: [WallBand], unit: CGFloat, height: CGFloat) -> CGFloat? {
        guard songs.indices.contains(index), songs[index].id == id,
              let bounds = WallBand.bounds(of: index, in: bands, unit: unit) else { return nil }
        return max(0, (bounds.lowerBound + bounds.upperBound) / 2 - height * fraction)
    }
}

struct LibraryTile: Equatable {
    let id: Track.ID
    let rect: CGRect
}

/// Collect the mounted covers only while both layouts are being positioned.
/// The list's sidebar, centered column and scroll target are already reflected
/// in these bounds, including when the last page cannot scroll to the top.
struct LibraryCoverFrames: PreferenceKey, Equatable {
    var wall: [LibraryTile] = []
    var rows: [LibraryTile] = []

    static var defaultValue: Self { Self() }
    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.wall += next.wall
        value.rows += next.rows
    }

    // Lazy stacks can report just part of a viewport. Preserve real bounds
    // (especially the portrait header inset) and fill only missing songs.
    func fillingGaps(wall posters: [LibraryTile], rows thumbnails: [LibraryTile]) -> Self {
        func fill(_ mounted: [LibraryTile], from estimated: [LibraryTile]) -> [LibraryTile] {
            let measured = Set(mounted.map(\.id))
            return mounted + estimated.filter { !measured.contains($0.id) }
        }
        return Self(wall: fill(wall, from: posters), rows: fill(rows, from: thumbnails))
    }

    func visible(wallFrame: CGRect, listFrame: CGRect) -> Self {
        Self(wall: wall.filter { !$0.rect.isEmpty && $0.rect.intersects(wallFrame) },
             rows: rows.filter { !$0.rect.isEmpty && $0.rect.intersects(listFrame) })
    }
}

/// All cues use a single clock in seconds. Reversing that clock reverses both
/// the stagger and the thumbnail handoff, rather than just reversing each tile.
struct LibraryFlight {
    static let travel = 0.6, stagger = 0.014, maximumDelay = 0.15
    static let thumbnailFade = travel * 0.046, posterFade = travel * 0.067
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
        // A filter can change row indices between views. If an ID occurs twice
        // on screen, let those covers fade instead of flying to the same row.
        let rowsByID = Dictionary(grouping: rows, by: \.id)
        let postersByID = Dictionary(grouping: wall, by: \.id)
        let last = min(Self.maximumDelay, Double(max(0, wall.count - 1)) * Self.stagger)
        var pairs: [Track.ID: Pair] = [:]
        for (index, tile) in wall.enumerated() {
            guard postersByID[tile.id]?.count == 1, (rowsByID[tile.id]?.count ?? 0) <= 1 else { continue }
            let row = rowsByID[tile.id]?.first?.rect
            let drift: CGFloat = row.map { min(32, max($0.minY - top < 32 ? 0 : -32, tile.rect.minY - $0.minY)) } ?? 0
            pairs[tile.id] = Pair(poster: tile.rect, row: row, delay: min(last, Double(index) * Self.stagger), drift: drift)
        }
        self.pairs = pairs
        duration = Self.travel + last
        time = toList ? 0 : duration
    }

    // Sample a single monotonic clock for every mounted cue, including lazy
    // rows that join after the first frame. A reversal keeps both endpoints.
    struct Run {
        let start: LibraryFlight
        let toList: Bool
        let began: TimeInterval

        var duration: TimeInterval { toList ? start.duration - start.time : start.time }

        func frame(at now: TimeInterval) -> LibraryFlight {
            let elapsed = min(duration, max(0, now - began))
            var frame = start
            frame.time += toList ? elapsed : -elapsed
            return frame
        }

        func reversed(at now: TimeInterval) -> Self {
            Self(start: frame(at: now), toList: !toList, began: now)
        }
    }

    static func curve(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * t * (10 + t * (-15 + 6 * t))
    }
}

struct LibraryFlightTimeline: ViewModifier {
    let run: LibraryFlight.Run?

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: run == nil)) { _ in
            content.environment(\.libraryFlight, run?.frame(at: CACurrentMediaTime()))
        }
    }
}

extension EnvironmentValues {
    @Entry var libraryFlight: LibraryFlight?
    @Entry var measuringLibraryCovers: Bool = false
}

/// Expand the source image before clipping. A wide poster must reveal its
/// top and bottom on the way to a square row thumbnail (and vice versa).
struct PosterCrop: ViewModifier {
    @Environment(\.libraryFlight) private var flight
    let id: Track.ID
    let box: CGSize
    let image: CGSize

    func body(content: Content) -> some View {
        // The poster already knows its endpoint. Keep the image layout fixed
        // while SwiftUI interpolates only the uniform scale and clipping box.
        // Normalizing both thumbnail resolutions also avoids a zoom on decode.
        let unit = 512 / max(image.width, image.height)
        let width = image.width * unit, height = image.height * unit
        let fill = max(box.width / width, box.height / height)
        let square = min(box.width, box.height) / min(width, height)
        content.frame(width: width, height: height)
            .scaleEffect(fill + progress * (square - fill))
            .frame(width: box.width, height: box.height)
    }

    private var progress: Double {
        guard let flight, let pair = flight.pairs[id], pair.row != nil else { return 0 }
        return pair.progress(at: flight.time)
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
    @Environment(\.measuringLibraryCovers) private var measuring
    let cue: LibraryCue

    private func bounds(_ id: Track.ID, list: Bool) -> some View {
        GeometryReader { proxy in
            let tile = LibraryTile(id: id, rect: proxy.frame(in: .named("library")))
            Color.clear.preference(key: LibraryCoverFrames.self,
                                   value: list ? LibraryCoverFrames(rows: [tile]) : LibraryCoverFrames(wall: [tile]))
        }
    }

    func body(content: Content) -> some View {
        // A conditional around content would remount every cover, row and
        // header twice, losing image tasks and pointer state at handoff.
        content.modifier(FlightFrame(cue: cue, plan: flight))
            .background {
                if measuring {
                    switch cue {
                    case .poster(let id): bounds(id, list: false)
                    case .thumbnail(let id): bounds(id, list: true)
                    default: EmptyView()
                    }
                }
            }
    }
}

private struct FlightFrame: ViewModifier {
    let cue: LibraryCue
    let plan: LibraryFlight?
    private var time: Double { plan?.time ?? 0 }

    // The list rests at the end of its timeline. The wall rests at the start.
    private func ease(_ start: Double, _ span: Double) -> Double {
        guard let plan else { return 1 }
        return LibraryFlight.curve((plan.time - start) / span)
    }

    private func matched(_ id: Track.ID) -> LibraryFlight.Pair? {
        guard let pair = plan?.pairs[id], pair.row != nil else { return nil }
        return pair
    }

    @ViewBuilder func body(content: Content) -> some View {
        let total = plan?.duration ?? 1, travel = LibraryFlight.travel
        switch cue {
        case .surface: content.opacity(ease(0, travel * 0.22))
        case .header: content.opacity(ease(total * 0.27, total * 0.59))
        case .sidebar:
            let t = ease(total * 0.26, total * 0.5)
            content.opacity(t).offset(x: -18 * (1 - t))
        case let .sleeve(i, edge):
            let t = ease(total * 0.28 + Double(i) * LibraryFlight.stagger, total * 0.54)
            content.scaleEffect(0.83 + 0.17 * t)
                .offset(x: (1.5 - CGFloat(i)) * 0.6 * edge * (1 - t), y: 0.12 * edge * (1 - t))
        case .row(let id):
            let pair = matched(id)
            let progress = pair?.progress(at: time) ?? 1
            let alpha = pair == nil ? ease(total * 0.62, total * 0.32) : LibraryFlight.curve((progress - 0.53) / 0.47)
            content.offset(y: (pair?.drift ?? 0) * (1 - progress)).opacity(alpha)
        case .thumbnail(let id):
            let alpha = matched(id).map {
                let handoff = $0.delay + travel - LibraryFlight.posterFade
                return ease(handoff - LibraryFlight.thumbnailFade, LibraryFlight.thumbnailFade)
            }
            content.opacity(alpha ?? 1)
        case .label(let id):
            let progress = matched(id)?.progress(at: time) ?? 0
            content.opacity(1 - LibraryFlight.curve(progress * 1.72))
        case .poster(let id):
            let pose = plan?.posterPose(for: id) ?? .init()
            content.geometryGroup()
                .clipShape(PosterClip(mask: pose.mask, radius: pose.radius))
                .scaleEffect(pose.scale)
                .offset(pose.offset)
                .opacity(pose.opacity)
        }
    }
}

extension LibraryFlight {
    struct PosterPose: Equatable {
        var scale: CGFloat = 1
        var mask: CGSize? = nil
        var offset: CGSize = .zero
        var radius: CGFloat = 0
        var opacity: Double = 1
    }

    func posterPose(for id: Track.ID) -> PosterPose {
        guard time > 0 else { return PosterPose() }
        guard let pair = pairs[id] else {
            return PosterPose(opacity: 1 - Self.curve(time / (Self.travel * 0.75)))
        }
        let elapsed = time - pair.delay
        guard elapsed > 0 else { return PosterPose() }
        guard let row = pair.row else {
            let exit = Self.curve((elapsed - 0.14 * Self.travel) / (0.64 * Self.travel))
            return PosterPose(scale: 1 - 0.2 * exit, opacity: 1 - exit)
        }
        let pose = pair.geometry(to: row, at: time)
        let fade = Self.posterFade
        return PosterPose(scale: pose.scale, mask: pose.mask, offset: pose.offset, radius: pose.radius,
                          opacity: 1 - Self.curve((elapsed - Self.travel + fade) / fade))
    }
}

private struct PosterClip: Shape {
    let mask: CGSize?
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        // At rest allow the hover lift to extend into the surrounding gutter.
        guard let mask else { return Path(rect.insetBy(dx: -6, dy: -6)) }
        let box = CGRect(x: rect.midX - mask.width / 2, y: rect.midY - mask.height / 2,
                         width: mask.width, height: mask.height)
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: box)
    }
}
