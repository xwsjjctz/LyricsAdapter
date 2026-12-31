// SPDX-License-Identifier: GPL-3.0-only
// Adapted from test/components/{focusModeScale,focusBackdropAlpha,focusControlsIdle}.test.ts.
import XCTest
@testable import LyricsAdapter

final class FocusMotionTests: XCTestCase {
    private let desktop = FocusLayout(size: CGSize(width: 1200, height: 800))

    func testScaleUsesLimitingDimensionAndCapsAt135Percent() {
        func scale(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
            FocusLayout(size: CGSize(width: w, height: h)).scale
        }
        XCTAssertEqual(scale(1200, 800), 1)
        XCTAssertEqual(scale(1080, 720), 1)
        XCTAssertEqual(scale(1440, 900), 1.125)
        XCTAssertEqual(scale(1800, 900), 1.125)
        XCTAssertEqual(scale(2560, 1440), 1.35)
        XCTAssertEqual(scale(0, 800), 1)
    }

    func testFocusAnchorsAndNativeBarOrigin() {
        XCTAssertEqual(desktop.source, CGRect(x: 254, y: 727.5, width: 44, height: 44))
        XCTAssertEqual(desktop.edge, 340)
        XCTAssertEqual(desktop.lyricFrame.maxY, 800)
        XCTAssertEqual(desktop.lyricFrame.height * desktop.lyricAnchor, 656 * 0.46, accuracy: 0.001)
        let portrait = FocusLayout(size: CGSize(width: 385, height: 800))
        XCTAssertEqual(portrait.cover(metadataHeight: 60, hasLyrics: true), CGRect(x: 20, y: 56, width: 88, height: 88))
        XCTAssertEqual(portrait.lyricAnchor, 0.1)
        XCTAssertEqual(portrait.lyricFrame.minY, 156)
    }

    func testControlsSleepAfterExactlyOneSecondOfInactivity() {
        var idle = FocusControlsIdle()
        idle.activate(true, portrait: false, at: 0)
        idle.expire(at: 0.999)
        XCTAssertTrue(idle.visible)
        idle.expire(at: 1)
        XCTAssertFalse(idle.visible)
        idle.activity(at: 1)
        XCTAssertTrue(idle.visible)
        idle.activity(at: 1.7)
        idle.expire(at: 2.699)
        XCTAssertTrue(idle.visible)
        idle.expire(at: 2.7)
        XCTAssertFalse(idle.visible)
    }

    func testContinuousControlsAndKeyboardHoldIdleUntilLastRelease() {
        var idle = FocusControlsIdle()
        idle.activate(true, portrait: false, at: 0)
        idle.hold(.drag, true, at: 0)
        idle.hold(.hover, true, at: 1)
        idle.hold(.hover, false, at: 2)
        idle.expire(at: 22)
        XCTAssertTrue(idle.visible)
        idle.hold(.focus, true, at: 23)
        idle.hold(.drag, false, at: 24)
        idle.expire(at: 44)
        XCTAssertTrue(idle.visible)
        idle.hold(.focus, false, at: 45)
        idle.expire(at: 46)
        XCTAssertFalse(idle.visible)
    }

    func testPortraitWakesOnlyInFooterAndForgetsHoldsOnExit() {
        let portrait = FocusLayout(size: CGSize(width: 385, height: 800))
        var idle = FocusControlsIdle()
        idle.activate(true, portrait: true, at: 0)
        XCTAssertFalse(idle.visible)
        XCTAssertFalse(portrait.footer.contains(CGPoint(x: 50, y: 200)))
        XCTAssertTrue(portrait.footer.contains(CGPoint(x: 50, y: 650)))
        idle.activity(at: 1)
        XCTAssertTrue(idle.visible)
        idle.hold(.hover, true, at: 1.1)
        idle.activate(false, portrait: true, at: 2)
        idle.hold(.drag, true, at: 2.1)
        XCTAssertFalse(idle.visible)
        idle.activate(true, portrait: false, at: 3)
        idle.expire(at: 4)
        XCTAssertFalse(idle.visible)
    }

    func testTrackBackdropFadeUsesOneAndAHalfSeconds() {
        XCTAssertEqual(BackdropFade.progress(elapsed: -0.1), 0)
        XCTAssertEqual(BackdropFade.progress(elapsed: 0.75), 0.5, accuracy: 0.0001)
        XCTAssertEqual(BackdropFade.progress(elapsed: 1.5), 1)
        XCTAssertEqual(BackdropFade.progress(elapsed: 2), 1)
    }

    func testBackdropOverscanScaleAndPixelLimit() {
        let plan = BackdropPlan(window: desktop.size)
        XCTAssertEqual(plan.width, 700)
        XCTAssertEqual(plan.height, 500)
        XCTAssertEqual(plan.scale, 0.5)
        let wide = BackdropPlan(window: CGSize(width: 3840, height: 2160))
        XCTAssertLessThanOrEqual(wide.width * wide.height, 512_000)
        XCTAssertGreaterThan(wide.width * wide.height, 510_000)
    }

    func testDrawerAlphaAtPageSettleAndExit() {
        var motion = FocusMotion()
        motion.set(true, now: 0, expand: false, immediate: false)
        func opacity(_ elapsed: Double) -> Double { 0.5 + 0.5 * motion.drawerAlpha(elapsed) }
        XCTAssertEqual(opacity(0), 0.5)
        XCTAssertEqual(opacity(0.6), 0.94, accuracy: 0.005)
        XCTAssertEqual(opacity(0.7), 1, accuracy: 0.00001)
        motion.set(false, now: 1, expand: false, immediate: false)
        XCTAssertEqual(opacity(1.15), 0.75, accuracy: 0.005)
        XCTAssertEqual(opacity(1.30), 0.59, accuracy: 0.005)
        XCTAssertEqual(opacity(1.45), 0.52, accuracy: 0.005)
        XCTAssertEqual(opacity(1.60), 0.5, accuracy: 0.00001)
    }

    func testGlassExpansionHandoffAndReversalShareOneClock() {
        var motion = FocusMotion()
        motion.set(true, now: 1, expand: true, immediate: false)
        func frame(_ time: Double) -> FocusFrame {
            FocusFrame(layout: desktop, motion: motion, now: time, displayScale: 2)
        }
        XCTAssertEqual(motion.finish, 1 + FocusMotion.expansion, accuracy: 0.0001)
        XCTAssertEqual(frame(1).travel, 0)
        XCTAssertEqual(frame(1).backdropOpacity, 0)
        XCTAssertEqual(frame(1).glassTintMix, 0)
        XCTAssertEqual(frame(1).glassRadius, 22)
        XCTAssertTrue(frame(1).glassVisible)
        XCTAssertEqual(frame(1 + 0.25 * FocusMotion.expansion).lyricOpacity, 0)

        let mid = frame(1 + 0.5 * FocusMotion.expansion)
        XCTAssertGreaterThan(mid.aperture, 0.5)
        XCTAssertLessThan(mid.aperture, 1)
        XCTAssertGreaterThan(mid.backdropOpacity, 0)
        XCTAssertLessThan(mid.backdropOpacity, 0.35)
        XCTAssertGreaterThan(mid.glassTintMix, 0.5)
        XCTAssertLessThan(mid.glassTintMix, 1)
        XCTAssertTrue(mid.glassVisible)

        let solid = frame(1 + Double(FocusFrame.glassHandoff) * FocusMotion.expansion)
        XCTAssertLessThan(solid.aperture, 1)
        XCTAssertEqual(solid.backdropOpacity, 1, accuracy: 0.0001)
        XCTAssertEqual(solid.glassTintMix, 1, accuracy: 0.0001)

        let end = frame(1 + FocusMotion.expansion)
        XCTAssertEqual(end.aperture, 1, accuracy: 0.0001)
        XCTAssertEqual(end.backdropOpacity, 1, accuracy: 0.0001)
        XCTAssertEqual(end.glassRadius, 0, accuracy: 0.0001)
        XCTAssertFalse(end.glassVisible)

        let firstTime = 1 + 0.3 * FocusMotion.expansion
        let reverseTime = 1 + 0.5 * FocusMotion.expansion
        let first = frame(firstTime), middle = frame(reverseTime)
        motion.set(false, now: reverseTime, expand: true, immediate: false)
        XCTAssertEqual(frame(reverseTime).travel, middle.travel, accuracy: 0.0001)
        XCTAssertEqual(frame(reverseTime + 0.2 * FocusMotion.expansion).aperture, first.aperture, accuracy: 0.0001)
        XCTAssertEqual(motion.finish, reverseTime + 0.5 * FocusMotion.expansion, accuracy: 0.0001)
    }
}
