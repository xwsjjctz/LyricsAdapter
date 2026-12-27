// SPDX-License-Identifier: GPL-3.0-only
// Geometry and handoff cases from test/e2e/electron.poster-wall.spec.ts.
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class LibraryMotionTests: XCTestCase {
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
        XCTAssertEqual(toList.duration, 1)
        XCTAssertEqual(toWall.time, toList.duration)
        let pair = try XCTUnwrap(toWall.pairs["2"])
        XCTAssertEqual(pair.delay, 0.044, accuracy: 0.0001)
        XCTAssertEqual(pair.row, row)
        XCTAssertEqual(pair.drift, 32)
        XCTAssertEqual(pair.progress(at: pair.delay), 0)
        XCTAssertEqual(pair.progress(at: toWall.time), 1)
        XCTAssertEqual(try XCTUnwrap(toWall.pairs["25"]).delay, 0.242, accuracy: 0.0001)
        XCTAssertNil(toList.pairs["80"])
        XCTAssertNil(toList.pairs["0"]?.row)
    }

    func testFanToGridPreservesSlotsAndOnlyRoundsOuterCorners() {
        let fan = SleeveSlot(rect: .init(x: 600, y: 60, width: 248, height: 80), landscape: true).poses(count: 4)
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
