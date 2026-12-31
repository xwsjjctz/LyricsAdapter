// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import MelismaKit
@testable import LyricsAdapter

final class MelismaFocusTests: XCTestCase {
    private let desktop = FocusLayout(size: CGSize(width: 1200, height: 800))
    private let portrait = FocusLayout(size: CGSize(width: 650, height: 800))

    func testQRCHeaderAndWordGapsSurviveMelismaPreprocessing() throws {
        let raw = "[1000,900]I'm(1150,200) (1350,0)here(1550,350)\n[2350,900]Next(2350,900)"
        let lines = Lyrics.timeline(Lyrics.wordLines(raw, qrc: true), duration: 5)
        let document = MelismaFocus.document(lines, duration: 5)
        let config = MelismaFocus.configuration(layout: desktop, preferences: Preferences(), reduceMotion: false)
        let sheet = LyricsCueSheet(document: document, configuration: config)
        XCTAssertEqual(sheet.mediaDuration, 5)
        XCTAssertEqual(document.effectiveTimingMode, .word)
        XCTAssertEqual(sheet.groups.map(\.main.text), ["I'm here", "Next"])
        XCTAssertEqual(sheet.groups.map(\.main.range), [LyricRange(1, 2.35), LyricRange(2.35, 5)])
        XCTAssertEqual(sheet.seekTime(forGroup: 0), 1)
        let main = try XCTUnwrap(sheet.groups.first?.main)
        let sung = main.words.filter { !$0.text.isEmpty }
        XCTAssertEqual(sung.map(\.text), ["I'm ", "here"])
        XCTAssertEqual(sung.map(\.range), [LyricRange(1.15, 1.35), LyricRange(1.55, 1.9)])
    }

    func testSimultaneousAndOverlappingLinesKeepSourceIndicesAndTimes() {
        let raw = "[1000,1700](1000,200,0)A(1600,1100,0)B\n[2000,400](2000,400,0)C\n[2000,600](2000,600,0)D"
        let lines = Lyrics.timeline(Lyrics.wordLines(raw, qrc: false), duration: 4)
        let config = MelismaFocus.configuration(layout: desktop, preferences: Preferences(), reduceMotion: false)
        let sheet = LyricsCueSheet(document: MelismaFocus.document(lines, duration: 4), configuration: config)
        XCTAssertEqual(sheet.sourceGroups.map(\.sourceID), ["0", "1", "2"])
        XCTAssertEqual(sheet.groups.map(\.main.range), [LyricRange(1, 2.7), LyricRange(2, 4), LyricRange(2, 4)])
        XCTAssertEqual(sheet.groups.indices.map { sheet.seekTime(forGroup: $0) }, [1, 2, 2])
    }

    func testPlainLinesAndUnknownDurationDoNotInventWordSync() {
        let lines = Lyrics.timeline([], plain: "第一行\n第二行", duration: 0)
        let doc = MelismaFocus.document(lines, duration: 0)
        XCTAssertNil(doc.mediaDuration)
        XCTAssertEqual(doc.effectiveTimingMode, .line)
        XCTAssertEqual(doc.groups.map(\.main.text), ["第一行", "第二行"])
        XCTAssertEqual(doc.groups.map(\.main.range), [LyricRange(0, 4), LyricRange(4, 8)])
        XCTAssertTrue(MelismaFocus.document([], duration: 0).isEmpty)
    }

    func testFocusConfigurationAndPreferenceChanges() {
        var preferences = Preferences()
        XCTAssertEqual(preferences.lineGap, 36)
        XCTAssertNotEqual(preferences.lineGap, MelismaFocus.fixedLineGap)
        preferences.lineGap = MelismaFocus.fixedLineGap
        let wide = MelismaFocus.configuration(layout: desktop, preferences: preferences, reduceMotion: false)
        XCTAssertEqual(wide.layout.focusAnchor, .center)
        XCTAssertEqual(wide.typography.fontSize, 42)
        XCTAssertEqual(Preferences.clampedLyricSize(preferences.lyricSize), 42)
        XCTAssertEqual(wide.layout.focusPosition, desktop.lyricAnchor)
        XCTAssertEqual(wide.layout.focusOffset, 0)
        XCTAssertEqual(wide.effects.wordFadeWidth, 0.5)
        XCTAssertEqual(wide.effects.topEdgeFadeFraction * desktop.lyricFrame.height, 72, accuracy: 0.001)
        XCTAssertEqual(wide.effects.bottomEdgeFadeFraction * desktop.lyricFrame.height, 72, accuracy: 0.001)
        XCTAssertTrue(wide.effects.isBlurEnabled)
        XCTAssertFalse(wide.effects.forcesLineTiming)
        XCTAssertEqual(wide.behavior.interaction.browseResumeDelay, 3)
        let timing = wide.behavior.timing
        XCTAssertFalse(timing.isLeadInEnabled)
        XCTAssertEqual(timing.bridgeShortGap, 0)
        XCTAssertEqual(timing.trackOffset, 0)
        XCTAssertEqual(timing.highlightAdvance, 0.100) // cancels MelismaKit 1.2.0's -100ms baseline
        XCTAssertEqual(timing.highlightAnticipation, 0)
        XCTAssertEqual(timing.seekOffset, 0)

        preferences.lyricSize = 27
        preferences.blurLyrics = false
        preferences.wordSync = false
        let tall = MelismaFocus.configuration(layout: portrait, preferences: preferences, reduceMotion: true)
        XCTAssertEqual(tall.layout.focusAnchor, .top)
        XCTAssertEqual(tall.layout.focusPosition, 0.10)
        XCTAssertEqual(tall.layout.focusOffset, 0)
        XCTAssertEqual(tall.typography.fontSize, 27)
        XCTAssertEqual(tall.effects.topEdgeFadeFraction * portrait.lyricFrame.height, 24, accuracy: 0.001)
        XCTAssertEqual(tall.effects.bottomEdgeFadeFraction * portrait.lyricFrame.height, 36, accuracy: 0.001)
        XCTAssertFalse(tall.effects.isBlurEnabled)
        XCTAssertTrue(tall.effects.forcesLineTiming)
        XCTAssertFalse(tall.effects.isGlowEnabled)
        XCTAssertFalse(tall.motion.isSpringEnabled)
    }

    func testClockUsesCaptionAdvanceOnceAndDetectsSmallSeeks() {
        let clock = PlaybackClock()
        clock.time = 1.0
        clock.captionTime = 1.18
        let start = MelismaSample(clock: clock, playing: true, advanceMS: 180)
        XCTAssertEqual(start.time, 1.18)
        XCTAssertTrue(start.needsSeek(from: nil))
        clock.captionTime += 0.016
        let tick = MelismaSample(clock: clock, playing: true, advanceMS: 180)
        XCTAssertFalse(tick.needsSeek(from: start))
        clock.markSeek()
        let seek = MelismaSample(clock: clock, playing: true, advanceMS: 180)
        XCTAssertTrue(seek.needsSeek(from: tick))
        XCTAssertFalse(MelismaSample(clock: clock, playing: false, advanceMS: 180).needsSeek(from: seek))
        XCTAssertTrue(MelismaSample(clock: clock, playing: true, advanceMS: 120).needsSeek(from: seek))
        clock.captionTime = -0.25
        let intro = MelismaSample(clock: clock, playing: true, advanceMS: -250)
        XCTAssertFalse(intro.playing)
        XCTAssertEqual(intro.time, 0)
    }

    func testOnlyFreshLyricTapsCascade() {
        let clock = PlaybackClock()
        func sample(_ advance: Int = 0) -> MelismaSample {
            MelismaSample(clock: clock, playing: true, advanceMS: advance)
        }
        let before = sample()
        clock.captionTime = 20
        clock.markSeek(lyricTap: true)
        let tap = sample()
        XCTAssertEqual(tap.seekMotion(from: before, reduceMotion: false), .cascade)
        XCTAssertEqual(tap.seekMotion(from: before, reduceMotion: true), .immediate)
        XCTAssertEqual(tap.seekMotion(from: nil, reduceMotion: false), .immediate)
        XCTAssertEqual(sample().seekMotion(from: tap, reduceMotion: false), .immediate)
        XCTAssertEqual(sample(100).seekMotion(from: tap, reduceMotion: false), .immediate)
        clock.captionTime = 2
        clock.markSeek(lyricTap: true)
        let back = sample()
        XCTAssertEqual(back.seekMotion(from: tap, reduceMotion: false), .cascade)
        clock.markSeek()
        XCTAssertEqual(sample().seekMotion(from: back, reduceMotion: false), .immediate)
    }

    func testLyricMaskCoversOnlyThePortraitFooterThroughTheBottomEdge() {
        for layout in [portrait, FocusLayout(size: CGSize(width: 394, height: 800))] {
            XCTAssertEqual(layout.lyricFrame.maxY - layout.lyricFooterOverlap, layout.footer.minY)
        }
        XCTAssertEqual(desktop.lyricFooterOverlap, 0)
    }

    func testPortraitShieldExpandsToFullMaskedLyricWidth() {
        XCTAssertEqual(portrait.lyricShield(controlsVisible: false), portrait.footer)
        let visible = portrait.lyricShield(controlsVisible: true)
        XCTAssertEqual(visible.minX, portrait.lyricFrame.minX)
        XCTAssertEqual(visible.width, portrait.lyricFrame.width)
        XCTAssertEqual(visible.minY, portrait.footer.minY)
        XCTAssertEqual(visible.maxY, portrait.lyricFrame.maxY)
    }
}
