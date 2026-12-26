// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import MelismaBackground
import MelismaKit
import Metal
import XCTest
@testable import LyricsAdapter

final class MelismaRenderTests: XCTestCase {
    @MainActor
    func testPausedControllerSweepAndResizeWithRealRenderer() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal required") }
        let raw = "[1000,900]微(1100,300)光(1600,300)\n[2350,900]沿着海岸线(2350,900)\n[4000,1200]Listening(4000,1200)"
        let lines = Lyrics.timeline(Lyrics.wordLines(raw, qrc: true), duration: 6)
        let desktop = FocusLayout(size: CGSize(width: 1200, height: 800))
        let view = LyricsView(frame: CGRect(origin: .zero, size: desktop.lyricFrame.size))
        view.automaticDisplayUpdates = false
        view.reduceMotionOverride = true
        view.configuration = MelismaFocus.configuration(layout: desktop, preferences: Preferences(), reduceMotion: true)
        let controller = LyricsController()
        view.attach(controller: controller)
        defer {
            view.detach(controller: controller)
            view.releaseRenderingResources()
        }
        controller.install(document: MelismaFocus.document(lines, duration: 6), time: 1.3, hostTime: 0)
        let first = try XCTUnwrap(view.render(at: 1).groups.first)
        XCTAssertEqual(first.y + first.height / 2, desktop.lyricFrame.height * desktop.lyricAnchor, accuracy: 0.5)
        XCTAssertEqual(view.seekTime(forGroup: 0), 1)
        controller.synchronize(time: 1.4, playing: false, seek: true, hostTime: 2)
        let end = try XCTUnwrap(view.render(at: 2).groups.first)
        XCTAssertGreaterThan(end.maskPosition, first.maskPosition)
        controller.synchronize(time: 1.5, playing: false, seek: true, hostTime: 3)
        let gap = try XCTUnwrap(view.render(at: 50).groups.first)
        XCTAssertEqual(gap.maskPosition, end.maskPosition, accuracy: 0.001, "The first word must finish at 1.4s")
        XCTAssertNotNil(view.snapshotImage(scale: 1))

        let portrait = FocusLayout(size: CGSize(width: 385, height: 800))
        view.setFrameSize(portrait.lyricFrame.size)
        view.configuration = MelismaFocus.configuration(layout: portrait, preferences: Preferences(), reduceMotion: true)
        let resized = view.render(at: 51)
        XCTAssertEqual(resized.timeline.time, 1.5)
        XCTAssertEqual(try XCTUnwrap(resized.groups.first).y, portrait.lyricFrame.height * 0.1, accuracy: 0.5)
        XCTAssertFalse(view.isDisplayUpdateRunning)
        XCTAssertNotNil(view.snapshotImage(scale: 1))

        let replacement = Lyrics.timeline([], plain: "下一首", duration: 10)
        controller.install(document: MelismaFocus.document(replacement, duration: 10), time: 0, hostTime: 52)
        let next = view.render(at: 53)
        XCTAssertEqual(next.timeline.time, 0)
        XCTAssertEqual(next.groups.count, 1)
        XCTAssertEqual(controller.document?.groups.first?.main.text, "下一首")
    }

    @MainActor
    func testBackdropShaderRendersSyntheticArtworkOffscreen() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal required") }
        let view = FluidBackdropView(frame: .zero)
        defer { view.releaseRenderingResources() }
        view.isPlaying = false
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.12, blue: 0.24, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(CGColor(red: 0.14, green: 0.42, blue: 0.79, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        view.setArtwork(try XCTUnwrap(context.makeImage()), animated: false)
        let snapshot = try XCTUnwrap(view.renderSnapshot(size: CGSize(width: 320, height: 240)))
        XCTAssertEqual(snapshot.width, 320)
        XCTAssertEqual(snapshot.height, 240)
    }
}
