// SPDX-License-Identifier: GPL-3.0-only
// Import ordering and limits adapted from electron/services/audioFolderScan.ts.
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct Track: Identifiable, Codable, Hashable, Sendable {
    let url: URL
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    // Transient online artwork must never be part of a persisted track.
    var artworkURL: URL? = nil
    var embeddedCover: UUID? = nil
    var artworkID: String { embeddedCover?.uuidString ?? id }
    private enum CodingKeys: String, CodingKey { case url, title, artist, album, duration }

    // Remote identities are opaque locators, never stream URLs, headers or
    // credentials. A refreshed signed URL must not change the selected row.
    var id: String { url.isFileURL ? url.path : url.absoluteString }
    var library: Library {
        switch url.scheme {
        case "lyricsadapter-cloud": return .cloud
        case "lyricsadapter-online": return .online
        default: return .local
        }
    }

    func matches(_ search: String) -> Bool {
        guard !search.isEmpty else { return true }
        let name = [title, artist, album].joined(separator: " ")
        if name.localizedStandardContains(search) { return true }
        guard search.first?.isASCII == true,
              let pinyin = name.applyingTransform(.toLatin, reverse: false) else { return false }
        let syllables = pinyin.split(separator: " ")
        return syllables.joined().localizedStandardContains(search)
            || String(syllables.compactMap(\.first)).localizedStandardContains(search)
    }
}

enum Library: String, Codable, CaseIterable {
    case local = "本地", cloud = "云端", online = "在线"
    // Decode old per-source filter keys without merging them into the local key.
    case retired = "试听曲库"
    static var allCases: [Self] { [.local, .cloud, .online] }
}

enum Importer {
    static let formats = ["mp3", "flac", "m4a"]

    struct Scan {
        var files: [URL] = []
        var truncated = false
    }

    /// Preserve the order of selected roots. Within each directory visit files
    /// first and then subdirectories in natural order, without following links.
    static func scan(_ roots: [URL], excluding existing: Set<String> = [],
                     maxFiles: Int = 20_000, maxFolders: Int = 50_000) -> Scan {
        var seen = existing
        var visited = Set<String>()
        var result = Scan()
        var pending = roots.filter(\.isFileURL).reversed().map(\.standardizedFileURL)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func append(_ url: URL) {
            guard formats.contains(url.pathExtension.lowercased()),
                  seen.insert(url.path).inserted else { return }
            guard result.files.count < maxFiles else { result.truncated = true; return }
            result.files.append(url)
        }

        while let url = pending.popLast(), !result.truncated {
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
            if info.isRegularFile == true {
                if !url.lastPathComponent.hasPrefix(".") { append(url) }
                continue
            }
            guard info.isDirectory == true, visited.insert(url.path).inserted else { continue }
            guard visited.count <= maxFolders else { result.truncated = true; break }
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
            var folders: [URL] = []
            for entry in entries.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                guard let values = try? entry.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
                // Foundation may return /private/var for a /var selection. Keep
                // the path identity identical to dropping the same file directly.
                let child = url.appending(component: entry.lastPathComponent,
                                         directoryHint: values.isDirectory == true ? .isDirectory : .notDirectory)
                if values.isDirectory == true { folders.append(child) }
                else if values.isRegularFile == true { append(child) }
                if result.truncated { break }
            }
            pending.append(contentsOf: folders.reversed())
        }
        return result
    }

    static func track(at url: URL) async -> Track? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration > 0 else { return nil }
        let fallback = Track(url: url, title: url.deletingPathExtension().lastPathComponent,
                             artist: "未知歌手", album: "", duration: duration)
        return await fillingMetadata(of: fallback, asset: asset)
    }

    /// A restored library may predate native tag reading. Only probe incomplete
    /// local rows, serially off the main actor. No folder scan, artwork or lyrics.
    static func metadataRepairs(in tracks: [Track]) async -> [Track: Track] {
        var changes: [Track: Track] = [:]
        for track in tracks {
            if Task.isCancelled { break }
            guard AudioTagEditor.isLocalFile(track.url),
                  formats.contains(track.url.pathExtension.lowercased()) else { continue }
            let updated = await fillingMetadata(of: track)
            if updated != track { changes[track] = updated }
        }
        return changes
    }

    private static func fillingMetadata(of track: Track, asset: AVURLAsset? = nil) async -> Track {
        let url = track.url
        let artistLabel = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumLabel = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let missingArtist = ["", "未知歌手", "未知艺术家", "Unknown Artist"].contains(artistLabel)
        let missingAlbum = ["", "未知专辑", "Unknown Album"].contains(albumLabel)
        let missingDuration = track.duration <= ElectronMigration.placeholderDuration + 0.0005
        // A title equal to the filename is also common on fully tagged files.
        // Only treat it as a legacy fallback when another label is missing.
        let missingTitle = track.title.allSatisfy(\.isWhitespace)
            || ((missingArtist || missingAlbum || missingDuration) && track.title == url.deletingPathExtension().lastPathComponent)
        guard missingArtist || missingAlbum || missingTitle || missingDuration else { return track }
        if asset == nil {
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return track }
        }

        // Do not lose artist/album when TITLE is absent, or skip the system
        // fallback for missing fields just because a title was present.
        let fields = await AudioTagEditor.fields(at: url, includeLyrics: false)
        var title = missingTitle ? fields["TITLE"] : track.title
        var artist = missingArtist ? (fields["ARTIST"] ?? fields["ALBUMARTIST"]) : track.artist
        var album = missingAlbum ? fields["ALBUM"] : track.album
        var duration = track.duration
        if !Task.isCancelled, title == nil || artist == nil || album == nil || missingDuration {
            let resolvedAsset = asset ?? AVURLAsset(url: url)
            if missingDuration,
               let loaded = try? await resolvedAsset.load(.duration).seconds,
               loaded.isFinite, loaded > 0 {
                duration = loaded
            }
            if title == nil || artist == nil || album == nil {
                let tags = (try? await resolvedAsset.load(.commonMetadata)) ?? []
                func string(_ key: AVMetadataKey) async -> String? {
                    guard let tag = tags.first(where: { $0.commonKey == key }),
                          let text = try? await tag.load(.stringValue), !text.allSatisfy(\.isWhitespace) else { return nil }
                    return text
                }
                if title == nil { title = await string(.commonKeyTitle) }
                if artist == nil { artist = await string(.commonKeyArtist) }
                if album == nil { album = await string(.commonKeyAlbumName) }
            }
        }
        return Track(url: url, title: title ?? track.title, artist: artist ?? track.artist,
                     album: album ?? track.album, duration: duration)
    }
}

/// Bounded decoded thumbnails, shared by the wall, controls and focus view.
actor Artwork {
    static let shared = Artwork()

    // NSCache supports concurrent access. Only a cache hit may return on the
    // rendering thread: all file access and decoding stays on the actor.
    private final class Thumbnails: NSCache<NSString, CGImage>, @unchecked Sendable {}
    private nonisolated let cache = Thumbnails()
    private final class Covers: NSCache<NSUUID, NSData>, @unchecked Sendable {}
    private nonisolated let covers = Covers()

    nonisolated func remember(_ data: Data) -> UUID {
        let id = UUID()
        covers.setObject(data as NSData, forKey: id as NSUUID, cost: data.count)
        return id
    }

    init() {
        cache.totalCostLimit = 40 * 1024 * 1024
        covers.totalCostLimit = 24 * 1024 * 1024
    }

    private nonisolated func cacheKey(_ track: Track, _ pixels: Int) -> NSString {
        let key = track.embeddedCover?.uuidString ?? (track.url.isFileURL || track.artworkURL != nil ? track.id : "placeholder")
        return "\(pixels):\(key)" as NSString
    }

    nonisolated func cached(_ track: Track, pixels: Int) -> CGImage? {
        cache.object(forKey: cacheKey(track, pixels))
    }

    nonisolated func cachedCover(_ url: URL) -> CGImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    func cover(_ url: URL) async -> CGImage? {
        if let image = cachedCover(url) { return image }
        guard let data = try? await OnlineArtwork.shared.data(for: url), !Task.isCancelled,
              let image = thumbnail(CGImageSourceCreateWithData(data as CFData, nil), pixels: 192) else { return nil }
        cache.setObject(image, forKey: url.absoluteString as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    static func bundled(_ name: String, ext: String = "webp") -> URL? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: name, withExtension: ext, subdirectory: "Covers")
    }

    private func thumbnail(_ source: CGImageSource?, pixels: Int) -> CGImage? {
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func image(for track: Track, pixels: Int = 896) async -> CGImage? {
        let key = cacheKey(track, pixels)
        if let cached = cache.object(forKey: key) { return cached }
        var result: CGImage?
        guard !Task.isCancelled else { return nil }
        let url = track.url
        if track.library == .online, let cover = track.artworkURL,
           let data = try? await OnlineArtwork.shared.data(for: cover) {
            guard !Task.isCancelled else { return nil }
            result = thumbnail(CGImageSourceCreateWithData(data as CFData, nil), pixels: pixels)
        }
        if result == nil, let id = track.embeddedCover, let data = covers.object(forKey: id as NSUUID) {
            result = thumbnail(CGImageSourceCreateWithData(data as CFData, nil), pixels: pixels)
        }
        if url.isFileURL, url.pathExtension.lowercased() == "flac", let data = FLACTags.picture(at: url) {
            result = thumbnail(CGImageSourceCreateWithData(data as CFData, nil), pixels: pixels)
        }
        if url.isFileURL, result == nil, let tags = try? await AVURLAsset(url: url).load(.commonMetadata),
           let item = tags.first(where: { $0.commonKey == .commonKeyArtwork }),
           let data = try? await item.load(.dataValue) {
            result = thumbnail(CGImageSourceCreateWithData(data as CFData, nil), pixels: pixels)
        }
        guard !Task.isCancelled else { return nil }
        if result == nil, let file = Self.bundled("default") {
            result = thumbnail(CGImageSourceCreateWithURL(file as CFURL, nil), pixels: pixels)
        }
        if let result {
            cache.setObject(result, forKey: key, cost: result.bytesPerRow * result.height)
        }
        return result
    }
}

struct Cover: View {
    let track: Track
    var pixels = 896
    var posterSize: CGSize?
    @State private var painted: (id: Track.ID, image: CGImage)?

    var body: some View {
        Group {
            // Never carry an old portrait across a metadata change. A
            // same-track wall or control thumbnail can bridge the full decode.
            let displayed = painted?.id == track.id ? painted?.image : nil
            let larger = posterSize != nil && pixels == 512 ? Artwork.shared.cached(track, pixels: 896) : nil
            if let artwork = displayed ?? larger ?? Artwork.shared.cached(track, pixels: pixels)
                ?? Artwork.shared.cached(track, pixels: 512) ?? Artwork.shared.cached(track, pixels: 128) {
                let image = Image(decorative: artwork, scale: 1).resizable().scaledToFill()
                if let posterSize {
                    image.modifier(PosterCrop(id: track.id, box: posterSize, image: CGSize(width: artwork.width, height: artwork.height)))
                } else {
                    GeometryReader { geo in
                        image.frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            } else {
                Color(white: 0.12)
            }
        }
        .clipped()
        .task(id: "\(pixels):\(track.artworkID)") {
            if posterSize != nil, pixels == 512, let larger = Artwork.shared.cached(track, pixels: 896) {
                painted = (track.id, larger)
                return
            }
            guard let next = await Artwork.shared.image(for: track, pixels: pixels), !Task.isCancelled else { return }
            painted = (track.id, next)
        }
    }
}
