// SPDX-License-Identifier: GPL-3.0-only
// Adapted from systemLyricsState.test.ts and menuBarLyricsService.test.ts.
import AppKit
import StatusLyricsAppKit
import XCTest
@testable import LyricsAdapter

final class MenuBarLyricsTests: XCTestCase {
    func testIntroEmptyAndUntimedTextNeverPreviewLyricsOrHighlightTheTitle() {
        let lines = Lyrics.timeline(Lyrics.parse("[00:05]第一句"), duration: 10)
        let plain = Lyrics.timeline([], plain: "第一句\n第二句", duration: 10)
        let cases: [([LyricLine], Int)] = [(lines, Lyrics.index(at: 4, in: lines)), (plain, 0), ([], -1)]
        for (source, index) in cases {
            let row = MenuBarLine(title: "  Song\t  Title\n", duration: 10, lines: source, index: index)
            XCTAssertEqual(row.presentation(at: 4, playing: true),
                           .init(text: "Song Title", highlighted: 0, playing: true))
        }
        let empty = MenuBarLine(title: "", duration: 0, lines: [], index: -1)
        XCTAssertEqual(empty.presentation(at: 0, playing: false),
                       .init(text: "LyricsAdapter", highlighted: 0, playing: false))
    }

    func testLineTimingUsesNextStartThenDurationThenPreviousIntervalOrFiveSeconds() {
        let lines = Lyrics.timeline(Lyrics.parse("[00:02]1234\n[00:06]ABCD"), duration: 16)
        func progress(_ index: Int, _ duration: Double, _ time: Double) -> Int {
            MenuBarLine(title: "", duration: duration, lines: lines, index: index)
                .presentation(at: time, playing: false).highlighted
        }
        XCTAssertEqual(progress(0, 16, 4), 2)
        XCTAssertEqual(progress(1, 16, 11), 2)
        XCTAssertEqual(progress(1, 0, 8), 2)
        let only = MenuBarLine(title: "", duration: 0, lines: [lines[0]], index: 0)
        XCTAssertEqual(only.presentation(at: 4.5, playing: true).highlighted, 2)
    }

    func testAbsoluteWordTimingNormalizesSpacesAndHoldsInGapsAndOnPause() {
        for (raw, qrc) in [("[0,5000]甲(0,1000)  (1000,0)乙丙丁(2000,2000)", true),
                           ("[0,5000](0,1000,0)甲(1000,0,0)  (2000,2000,0)乙丙丁", false)] {
            let source = Lyrics.timeline(Lyrics.wordLines(raw, qrc: qrc), duration: 5)
            let row = MenuBarLine(title: "", duration: 5, lines: source, index: 0)
            XCTAssertEqual(row.presentation(at: 1.5, playing: true), .init(text: "甲 乙丙丁", highlighted: 1, playing: true))
            XCTAssertEqual(row.presentation(at: 3, playing: true).highlighted, 3)
            XCTAssertEqual(row.presentation(at: 3, playing: false).highlighted, 3)
            XCTAssertEqual(row.presentation(at: 4, playing: true).highlighted, 5)
        }
    }

    func testLongWindowDistinguishesTheGapCursorFromTheCompletedCountAndCanRewind() {
        let raw = "[0,3000]ABCDEFGHIJKLMNOPQR(0,1000)STUVWXYZ012345(2000,1000)"
        let source = Lyrics.timeline(Lyrics.wordLines(raw, qrc: true), duration: 4)
        let row = MenuBarLine(title: "", duration: 4, lines: source, index: 0)
        XCTAssertEqual(row.presentation(at: 1.5, playing: true),
                       .init(text: "BCDEFGHIJKLMNOPQRSTUVWXY", highlighted: 17, playing: true))
        XCTAssertEqual(row.presentation(at: 2, playing: true),
                       .init(text: "CDEFGHIJKLMNOPQRSTUVWXYZ", highlighted: 16, playing: true))
        XCTAssertEqual(row.presentation(at: 3, playing: true),
                       .init(text: "IJKLMNOPQRSTUVWXYZ012345", highlighted: 24, playing: true))
        XCTAssertEqual(row.presentation(at: 0, playing: false),
                       .init(text: "ABCDEFGHIJKLMNOPQRSTUVWX", highlighted: 0, playing: false))
    }

    func testComposedCharactersStayWholeEvenAcrossWordBoundaries() {
        let line = LyricLine(id: 0, time: 0, text: "e\u{301}甲👩🏻‍🚀", words: [
            LyricWord(time: 0, text: "e", end: 1), LyricWord(time: 1, text: "\u{301}", end: 2),
            LyricWord(time: 2, text: "甲👩🏻‍🚀", end: 4)
        ])
        let row = MenuBarLine(title: "", duration: 4, lines: [line], index: 0)
        XCTAssertEqual(row.presentation(at: 1.75, playing: true).highlighted, 1)
        XCTAssertEqual(row.presentation(at: 3, playing: true).highlighted, 2)
        XCTAssertEqual(row.presentation(at: 4, playing: true).highlighted, 3)
        let long = LyricLine(id: 0, time: 0, text: String(repeating: "a", count: 4095) + "👋", words: [])
        let bounded = MenuBarLine(title: "", duration: 4, lines: [long], index: 0)
        XCTAssertEqual(bounded.presentation(at: 4, playing: false).text, String(repeating: "a", count: 24))
    }

    @MainActor
    func testAppKitHoverStripHasThreeCenteredControlsAndRestoresTextOnExit() throws {
        let view = LALyricsStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        view.update(text: "歌词", highlighted: 1, playing: true)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let icons = view.subviews.compactMap { $0 as? NSImageView }
        XCTAssertEqual(icons.map { $0.frame.midX }, [80, 120, 160])
        XCTAssertEqual(icons.map { $0.frame.midY }, [11, 10.25, 11])
        XCTAssertTrue(icons.allSatisfy(\.isHidden))
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            trackingNumber: 0, userData: nil))
        view.mouseEntered(with: event)
        XCTAssertTrue(icons.allSatisfy { !$0.isHidden })
        view.mouseExited(with: event)
        XCTAssertTrue(icons.allSatisfy(\.isHidden))
    }

    @MainActor
    func testAppKitControlBoundariesAndDisconnectedCallback() {
        let view = LALyricsStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        var actions: [LAStatusAction] = []
        view.onAction = { actions.append($0) }
        for x: CGFloat in [0, 59.999, 60, 99.999, 100, 139.999, 140, 179.999, 180, 240] {
            view.performControl(at: NSPoint(x: x, y: 11))
        }
        view.performControl(at: NSPoint(x: 120, y: 25))
        view.onAction = nil
        view.performControl(at: NSPoint(x: 120, y: 11))
        XCTAssertEqual(actions, [.previous, .previous, .togglePlay, .togglePlay, .next, .next])
    }
}
