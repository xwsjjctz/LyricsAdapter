// SPDX-License-Identifier: GPL-3.0-only
import MelismaKit
import SwiftUI

struct MelismaLyrics: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let layout: FocusLayout
    let visible: Bool
    @State private var controller = LyricsController()
    @State private var follow: Task<Void, Never>?

    var body: some View {
        let trackID = player.current?.id
        let config = MelismaFocus.configuration(layout: layout, preferences: player.preferences,
                                               reduceMotion: reduceMotion)
        LyricsPlayer(controller: controller, configuration: config)
            .onLineTap { event in
                // Melisma can reorder prepared groups. Use our source index,
                // never a display index or the preprocessed presentation time.
                guard player.focus, player.current?.id == trackID,
                      let id = event.sourceID, let index = Int(id),
                      player.lyrics.indices.contains(index) else { return }
                follow?.cancel()
                player.seekLyric(player.lyrics[index])
            }
            .onUserScroll { event in
                // 1.2.0 suspends its own resume timer while the pointer hovers
                // over the view. Electron resumes after 3s even in that case.
                switch event.phase {
                case .began: follow?.cancel()
                case .changed: break
                case .ended:
                    follow?.cancel()
                    follow = Task { [controller] in
                        try? await Task.sleep(for: .seconds(FocusMotion.follow))
                        guard !Task.isCancelled, !controller.isFollowing else { return }
                        controller.followCurrentLyrics()
                    }
                }
            }
            .background {
                MelismaClockBridge(controller: controller, visible: visible)
                    .allowsHitTesting(false)
            }
            .onChange(of: player.captionSource, initial: true) {
                // The viewport is keyed by track and mounted only after
                // CaptionFile has published its resolved timeline.
                follow?.cancel()
                let document = MelismaFocus.document(player.lyrics, duration: player.current?.duration ?? 0)
                let sample = MelismaSample(clock: player.clock, playing: player.playing && visible,
                                           advanceMS: player.captionChoice.advanceMS)
                controller.install(document: document, time: sample.time, playing: sample.playing)
            }
            .onChange(of: visible) { if !visible { follow?.cancel() } }
            .onDisappear { follow?.cancel() }
    }
}

struct MelismaSample: Equatable {
    let time: TimeInterval
    let playing: Bool
    let generation: Int
    let lyricTap: Bool
    let advanceMS: Int

    init(clock: PlaybackClock, playing: Bool, advanceMS: Int) {
        time = max(0, clock.captionTime)
        // The kit extrapolates a running clock between samples. Do not let it
        // run ahead while a negative caption advance is still counting down.
        self.playing = playing && clock.captionTime >= 0
        generation = clock.seekGeneration
        lyricTap = clock.lastSeekWasLyricTap
        self.advanceMS = advanceMS
    }

    func needsSeek(from previous: Self?) -> Bool {
        guard let previous else { return true }
        return generation != previous.generation || advanceMS != previous.advanceMS
    }

    func seekMotion(from previous: Self?, reduceMotion: Bool) -> LyricsSeekMotion {
        guard !reduceMotion, lyricTap, let previous, previous.generation != generation,
              previous.advanceMS == advanceMS else { return .immediate }
        return .cascade
    }
}

/// Only this leaf subscribes to the high-frequency clock. A hidden window
/// drops the observation entirely; the first visible sample snaps to audio.
private struct MelismaClockBridge: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: LyricsController
    let visible: Bool

    var body: some View {
        let sample = visible ? MelismaSample(clock: player.clock, playing: player.playing,
                                             advanceMS: player.captionChoice.advanceMS) : nil
        Color.clear.onChange(of: sample, initial: true) { previous, next in
            if let next {
                controller.synchronize(time: next.time, playing: next.playing, seek: next.needsSeek(from: previous),
                                       motion: next.seekMotion(from: previous, reduceMotion: reduceMotion))
            } else if let previous {
                controller.synchronize(time: previous.time, playing: false)
            }
        }
    }
}
