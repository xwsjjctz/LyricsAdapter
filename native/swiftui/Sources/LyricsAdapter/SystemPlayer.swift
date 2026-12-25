// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import MediaPlayer

/// Publish changes, not 60 Hz ticks: macOS advances elapsed time at playbackRate.
@MainActor final class SystemPlayer {
    private var commands: [(MPRemoteCommand, Any)] = []
    private var artworkTask: Task<Void, Never>?
    private var published: Track.ID?
    private let center = MPNowPlayingInfoCenter.default()

    func connect(to player: Player) {
        let remote = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (Player) -> Void) {
            let token = command.addTarget { [weak player] _ in
                guard let player else { return .commandFailed }
                Task { @MainActor in action(player) }
                return .success
            }
            commands.append((command, token))
        }
        bind(remote.togglePlayPauseCommand) { $0.toggle() }
        bind(remote.playCommand) { $0.playCurrent() }
        bind(remote.pauseCommand) { $0.pause() }
        bind(remote.nextTrackCommand) { $0.step(1) }
        bind(remote.previousTrackCommand) { $0.step(-1) }
        let seek = remote.changePlaybackPositionCommand
        let token = seek.addTarget { [weak player] event in
            guard let player, let position = event as? MPChangePlaybackPositionCommandEvent,
                  position.positionTime.isFinite else { return .commandFailed }
            let time = position.positionTime
            Task { @MainActor in player.seek(time) }
            return .success
        }
        commands.append((seek, token))
    }

    func update(track: Track, elapsed: Double, playing: Bool) {
        // Restoring a paused session must not take over another app's Now Playing.
        guard published != nil || playing else { return }
        var info = center.nowPlayingInfo ?? [:]
        if published != track.id {
            published = track.id
            info = [:]
            artworkTask?.cancel()
            artworkTask = Task { [weak self] in
                guard let cg = await Artwork.shared.image(for: track),
                      !Task.isCancelled, let self, published == track.id else { return }
                let image = NSImage(cgImage: cg, size: .zero)
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                var updated = center.nowPlayingInfo ?? [:]
                updated[MPMediaItemPropertyArtwork] = art
                center.nowPlayingInfo = updated
            }
        }
        // A background tag repair can update labels without changing the audio or artwork.
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.artist
        info[MPMediaItemPropertyAlbumTitle] = track.album
        info[MPMediaItemPropertyPlaybackDuration] = track.duration > 0 ? track.duration : nil
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    func disconnect() {
        for (command, token) in commands { command.removeTarget(token) }
        commands.removeAll()
        clear()
    }

    func clear() {
        artworkTask?.cancel()
        if published != nil {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            published = nil
        }
    }
}
