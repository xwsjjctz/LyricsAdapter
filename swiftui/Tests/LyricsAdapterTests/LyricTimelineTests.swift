// SPDX-License-Identifier: GPL-3.0-only
// Adapted from LyricsAdapter test/components/amllLyrics.test.ts (70a7380).
import XCTest
@testable import LyricsAdapter

final class LyricTimelineTests: XCTestCase {
    func testLineAndWordTimesAreIndependent() {
        let source = [
            LyricLine(id: 0, time: 1, text: "你好", words: [
                LyricWord(time: 1, text: "你", end: 1.25),
                LyricWord(time: 1.25, text: "好", end: 1.75)
            ]),
            LyricLine(id: 1, time: 3, text: "下一行", words: [])
        ]
        let lines = Lyrics.timeline(source, duration: 10)
        XCTAssertEqual(lines.map(\.time), [1, 3])
        XCTAssertEqual(lines.map(\.end), [3, 10])
        XCTAssertEqual(lines.first?.words.map(\.time), [1, 1.25])
        XCTAssertEqual(lines.first?.words.compactMap(\.end), [1.25, 1.75])
        XCTAssertEqual(Lyrics.index(at: 0.999, in: lines), -1)
        XCTAssertEqual(Lyrics.index(at: 1.0, in: lines), 0)
        XCTAssertEqual(Lyrics.index(at: 3.0, in: lines), 1)
        XCTAssertEqual(Lyrics.index(at: 1.25, in: lines), 0)
    }

    func testUntimedTextUsesTrackDuration() {
        let lines = Lyrics.timeline([], plain: "第一行\n//\n第二行", duration: 8)
        XCTAssertEqual(lines.map(\.time), [0, 4])
        XCTAssertEqual(lines.map(\.end), [4, 8])
        XCTAssertEqual(lines.map(\.text), ["第一行", "第二行"])
    }

    func testQRCEnvelopeKeepsApostrophesAndZeroLengthSeparators() {
        let qrc = """
        <Lyric_1 LyricContent="[0,1100]I'm(0,200) (200,0)here(350,750)
        [1500,900]A(1500,250)&amp;B(1750,650)"/>
        """
        let lines = Lyrics.timeline(Lyrics.wordLines(qrc, qrc: true), duration: 5)
        XCTAssertEqual(lines.map(\.text), ["I'm here", "A&B"])
        XCTAssertEqual(lines.first?.words.map(\.text), ["I'm ", "here"])
        XCTAssertEqual(lines.first?.words.compactMap(\.end), [0.2, 1.1])
        XCTAssertEqual(lines.last?.words.last?.end, 2.4)
        XCTAssertTrue(Lyrics.wordLines("[00:01.5]LRC", qrc: true).isEmpty)
    }

    func testOverlapAndDuplicateStampsChooseNextDistinctStart() {
        let text = "[offset:100]\n[00:01.10][00:03.10]A\n[00:01.10]B"
        let lines = Lyrics.timeline(Lyrics.parse(text), duration: 5)
        XCTAssertEqual(lines.map(\.time), [1, 1, 3])
        XCTAssertEqual(lines.map(\.end), [3, 3, 5])
        let yrc = "[1000,1700](1000,200,0)A(1600,1100,0)B\n[2000,400](2000,400,0)C"
        let timed = Lyrics.timeline(Lyrics.wordLines(yrc, qrc: false), duration: 4)
        XCTAssertEqual(timed.first?.end, 2.7)
        XCTAssertEqual(timed.first?.words.first?.end, 1.2)
    }

    func testOverlapExpiresMidLineAndRestoresOnSeek() {
        let raw = "[1000,1700](1000,200,0)A(1600,1100,0)B\n[2000,400](2000,400,0)C"
        let lines = Lyrics.timeline(Lyrics.wordLines(raw, qrc: false), duration: 4)
        let clock = PlaybackClock()
        clock.position(1.9, lyrics: lines, discontinuity: true)
        XCTAssertEqual(clock.line, 0)
        clock.position(2, lyrics: lines, discontinuity: false)
        XCTAssertEqual(clock.line, 1)
        XCTAssertEqual(clock.continuing, [0])
        clock.position(2.7, lyrics: lines, discontinuity: false)
        XCTAssertTrue(clock.continuing.isEmpty)
        clock.position(2.6, lyrics: lines, discontinuity: true)
        XCTAssertEqual(clock.continuing, [0])
        clock.position(0, lyrics: [], discontinuity: true)
        XCTAssertEqual(clock.line, -1)
        XCTAssertTrue(clock.continuing.isEmpty)
    }

    func testTTMLDoesNotSingTranslationOrFillWordGaps() {
        let xml = """
        <tt><body><p begin="1s" end="5s"><span begin="1s" end="1.5s">Hello</span> \
        <span begin="2s" end="3s">there</span><span role="x-translation">译</span></p></body></tt>
        """
        let line = Lyrics.timeline(TTML.parse(xml), duration: 6).first
        XCTAssertEqual(line?.text, "Hello there")
        XCTAssertEqual(line?.words.compactMap(\.end), [1.5, 3])
        let nested = xml.replacingOccurrences(of: "<span begin=\"1s\"", with: "<span><span begin=\"1s\"")
            .replacingOccurrences(of: "</p>", with: "</span></p>")
        XCTAssertEqual(TTML.parse(nested).first?.words.map(\.time), [1, 2])
        XCTAssertTrue(TTML.parse("<!DOCTYPE tt>" + xml).isEmpty)
    }
}
