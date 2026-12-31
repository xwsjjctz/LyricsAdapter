// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import LyricsAdapter

final class VolumeCurveTests: XCTestCase {
    func testAnchorPointsMatchQuadraticCurve() {
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.0), 0.0, accuracy: 0.000_001)
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.1), 0.01, accuracy: 0.000_001)
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.5), 0.25, accuracy: 0.000_001)
        XCTAssertEqual(VolumeCurve.outputGain(for: 1.0), 1.0, accuracy: 0.000_001)
    }

    func testMutedAlwaysReturnsZero() {
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.0, muted: true), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.1, muted: true), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 0.5, muted: true), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 1.0, muted: true), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 2.0, muted: true), 0.0)
    }

    func testClampsOutOfRangeAndNonFiniteInputs() {
        XCTAssertEqual(VolumeCurve.outputGain(for: -0.001), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: -100.0), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 1.001), 1.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: 5.0), 1.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: .nan), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: .signalingNaN), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: .infinity), 0.0)
        XCTAssertEqual(VolumeCurve.outputGain(for: -.infinity), 0.0)
    }

    func testStrictlyMonotonicAndAttenuatesMidRange() {
        let steps = stride(from: 0.0, through: 1.0, by: 0.05).map { $0 }
        var previous: Float = -1.0
        for value in steps {
            let gain = VolumeCurve.outputGain(for: value)
            XCTAssertGreaterThan(gain, previous, "Gain must strictly increase at \(value)")
            XCTAssertGreaterThanOrEqual(gain, 0.0)
            XCTAssertLessThanOrEqual(gain, 1.0)
            if value > 0.0 && value < 1.0 {
                XCTAssertLessThan(gain, Float(value), "Quadratic curve should attenuate \(value)")
            }
            previous = gain
        }
    }
}
