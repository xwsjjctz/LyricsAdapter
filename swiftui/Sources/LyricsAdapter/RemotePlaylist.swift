// SPDX-License-Identifier: GPL-3.0-only
// Based on LyricsAdapter's library slots and the stream/playlist separation in
// usePlayerController.ts. Credentials live only in a request, never in Track.
import CryptoKit
import Foundation

struct StreamRequest {
    let url: URL
    let headers: [String: String]
    var quality: PluginQuality? = nil
    var lyrics: (@Sendable () async throws -> [String: String])? = nil
}

struct RemoteSong {
    typealias Resolver = @MainActor (PluginQuality) async throws -> StreamRequest

    let track: Track
    let resolve: Resolver

    init?(library: Library, key: String, title: String, artist: String = "", album: String = "",
          duration: Double = 0, artworkURL: URL? = nil, resolve: @escaping Resolver) {
        guard library == .cloud || library == .online, !key.isEmpty else { return nil }
        var locator = URLComponents()
        locator.scheme = library == .cloud ? "lyricsadapter-cloud" : "lyricsadapter-online"
        locator.host = "track"
        locator.path = "/" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let url = locator.url else { return nil }
        track = Track(url: url, title: title, artist: artist, album: album,
                      duration: duration.isFinite ? max(0, duration) : 0, artworkURL: artworkURL)
        self.resolve = resolve
    }
}

/// Kept in memory separately from the local library. A playing list is a
/// snapshot: browsing another source or replacing search results cannot steal it.
struct RemotePlaylist {
    private(set) var tracks: [Track] = []
    private var resolvers: [Track.ID: RemoteSong.Resolver] = [:]

    init(_ entries: [RemoteSong] = []) {
        for entry in entries { append(entry) }
    }

    mutating func append(_ entry: RemoteSong) {
        guard resolvers[entry.track.id] == nil else { return }
        tracks.append(entry.track)
        resolvers[entry.track.id] = entry.resolve
    }

    func resolver(for track: Track) -> RemoteSong.Resolver? { resolvers[track.id] }

    func filtered(by filter: GroupFilter) -> RemotePlaylist {
        guard let name = filter.name else { return self }
        var copy = self
        copy.tracks = tracks.filter { filter.grouping.labels(for: $0).contains(name) }
        return copy
    }

    mutating func update(_ track: Track) {
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        tracks[index] = track
    }
}
