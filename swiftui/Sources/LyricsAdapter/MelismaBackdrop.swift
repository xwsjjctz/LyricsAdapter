// SPDX-License-Identifier: GPL-3.0-only
import MelismaBackground
import SwiftUI

struct MelismaBackdrop: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    let visible: Bool
    @State private var artwork: CGImage?

    var body: some View {
        let moving = visible && player.focus && player.playing && !reduceMotion
        let config = BackdropConfiguration(flowSpeed: reduceMotion ? 0 : 1,
                                           crossfadeDuration: reduceMotion ? 0 : BackdropFade.duration,
                                           preferredFramesPerSecond: 60, pauseWhenIdle: true)
        // Keep the view across track changes for the built-in crossfade. Sample
        // energy on the Metal display loop, not in the SwiftUI body.
        Group {
            if let image = artwork
                ?? Artwork.shared.cached(track, pixels: 256)
                ?? Artwork.shared.cached(track, pixels: 512)
                ?? Artwork.shared.cached(track, pixels: 128) {
                MelismaBackdropView(artwork: image, configuration: config, isPlaying: moving) { [clock = player.clock] in
                    moving ? BackdropAudioEnergy(level: Float(clock.level)) : .zero
                }
            } else {
                Color(white: 0.12)
            }
        }
        .task(id: track.artworkID) {
            let next = await Artwork.shared.image(for: track, pixels: 256)
            guard !Task.isCancelled else { return }
            artwork = next
        }
    }
}
