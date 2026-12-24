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
    static let formats = ["mp3", "flac"]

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
        if formats.contains(url.pathExtension.lowercased()) {
            let fields = await AudioTagEditor.fields(at: url)
            if let title = fields["TITLE"], !title.isEmpty {
                return Track(url: url, title: title, artist: fields["ARTIST"] ?? "未知歌手",
                             album: fields["ALBUM"] ?? "", duration: duration)
            }
        }
        let tags = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey, _ fallback: String) async -> String {
            guard let tag = tags.first(where: { $0.commonKey == key }),
                  let text = try? await tag.load(.stringValue), !text.isEmpty else { return fallback }
            return text
        }
        return await Track(url: url, title: string(.commonKeyTitle, url.deletingPathExtension().lastPathComponent),
                           artist: string(.commonKeyArtist, "未知歌手"), album: string(.commonKeyAlbumName, ""),
                           duration: duration)
    }
}

/// Bounded decoded thumbnails, shared by the wall, controls and focus view.
actor Artwork {
    static let shared = Artwork()

    // NSCache supports concurrent access. Only a cache hit may return on the
    // rendering thread: all file access and decoding stays on the actor.
    private final class Thumbnails: NSCache<NSString, CGImage>, @unchecked Sendable {}
    private nonisolated let cache = Thumbnails()

    init() {
        cache.totalCostLimit = 40 * 1024 * 1024
    }

    private nonisolated func cacheKey(_ track: Track, _ pixels: Int) -> NSString {
        let key = track.url.isFileURL || track.artworkURL != nil ? track.id : "placeholder"
        return "\(pixels):\(key)" as NSString
    }

    nonisolated func cached(_ track: Track, pixels: Int) -> CGImage? {
        cache.object(forKey: cacheKey(track, pixels))
    }

    static func bundled(_ name: String) -> URL? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: name, withExtension: "webp", subdirectory: "Covers")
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
    @State private var painted: (id: Track.ID, image: CGImage)?

    var body: some View {
        GeometryReader { geo in
            // Never carry an old portrait across a metadata change. A
            // same-track wall or control thumbnail can bridge the full decode.
            let displayed = painted?.id == track.id ? painted?.image : nil
            if let artwork = displayed ?? Artwork.shared.cached(track, pixels: pixels)
                ?? Artwork.shared.cached(track, pixels: 512) ?? Artwork.shared.cached(track, pixels: 128) {
                Image(decorative: artwork, scale: 1)
                    .resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
            } else {
                Color(white: 0.12)
            }
        }
        .clipped()
        .task(id: "\(pixels):\(track.id)") {
            guard let next = await Artwork.shared.image(for: track, pixels: pixels), !Task.isCancelled else { return }
            painted = (track.id, next)
        }
    }
}
