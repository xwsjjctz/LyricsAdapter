// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ImageIO

/// Stored alongside the imported plugin. Never persist a stream URL, request
/// headers, cookies or a provider's executable code as part of the queue.
struct ElectronQueues: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let slot: String
        let position: Int
        let mid, title, artist, album: String
        let duration: Double
        let resume: Double?

        @MainActor func song(plugin: String, service: PluginService) -> RemoteSong? {
            RemoteSong(library: .online, key: plugin + "/" + mid, title: title, artist: artist,
                       album: album, duration: duration) { quality in
                let stream = try await service.resolveStream(pluginID: plugin, songmid: mid,
                                                             quality: quality, mediaMid: nil)
                return StreamRequest(url: stream.url, headers: stream.headers, quality: stream.quality,
                                     lyrics: { try await service.lyrics(pluginID: plugin, songmid: mid).fields })
            }
        }
    }

    struct Edit: Codable, Sendable {
        let id: String
        let name: String?
        let hidden: Bool
        let cover: Data?

        func thumbnail() -> CGImage? {
            guard let cover, cover.count <= 3 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(cover as CFData, nil),
                  let type = CGImageSourceGetType(source) as String?,
                  ["public.png", "public.jpeg", "org.webmproject.webp"].contains(type) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
            ] as CFDictionary)
        }
    }

    let tracks: [Entry]
    let edits: [Edit]
}
