// SPDX-License-Identifier: GPL-3.0-only
// Layout cases from libraryList.css; hue ranking from test/services/covers/coverPalette.test.ts.
import CoreGraphics
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class LibraryStyleTests: XCTestCase {
    private func layout(_ width: CGFloat, _ height: CGFloat) -> LibraryListLayout {
        LibraryListLayout(window: CGSize(width: width, height: height))
    }

    func testListUsesPaneBreakpointsAndWindowOrientation() {
        let full = layout(1200, 800)
        XCTAssertEqual(full.sidebar, 228)
        XCTAssertEqual(full.pane, 972)
        XCTAssertEqual(full.sleeve, 73.872, accuracy: 0.001)
        XCTAssertEqual(full.titleSize, 31.104, accuracy: 0.001)
        XCTAssertTrue(full.separateArtist && full.separateAlbum)
        let medium = layout(1000, 700)
        XCTAssertEqual(medium.pane, 810)
        XCTAssertFalse(medium.separateArtist)
        XCTAssertTrue(medium.separateAlbum)
        XCTAssertTrue(layout(800, 600).separateAlbum)
        XCTAssertFalse(layout(799, 600).separateAlbum)
        XCTAssertFalse(layout(1000, 1000).separateArtist)
        XCTAssertTrue(layout(1000, 1000).widePortrait)
        XCTAssertFalse(layout(385, 800).widePortrait)
        XCTAssertEqual(layout(385, 800).sidebar, 0)
        XCTAssertTrue(layout(640, 600).narrow)
        XCTAssertFalse(layout(641, 600).narrow)
        XCTAssertEqual(layout(385, 800).durationWidth, 52)
    }

    func testFocusControlContrastFollowsArtworkAndDimming() {
        let bright = CoverTint(red: 1, green: 1, blue: 1, luminance: 0.8)
        XCTAssertEqual(bright.controlScheme(portrait: true, opacity: 1, flowing: true), .dark)
        XCTAssertEqual(bright.controlScheme(portrait: false, opacity: 1, flowing: true), .light)
        XCTAssertEqual(bright.controlScheme(portrait: false, opacity: 0.4, flowing: true), .dark)
        XCTAssertEqual(bright.controlScheme(portrait: false, opacity: 1, flowing: false), .dark)
        XCTAssertEqual(CoverTint.fallback.controlScheme(portrait: false, opacity: 1, flowing: true), .dark)
    }

    func testCoverTintSkipsGreysAndUsesNeighbouringHueOnlyForSingleColour() throws {
        // Device RGB depends on the display profile. The web canvas and sampler use sRGB.
        let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func image(_ other: CGColor, base: CGColor) throws -> CGImage {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8,
                                              bytesPerRow: 96, space: rgb,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(base)
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
            ctx.setFillColor(other)
            ctx.fill(CGRect(x: 16, y: 0, width: 8, height: 24))
            return try XCTUnwrap(ctx.makeImage())
        }
        let red = try XCTUnwrap(CGColor(colorSpace: rgb, components: [1, 0, 0, 1]))
        let green = try XCTUnwrap(CGColor(colorSpace: rgb, components: [0, 1, 0, 1]))
        let neutral = try XCTUnwrap(CGColor(colorSpace: rgb, components: [0.5, 0.5, 0.5, 1]))
        XCTAssertNil(CollectionPalette.sample(try image(neutral, base: neutral)))
        let one = try XCTUnwrap(CollectionPalette.sample(image(neutral, base: red)))
        XCTAssertEqual(one.main, 0, accuracy: 0.1)
        XCTAssertEqual(one.secondary, 28, accuracy: 0.1)
        let two = try XCTUnwrap(CollectionPalette.sample(image(green, base: red)))
        XCTAssertEqual(two.main, 0, accuracy: 0.1)
        XCTAssertEqual(two.secondary, 120, accuracy: 0.1)
    }
}
