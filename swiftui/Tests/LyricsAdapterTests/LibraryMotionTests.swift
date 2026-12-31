// SPDX-License-Identifier: GPL-3.0-only
// Geometry and handoff cases from legacy/electron/test/e2e/electron.poster-wall.spec.ts.
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class LibraryMotionTests: XCTestCase {
    func testPosterMeterFollowsAudioAndClearsOnSeekOrStop() {
        let clock = PlaybackClock()
        for _ in 0..<30 { clock.updateMeter(0.001, elapsed: 1 / 30) }
        XCTAssertEqual(clock.posterLevel, 0)
        clock.updateMeter(0.5, elapsed: 1 / 30)
        let attack = clock.posterLevel
        XCTAssertGreaterThan(attack, 0.3)
        XCTAssertLessThan(attack, 1)
        XCTAssertEqual(clock.level, 0.5)
        clock.updateMeter(0, elapsed: 1 / 30)
        XCTAssertLessThan(clock.posterLevel, attack)
        XCTAssertGreaterThan(clock.posterLevel, attack * 0.75)
        for _ in 0..<60 { clock.updateMeter(0, elapsed: 1 / 30) }
        XCTAssertEqual(clock.posterLevel, 0)
        clock.updateMeter(1, elapsed: 1 / 60)
        clock.markSeek()
        XCTAssertEqual(clock.posterLevel, 0)
        clock.updateMeter(0.2, elapsed: 1 / 60)
        clock.resetMeter()
        XCTAssertEqual(clock.level, 0)
        XCTAssertEqual(clock.posterLevel, 0)
    }

    private let row = CGRect(x: 268, y: 184, width: 40, height: 40)

    private func tracks(_ count: Int) -> [Track] {
        (0..<count).map { index in
            Track(url: URL(fileURLWithPath: "/fixture/\(index).flac"), title: "\(index)", artist: "", album: "", duration: 60)
        }
    }

    func testAnchorSkipsClippedCenterAndTransfersByIdentityNotPixels() throws {
        let library = tracks(142)
        let pane = LibraryViewport()
        pane.frame = CGRect(x: 246, y: 178, width: 938, height: 613)
        pane.metrics.offset = 53 * 44 + 32
        let rows = pane.visible(library, list: true)
        XCTAssertEqual(rows.first?.id, library[44].id)
        XCTAssertEqual(rows.first?.rect.minX, row.minX)
        let anchor = try XCTUnwrap(rows.first { $0.rect.midY >= pane.frame.minY })
        XCTAssertEqual(anchor.id, library[45].id)
        for width in [385.0, 720.0, 1200.0] {
            let wall = LibraryViewport()
            wall.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            let columns = WallBand.columns(for: width)
            let bands = wall.bands(library.count, columns: columns)
            wall.metrics.offset = try XCTUnwrap(WallBand.top(of: 45, in: bands, unit: width / CGFloat(columns)))
            let match = try XCTUnwrap(wall.visible(library, list: false).first { $0.id == anchor.id })
            XCTAssertEqual(match.rect.minY, 0, accuracy: 0.001)
            XCTAssertNil(WallBand.top(of: library.count, in: bands, unit: 100))
        }
    }

    func testPortraitHandoffFillsPartialLazyMeasurementsAfterScrolling() throws {
        let songs = tracks(100)
        let wall = LibraryViewport()
        wall.frame = CGRect(x: 0, y: 0, width: 385, height: 800)
        wall.metrics.offset = 1090
        let posters = wall.visible(songs, list: false)
        let list = LibraryViewport()
        list.frame = CGRect(x: 0, y: 208, width: 385, height: 592)
        list.metrics.offset = LibraryListLayout.rowHeight * 14
        let rows = list.visible(songs, list: true)
        let first = try XCTUnwrap(rows.first)
        let measured = LibraryTile(id: first.id, rect: first.rect.offsetBy(dx: 0, dy: 0.5))
        let frames = LibraryCoverFrames(wall: Array(posters.prefix(1)), rows: [measured])
            .fillingGaps(wall: posters, rows: rows)
        XCTAssertEqual(frames.rows.count, rows.count)
        let plan = LibraryFlight(wall: frames.wall, rows: frames.rows, top: list.frame.minY, toList: true)
        XCTAssertEqual(plan.pairs[first.id]?.row, measured.rect)
        XCTAssertEqual(plan.pairs[songs[15].id]?.row, rows[1].rect)
    }

    func testReversingTwicePreservesFlightPositionAndRemainingTime() throws {
        let poster = CGRect(x: 128, y: 0, width: 256, height: 128)
        let plan = LibraryFlight(wall: [.init(id: "a", rect: poster)], rows: [.init(id: "a", rect: row)],
                                 top: 178, toList: true)
        let run = LibraryFlight.Run(start: plan, toList: true, began: 10)
        let back = run.reversed(at: 10.4)
        XCTAssertEqual(back.duration, 0.4, accuracy: 0.0001)
        XCTAssertEqual(back.start.time, run.frame(at: 10.4).time)
        XCTAssertEqual(back.frame(at: 11).time, 0)
        let forward = back.reversed(at: 10.55)
        XCTAssertEqual(forward.start.time, 0.25, accuracy: 0.0001)
        XCTAssertEqual(forward.duration, plan.duration - 0.25, accuracy: 0.0001)
        XCTAssertEqual(forward.frame(at: 12).time, plan.duration, accuracy: 0.0001)
        let pair = try XCTUnwrap(forward.start.pairs["a"])
        let pose = pair.geometry(to: row, at: forward.start.time)
        XCTAssertEqual(pose.offset, pair.geometry(to: row, at: back.frame(at: 10.55).time).offset)
    }

    func testPosterHandoffMatchesRestingStyleInBothDirections() {
        let wall = ["matched", "unmatched", "repeat", "repeat"].map {
            LibraryTile(id: $0, rect: CGRect(x: 20, y: 60, width: 240, height: 160))
        }
        let rows = [LibraryTile(id: "matched", rect: row)]
        let plan = LibraryFlight(wall: wall, rows: rows, top: 0, toList: true)
        let run = LibraryFlight.Run(start: plan, toList: true, began: 0)
        let list = run.frame(at: 2)
        let back = run.reversed(at: 0.45).frame(at: 2)
        for tile in wall {
            XCTAssertEqual(plan.posterPose(for: tile.id), .init())
            XCTAssertEqual(back.posterPose(for: tile.id), .init())
            XCTAssertEqual(list.posterPose(for: tile.id).opacity, 0, accuracy: 0.0001)
        }
    }

    func testLandscapeFlightUsesMountedThumbnailAfterScrollAndCentering() throws {
        let wall = CGRect(x: 0, y: 0, width: 1728, height: 1006)
        let list = CGRect(x: 416, y: 208, width: 1128, height: 798)
        let poster = CGRect(x: 1296, y: -32, width: 432, height: 216)
        let thumbnail = CGRect(x: 438, y: 286.5, width: 40, height: 40)
        var frames = LibraryCoverFrames(wall: [.init(id: "song", rect: poster)])
        LibraryCoverFrames.reduce(value: &frames) {
            LibraryCoverFrames(rows: [
                .init(id: "song", rect: thumbnail.offsetBy(dx: 0, dy: -160)),
                .init(id: "song", rect: thumbnail)
            ])
        }
        let mounted = frames.visible(wallFrame: wall, listFrame: list)
        XCTAssertEqual(mounted.rows.count, 1)
        let flight = LibraryFlight(wall: mounted.wall, rows: mounted.rows, top: list.minY, toList: true)
        let pair = try XCTUnwrap(flight.pairs["song"])
        XCTAssertEqual(pair.row, thumbnail)
        let end = pair.geometry(to: try XCTUnwrap(pair.row), at: flight.duration)
        XCTAssertEqual(poster.midX + end.offset.width, thumbnail.midX, accuracy: 0.001)
        XCTAssertEqual(poster.midY + end.offset.height, thumbnail.midY, accuracy: 0.001)
        XCTAssertEqual(end.mask.width * end.scale, thumbnail.width, accuracy: 0.001)
        XCTAssertEqual(end.mask.height * end.scale, thumbnail.height, accuracy: 0.001)
    }

    func testWallPacksPartialBandsAndExpandsOnlyTheTappedPanel() throws {
        let widths: [CGFloat] = [385, 749, 750, 1049, 1050, 1440]
        XCTAssertEqual(widths.map { WallBand.columns(for: $0) }, [6, 6, 9, 9, 12, 15])
        for columns in [6, 9, 12, 15] {
            let capacity = (columns / 6) * 5 + columns % 6
            for tail in 1...capacity {
                let count = capacity + tail
                let bands = WallBand.pack(count, columns: columns)
                let last = try XCTUnwrap(bands.last)
                XCTAssertEqual(last.id, capacity)
                XCTAssertEqual(last.slots.count, tail)
                XCTAssertEqual(last.top, 6)
                for i in last.slots.indices {
                    let expanded = WallBand.expanding(last.id + i, in: bands)
                    XCTAssertEqual(expanded.first, bands.first)
                    let end = try XCTUnwrap(expanded.last)
                    XCTAssertEqual(end.height, last.height)
                    let panel = last.slots[i].x / 6
                    var occupied = Set<Int>()
                    for (j, slot) in end.slots.enumerated() {
                        if last.slots[j].x / 6 != panel { XCTAssertEqual(slot, last.slots[j]) }
                        XCTAssertEqual(slot.gap, columns == 6 ? 3 : 5)
                        XCTAssertTrue(slot.x >= 0 && slot.y >= 0 && slot.x + slot.w <= columns && slot.y + slot.h <= end.height)
                        for y in slot.y..<(slot.y + slot.h) {
                            for x in slot.x..<(slot.x + slot.w) {
                                XCTAssertTrue(occupied.insert(y * columns + x).inserted)
                            }
                        }
                    }
                    let area = last.slots.reduce(0) { $0 + $1.w * $1.h }
                    XCTAssertEqual(occupied.count, area)
                    if last.slots.filter({ $0.x / 6 == panel }).count >= 3 {
                        let side = columns - panel * 6 == 3 ? 3 : 4
                        XCTAssertEqual(end.slots[i].w, side)
                        XCTAssertEqual(end.slots[i].h, side)
                    }
                }
            }
        }
    }

    func testExpandedOccurrenceSurvivesResizeAndClearsAfterFiltering() throws {
        let wall = LibraryViewport()
        var songs = tracks(24)
        songs[8] = songs[0]
        wall.expandedPoster = 8
        XCTAssertEqual(wall.index(of: songs[0].id, in: songs), 8)
        let old = LibraryViewport.Metrics(offset: 30, width: 1200, height: 800)
        let next = LibraryViewport.Metrics(width: 900, height: 800)
        _ = wall.resizedOffset(from: old, to: next, songs: songs, list: false, preferred: songs[0].id)
        XCTAssertEqual(wall.resizeAnchor?.index, 8)
        let narrow = wall.bands(songs.count, columns: 9)
        let bounds = try XCTUnwrap(WallBand.bounds(of: 8, in: narrow, unit: 100))
        XCTAssertEqual(bounds.upperBound - bounds.lowerBound, 395)
        let short = Array(songs.prefix(3))
        XCTAssertEqual(wall.index(of: songs[0].id, in: short), 0)
        XCTAssertNil(WallBand.bounds(of: 8, in: wall.bands(short.count, columns: 9), unit: 100))
        wall.expandedPoster = nil
        XCTAssertNil(wall.resizeAnchor)
        XCTAssertEqual(wall.bands(songs.count, columns: 9), WallBand.pack(songs.count, columns: 9))
    }

    func testRepeatedVisibleSongsFadeWithoutSharingFlightEndpoints() {
        let tile = LibraryTile(id: "repeat", rect: row)
        let other = LibraryTile(id: "other", rect: row.offsetBy(dx: 0, dy: 44))
        for (posters, rows) in [([tile, tile, other], [tile, other]), ([tile, other], [tile, tile, other])] {
            let flight = LibraryFlight(wall: posters, rows: rows, top: 0, toList: true)
            XCTAssertNil(flight.pairs[tile.id])
            XCTAssertEqual(flight.pairs[other.id]?.row, other.rect)
        }
    }

    func testWallResizeKeepsVisiblePlayingSongAcrossColumnChanges() throws {
        let songs = tracks(200)
        let wide = WallBand.pack(songs.count, columns: 12)
        let index = 55
        let tile = try XCTUnwrap(WallBand.bounds(of: index, in: wide, unit: 100))
        let center = (tile.lowerBound + tile.upperBound) / 2
        let metrics = LibraryViewport.Metrics(offset: center - 240, width: 1200, height: 800)
        let anchor = try XCTUnwrap(WallAnchor(songs: songs, bands: wide, viewport: metrics, preferredIndex: index))
        XCTAssertEqual(anchor.index, index)
        for width: CGFloat in [900, 721, 700, 385, 1200] {
            let columns = WallBand.columns(for: width)
            let bands = WallBand.pack(songs.count, columns: columns)
            let unit = width / CGFloat(columns)
            let offset = try XCTUnwrap(anchor.offset(songs: songs, bands: bands, unit: unit, height: 800))
            let target = try XCTUnwrap(WallBand.bounds(of: index, in: bands, unit: unit))
            XCTAssertEqual((target.lowerBound + target.upperBound) / 2 - offset, 240, accuracy: 0.001)
        }
        var reordered = songs
        reordered.swapAt(index, index + 1)
        XCTAssertNil(anchor.offset(songs: reordered, bands: wide, unit: 100, height: 800))
        let nearby = try XCTUnwrap(WallAnchor(songs: songs, bands: wide, viewport: metrics, preferredIndex: 0))
        XCTAssertNotEqual(nearby.index, 0)
    }

    func testPresetMovesOnlyThePlayingOccurrenceBetweenDetailFades() throws {
        var songs = tracks(120)
        songs[3] = songs[0]
        for (from, to) in [(1200.0, 385.0), (385.0, 1200.0)] {
            let wall = LibraryViewport()
            wall.metrics = .init(width: from, height: 800)
            wall.expandedPoster = 3
            let plan = try XCTUnwrap(WallResize(target: CGSize(width: to, height: 800),
                                                songs: songs, viewport: wall, preferred: songs[0].id))
            func sample(_ p: Double) -> WallResize.Frame {
                WallResize.Frame(plan, width: from + (to - from) * p)
            }
            XCTAssertEqual(sample(0).outgoingDetails, 1)
            XCTAssertEqual(sample(0).blend, 0)
            XCTAssertNil(sample(0.08).moving)
            XCTAssertEqual(sample(0.5).outgoingDetails, 0)
            XCTAssertEqual(sample(0.5).incomingDetails, 0)
            XCTAssertEqual(sample(0.5).blend, 0.5, accuracy: 0.001)
            let tile = try XCTUnwrap(sample(0.5).moving)
            XCTAssertEqual(tile.id, 3)
            let start = try XCTUnwrap(plan.tiles.first { $0.id == 3 }).rect
            let end = try XCTUnwrap(plan.landing)
            XCTAssertEqual(tile.rect.midX, (start.midX + (to - from) / 2 + end.midX) / 2, accuracy: 0.001)
            XCTAssertEqual(tile.rect.width, (start.width + end.width) / 2, accuracy: 0.001)
            XCTAssertNil(sample(0.92).moving)
            XCTAssertEqual(sample(1).blend, 1)
            XCTAssertEqual(sample(1).incomingDetails, 1, accuracy: 0.001)
            XCTAssertEqual(sample(0.5).moving?.rect, tile.rect)
        }
    }

    func testPresetDoesNotPullAnOffscreenSongIntoView() throws {
        let songs = tracks(120)
        let wall = LibraryViewport()
        wall.metrics = .init(width: 1200, height: 800)
        wall.expandedPoster = 100
        let plan = try XCTUnwrap(WallResize(target: CGSize(width: 385, height: 800),
                                            songs: songs, viewport: wall, preferred: songs[100].id))
        XCTAssertNil(WallResize.Frame(plan, width: 792.5).moving)
        XCTAssertNil(wall.resizeAnchor)
    }

    func testVisibleWallAtBottomIncludesOnlyIntersectingTiles() throws {
        let bands = WallBand.pack(500, columns: 12)
        let last = try XCTUnwrap(bands.last)
        let bottom = CGFloat(last.top + last.height) * 100
        let visible = WallBand.visible(in: bands, unit: 100, offset: bottom - 150, height: 150)
        XCTAssertFalse(visible.isEmpty)
        XCTAssertTrue(visible.allSatisfy { $0.index >= last.id && $0.rect.maxY > 0 && $0.rect.minY < 150 })
        XCTAssertTrue(WallBand.visible(in: bands, unit: 100, offset: bottom, height: 150).isEmpty)
    }

    func testViewportRepackAndShorterListNeverReuseOutOfRangeSlots() {
        let view = LibraryViewport()
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        XCTAssertGreaterThan(view.visible(tracks(140), list: false).count, 1)
        view.frame.size.width = 385
        XCTAssertEqual(view.visible(tracks(1), list: false).count, 1)
        view.metrics.offset = 10_000
        XCTAssertTrue(view.visible(tracks(2), list: true).isEmpty)
        XCTAssertTrue(view.visible(tracks(2), list: false).isEmpty)
        XCTAssertTrue(view.visible([], list: false).isEmpty)
    }

    func testCropLandsAtRowCenterWithUniformScaleAndSixPointCorners() throws {
        for (width, height) in [(300.0, 200.0), (200.0, 400.0), (100.0, 100.0)] {
            let rect = CGRect(x: 800, y: 60, width: width, height: height)
            let motion = LibraryFlight(wall: [.init(id: "track", rect: rect)], rows: [.init(id: "track", rect: row)],
                                       top: 178, toList: true)
            let pair = try XCTUnwrap(motion.pairs["track"])
            let start = pair.geometry(to: row, at: motion.time)
            XCTAssertEqual(start.scale, 1)
            XCTAssertEqual(start.offset, .zero)
            XCTAssertEqual(start.mask, rect.size)
            XCTAssertEqual(pair.drift, 0, "Do not lift the first row behind its header")
            let middle = pair.geometry(to: row, at: motion.duration / 2)
            XCTAssertEqual(middle.offset.width, (row.midX - rect.midX) / 2, accuracy: 0.001)
            XCTAssertEqual(min(middle.mask.width, middle.mask.height), min(width, height))
            let end = pair.geometry(to: row, at: motion.duration)
            XCTAssertEqual(rect.midX + end.offset.width, row.midX, accuracy: 0.001)
            XCTAssertEqual(rect.midY + end.offset.height, row.midY, accuracy: 0.001)
            XCTAssertEqual(end.mask.width * end.scale, row.width, accuracy: 0.001)
            XCTAssertEqual(end.mask.height * end.scale, row.height, accuracy: 0.001)
            XCTAssertEqual(end.radius * end.scale, 6, accuracy: 0.001)
        }
    }

    func testReversibleStaggerAndUnmatchedCovers() throws {
        let wall = (0..<26).map { LibraryTile(id: "\($0)", rect: .init(x: 0, y: 600, width: 100, height: 100)) }
        let rows = [LibraryTile(id: "2", rect: row), LibraryTile(id: "80", rect: row)]
        let toList = LibraryFlight(wall: wall, rows: rows, top: 0, toList: true)
        let toWall = LibraryFlight(wall: wall, rows: rows, top: 0, toList: false)
        XCTAssertEqual(toList.time, 0)
        XCTAssertEqual(toList.duration, 0.75, accuracy: 0.0001)
        XCTAssertEqual(toWall.time, toList.duration)
        let pair = try XCTUnwrap(toWall.pairs["2"])
        XCTAssertEqual(pair.delay, 0.028, accuracy: 0.0001)
        XCTAssertEqual(pair.row, row)
        XCTAssertEqual(pair.drift, 32)
        XCTAssertEqual(pair.progress(at: pair.delay), 0)
        XCTAssertEqual(pair.progress(at: toWall.time), 1)
        XCTAssertEqual(try XCTUnwrap(toWall.pairs["25"]).delay, 0.15, accuracy: 0.0001)
        XCTAssertNil(toList.pairs["80"])
        XCTAssertNil(toList.pairs["0"]?.row)
    }

    func testEachCoverTravelsForSixTenthsAfterItsDelayInBothDirections() throws {
        let wall = (0..<12).map { LibraryTile(id: "\($0)", rect: row) }
        for toList in [true, false] {
            let plan = LibraryFlight(wall: wall, rows: wall, top: 0, toList: toList)
            let run = LibraryFlight.Run(start: plan, toList: toList, began: 10)
            let last = try XCTUnwrap(plan.pairs[toList ? "11" : "0"])
            XCTAssertEqual(last.progress(at: run.frame(at: 10.15).time), toList ? 0 : 1, accuracy: 0.0001)
            XCTAssertEqual(last.progress(at: run.frame(at: 10.45).time), 0.5, accuracy: 0.0001)
            XCTAssertEqual(last.progress(at: run.frame(at: 10.75).time), toList ? 1 : 0, accuracy: 0.0001)
        }
    }

    func testFanToGridPreservesSlotsAndOnlyRoundsOuterCorners() {
        let slot = SleeveSlot(rect: .init(x: 600, y: 60, width: 248, height: 80), landscape: true)
        let fan = slot.poses(count: 4)
        let narrow = slot.fitted(to: 385)
        XCTAssertEqual(narrow.rect.maxX, 385 - LibraryListLayout.gutter)
        XCTAssertEqual(narrow.rect.size, slot.rect.size)
        XCTAssertEqual(slot.fitted(to: 1200), slot)
        let grid = SleeveSlot(rect: .init(x: 22, y: 56, width: 112, height: 112), landscape: false).poses(count: 4)
        XCTAssertEqual(fan.map(\.angle), [-9, -3, 4, 10])
        XCTAssertEqual(fan.map(\.center.y), [100, 96, 96, 100])
        XCTAssertEqual(grid.map(\.center.x), [50, 106, 50, 106])
        XCTAssertEqual(grid.map(\.center.y), [84, 84, 140, 140])
        for index in grid.indices {
            let corners = grid[index].corners(index, count: 4)
            let radii = [corners.topLeading, corners.topTrailing, corners.bottomLeading, corners.bottomTrailing]
            XCTAssertEqual(radii[index], 12)
            XCTAssertEqual(radii.reduce(0, +), 12)
            let midway = fan[index].towards(grid[index], fraction: 0.5)
            XCTAssertEqual(midway.edge, 68)
            XCTAssertEqual(midway.angle, fan[index].angle / 2)
            XCTAssertEqual(midway.towards(fan[index], fraction: 0).center, midway.center)
        }
    }

    @MainActor
    func testQuietVolumeHasNoMinimumHeightOrProtrudingTrack() {
        let size = CGSize(width: 24, height: 108)
        let quiet = VolumeCapsule(value: 0.02).dimensions(in: size)
        XCTAssertEqual(quiet.height, 2.16, accuracy: 0.0001)
        XCTAssertEqual(quiet.bottomRadius, quiet.height / 2)
        XCTAssertEqual(VolumeCapsule(value: 0).dimensions(in: size).height, 0)
        XCTAssertEqual(VolumeCapsule(value: 0.5).dimensions(in: size).bottomRadius, 12)
        XCTAssertEqual(VolumeCapsule(value: 1).dimensions(in: size).height, size.height)
    }

    func testLocateButtonClearsDurationInPortraitAndCenteredList() {
        let portrait = LibraryListLayout(window: CGSize(width: 383, height: 800))
        XCTAssertEqual(portrait.locateInset(banner: true), 74)
        let wide = LibraryListLayout(window: CGSize(width: 1728, height: 1006))
        XCTAssertEqual(wide.locateInset(banner: true), 278)
        XCTAssertEqual(wide.locateInset(banner: false), 94)
    }

    @MainActor
    func testLocateInsetKeepsListGroupingWhenWallShowsAllSongs() {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        let player = Player(sessionURL: url)
        defer {
            player.terminate()
            try? FileManager.default.removeItem(at: url)
        }
        let layout = LibraryListLayout(window: CGSize(width: 1728, height: 1006))
        player.showCategory(.artist)
        let inset = layout.locateInset(banner: player.listFilter.grouping == .all)
        player.toggleLibraryLayout()
        XCTAssertEqual(player.filter.grouping, .all)
        XCTAssertEqual(player.listFilter.grouping, .artist)
        XCTAssertEqual(layout.locateInset(banner: player.listFilter.grouping == .all), inset)
    }

    func testSettingsSelectsLastPassedHeadingAndLastTabAtBottom() {
        let headings: [SettingsSection: CGFloat] = [.general: 8, .plugins: 110, .cloud: 180, .experimental: 285, .shortcuts: 680]
        XCTAssertEqual(SettingsSection.allCases.map { $0.tab(for: .zhHans) }, ["通用", "插件", "云端", "实验性", "快捷键"])
        XCTAssertEqual(SettingsSection.allCases.map { $0.tab(for: .en) }, ["General", "Plugins", "Cloud", "Experimental", "Shortcuts"])
        XCTAssertEqual(SettingsSection.visible(at: 0, bottom: 0, headings: headings), .general)
        XCTAssertEqual(SettingsSection.visible(at: 61, bottom: 400, headings: headings), .general)
        XCTAssertEqual(SettingsSection.visible(at: 62, bottom: 399, headings: headings), .plugins)
        XCTAssertEqual(SettingsSection.visible(at: 132, bottom: 399, headings: headings), .cloud)
        XCTAssertEqual(SettingsSection.visible(at: 390, bottom: 3, headings: headings), .experimental)
        XCTAssertEqual(SettingsSection.visible(at: 391, bottom: 2, headings: headings), .shortcuts)
    }
}
