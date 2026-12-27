// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation

/// Own the AVPlayer observers with the resource loader. Player accepts events
/// only from its current transport (including after an A → B → A switch).
@MainActor final class StreamPlayback {
    enum Event { case ready, running(Bool), duration(Double), metadata(M4AMovie), finished, failed }
    private var inspection: Task<Void, Never>?
    private let source: RemoteAudioSource
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var changed: ((Event) -> Void)?
    private var seeking = false
    private var seekID = 0

    init(_ request: StreamRequest) throws {
        source = try RemoteAudioSource(url: request.url, headers: request.headers)
    }

    func observe(_ action: @escaping (Event) -> Void) {
        changed = action
        inspection = Task { [weak self, metadata = source.metadata] in
            for await movie in metadata {
                guard !Task.isCancelled else { return }
                self?.changed?(.metadata(movie))
            }
        }
        guard let item = source.player.currentItem else { action(.failed); return }
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    switch item.status {
                    case .readyToPlay: self?.changed?(.ready)
                    case .failed: self?.changed?(.failed)
                    default: break
                    }
                }
            },
            item.observe(\.duration, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    let seconds = item.duration.seconds
                    if seconds.isFinite && seconds > 0 { self?.changed?(.duration(seconds)) }
                }
            },
            source.player.observe(\.timeControlStatus, options: .new) { [weak self] player, _ in
                Task { @MainActor in self?.changed?(.running(player.timeControlStatus == .playing)) }
            }
        ]
        let center = NotificationCenter.default
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            notifications.append(center.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.changed?(name == AVPlayerItem.didPlayToEndTimeNotification ? .finished : .failed)
                }
            })
        }
    }

    func setVolume(_ volume: Float) { source.player.volume = volume }
    func play() { source.player.play() }
    func pause() { source.player.pause() }

    var elapsed: Double? {
        let time = source.player.currentTime().seconds
        return !seeking && time.isFinite ? max(0, time) : nil
    }

    func seek(_ seconds: Double) {
        seekID &+= 1
        let id = seekID
        seeking = true
        source.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000),
                           toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                if self?.seekID == id { self?.seeking = false }
            }
        }
    }

    func close() {
        changed = nil
        inspection?.cancel()
        observations.removeAll()
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications.removeAll()
        source.player.pause()
        source.cancel()
    }
}
