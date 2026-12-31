// SPDX-License-Identifier: GPL-3.0-only
// Perceptual volume mapping adapted from linearToExponentialVolume in src/hooks/usePlayback.ts.
import Foundation

enum VolumeCurve {
    /// Maps a linear UI slider value in `0...1` to perceptual output amplitude (`v²`).
    /// Non-finite or non-positive values (and `muted == true`) return `0`; values above `1` clamp to `1`.
    static func outputGain(for linear: Double, muted: Bool = false) -> Float {
        guard !muted, linear.isFinite, linear > 0 else { return 0 }
        let clamped = min(1, linear)
        return Float(clamped * clamped)
    }
}
