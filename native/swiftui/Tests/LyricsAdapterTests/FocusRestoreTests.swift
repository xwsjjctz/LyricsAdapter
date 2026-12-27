// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import MelismaBackground
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class FocusRestoreTests: XCTestCase {
    /// Opt in because this brings up and miniaturizes a real AppKit window.
    @MainActor
    func testFocusBackdropSurvivesMiniaturization() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRICSADAPTER_RESTORE_TRACK"],
              MelismaFocus.enabled else { throw XCTSkip("Requires Metal and LYRICSADAPTER_RESTORE_TRACK") }
        let loaded = await Importer.track(at: URL(fileURLWithPath: path))
        let track = try XCTUnwrap(loaded)
        guard track.duration > 10 else { throw XCTSkip("Use a track longer than ten seconds") }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = NSApplication.shared
        if !app.isRunning { app.finishLaunching() }
        let player = Player(sessionURL: folder.appending(path: "session.json"))
        player.preferences.muted = true
        player.preferences.flowingBackdrop = true
        player.play(track)
        player.focus = true
        defer { player.terminate() }
        let size = CGSize(width: 393, height: 800)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        defer { window.close() }
        window.contentView = NSHostingView(rootView:
            PlaybackSurface(size: size, track: track, controlsVisible: false,
                            wake: {}, hold: { _, _ in }).environment(player))
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        func backdrop(_ view: NSView?) -> FluidBackdropView? {
            if let backdrop = view as? FluidBackdropView { return backdrop }
            for child in view?.subviews ?? [] {
                if let found = backdrop(child) { return found }
            }
            return nil
        }
        // XCTest drives the run loop but does not dispatch AppKit occlusion events.
        func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<150 {
                while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
                app.updateWindows()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(condition(), "Window state timed out", file: file, line: line)
        }

        try await waitFor { player.playing && window.occlusionState.contains(.visible) && backdrop(window.contentView) != nil }
        player.seek(min(53, track.duration / 3))
        try await Task.sleep(for: .milliseconds(900))
        let original = try XCTUnwrap(backdrop(window.contentView))
        let animated = original.isPlaying
        for pause in [false, false, true] {
            if pause { player.pause() }
            let start = player.clock.time
            window.miniaturize(nil)
            try await waitFor { window.isMiniaturized && !window.occlusionState.contains(.visible) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(backdrop(window.contentView) === original)
            XCTAssertFalse(original.isPlaying)
            window.deminiaturize(nil)
            try await waitFor { !window.isMiniaturized && window.occlusionState.contains(.visible) }
            XCTAssertTrue(backdrop(window.contentView) === original)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(backdrop(window.contentView) === original)
            XCTAssertEqual(player.playing, !pause)
            if pause { XCTAssertEqual(player.clock.time, start, accuracy: 0.1) }
            else { XCTAssertGreaterThan(player.clock.time, start) }
            XCTAssertEqual(original.isPlaying, animated && !pause)
        }
    }
}
