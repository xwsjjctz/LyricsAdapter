// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MelismaKit
import Metal

enum MelismaFocus {
    // MelismaKit 1.2 fixes vertical padding at 0.4em, corresponding to the
    // original 30 px slider setting regardless of the app's current default.
    static let fixedLineGap = 30.0

    /// One switch for both surfaces; never initialize either Metal view on unsupported hosts.
    static let enabled: Bool = {
        guard ProcessInfo.processInfo.environment["LA_DISABLE_MELISMA"] != "1",
              MTLCreateSystemDefaultDevice() != nil else { return false }
        // SwiftPM's Bundle.module traps when an app was packaged without its
        // resource bundles. Command-line builds use SwiftPM's own lookup.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return true }
        let shaders = ["MelismaKit_MelismaKit": "LyricsMetal", "MelismaKit_MelismaBackground": "FluidBackdrop"]
        return shaders.allSatisfy { name, shader in
            guard let url = Bundle.main.url(forResource: name, withExtension: "bundle"),
                  let bundle = Bundle(url: url) else { return false }
            return bundle.url(forResource: shader, withExtension: "metal", subdirectory: "Shaders") != nil
        }
    }()

    static func document(_ lines: [LyricLine], duration: TimeInterval) -> LyricsDocument {
        let groups = lines.enumerated().map { index, line -> LyricGroup in
            let range = LyricRange(line.time, line.end)
            let id = String(index)
            guard !line.words.isEmpty, line.words.count <= 512 else {
                return LyricGroup(main: .init(sourceID: id, range: range, text: line.text))
            }

            // 1.2.0 always resets the display range to the first/last token, even
            // with lead-in off. Empty boundary tokens produce no glyphs. Keep the
            // QRC line header and its last sung word's independent end intact.
            var words: [MelismaKit.LyricWord] = []
            words.reserveCapacity(line.words.count + 2)
            if line.words.first?.time != line.time {
                words.append(.init(text: "", range: LyricRange(line.time, line.time)))
            }
            for word in line.words {
                words.append(.init(text: word.text, range: LyricRange(word.time, word.end ?? line.end)))
            }
            if words.last?.range.end != line.end {
                words.append(.init(text: "", range: LyricRange(line.end, line.end)))
            }
            return LyricGroup(main: .init(sourceID: id, range: range, words: words, isWordTimed: true))
        }
        return LyricsDocument(groups: groups, mediaDuration: duration.isFinite && duration > 0 ? duration : nil)
    }

    static func configuration(layout: FocusLayout, preferences: Preferences, reduceMotion: Bool) -> LyricsConfiguration {
        var config = LyricsConfiguration()
        config.layout.focusAnchor = layout.portrait ? .top : .center
        config.layout.focusPosition = layout.lyricAnchor
        config.layout.focusOffset = 0
        config.layout.horizontalPadding = max(6, preferences.lyricSize * 0.22) + preferences.lyricSize * 0.32
        config.typography.fontSize = preferences.lyricSize
        config.typography.fontWeight = .heavy
        config.appearance.palette = .dark
        config.appearance.contentOpacity = 0.96
        config.appearance.inactiveRowOpacity = 1
        config.appearance.compositing.surfaceBlendMode = .normal

        // Fade in the Metal pass instead of compositing a second full-height mask.
        let height = max(1, layout.lyricFrame.height)
        config.effects.topEdgeFadeFraction = layout.lyricFade.top / height
        config.effects.bottomEdgeFadeFraction = layout.lyricFade.bottom / height
        config.effects.wordFadeWidth = 0.5
        config.effects.forcesLineTiming = !preferences.wordSync
        config.effects.isBlurEnabled = preferences.blurLyrics
        config.effects.inactiveRowScale = 0.97
        config.effects.isEmphasisEnabled = preferences.wordSync && !reduceMotion
        config.effects.isGlowEnabled = config.effects.isEmphasisEnabled
        config.motion.isSpringEnabled = !reduceMotion

        // The parser resolved all timestamps. Player.clock.captionTime already
        // includes the user's advance; Player.seekLyric applies its inverse.
        // In 1.2.0 effectiveSweepAdvance = highlightAdvance - 0.100 seconds.
        // Cancel that baseline only; neither the row clock nor taps are shifted.
        config.behavior.timing = .init(isLeadInEnabled: false, advanceStrategy: .conservative,
                                       highlightAdvance: 0.100, leadIn: 0, nearSwitchGap: 0,
                                       bridgeShortGap: 0, preservesCompletedParallelHighlight: false,
                                       highlightAnticipation: 0)
        config.behavior.interaction.browseResumeDelay = FocusMotion.follow
        config.behavior.interaction.showsHoverBackground = true
        config.behavior.outro.autoHide = false
        return config
    }
}
