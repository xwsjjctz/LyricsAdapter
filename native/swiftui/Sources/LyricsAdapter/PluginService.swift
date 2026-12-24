// SPDX-License-Identifier: GPL-3.0-only
// Native subset of src/shared/musicPlugin.ts and src/shared/onlineMusic.ts.
import Foundation

public struct PluginInfo: Identifiable, Sendable {
    public let id, name, version: String
    public let enabled: Bool
    public let capabilities: [String]
    public let unavailableReason: String?
    public var canSearch: Bool { enabled && unavailableReason == nil && capabilities.contains("search") }
    public var canStream: Bool { enabled && unavailableReason == nil && capabilities.contains("stream") }
    public var canFetchLyrics: Bool { enabled && unavailableReason == nil && capabilities.contains("lyrics") }
}

public enum PluginQuality: String, Codable, Sendable {
    case k128 = "128", k320 = "320", flac, m4a
}

public struct PluginSong: Decodable, Sendable {
    public struct Singer: Decodable, Sendable {
        public let name: String
        public let mid: String?
    }

    public let songmid, songname: String
    public let singer: [Singer]
    public let albumname, albummid, mediaMid: String?
    public let interval: TimeInterval?
    private let coverUrl, coverUrlFullSize: String?

    public var coverURL: URL? {
        [coverUrlFullSize, coverUrl].compactMap { $0 }.compactMap(URL.init(string:)).first(where: validPluginURL)
    }
}

private func validPluginURL(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
}

/// Metadata only. The caller owns playback, range requests and cancellation; no URL is fetched here.
public struct PluginStream: Decodable, Sendable {
    public let url: URL
    public let bitrate: String
    public let quality: PluginQuality
    public let headers: [String: String]

    fileprivate var valid: Bool {
        let allowed = ["referer", "user-agent", "origin", "accept", "accept-language"]
        return validPluginURL(url) && !bitrate.isEmpty &&
            Set(headers.keys.map { $0.lowercased() }).count == headers.count &&
            headers.allSatisfy { key, value in
                allowed.contains(key.lowercased()) && value.utf8.count <= 4096 &&
                value.utf8.allSatisfy { (32...126).contains($0) }
            }
    }
}

/// Raw CaptionFile fields. A provider returning null has no lyrics for this song.
public struct PluginLyrics: Sendable {
    public let fields: [String: String]
}

private struct OnlineLyricsResult: Decodable {
    let lyrics: String
    let wordLyrics, wordLyricsFormat: String?
}

struct PluginPreview: Sendable {
    let manifest: PluginManifest
    let packageDigest: String
    let replacing: Bool
}

public actor PluginService {
    public static let shared = PluginService()
    private let store: PluginStore
    private let node: URL?
    private let timeout: TimeInterval
    // A new stream must not fail just because the previous song's cancelled
    // lyrics request is still exiting. Keep the global process cap.
    private var running: [UUID: (plugin: String, process: PluginProcess)] = [:]

    init(directory: URL = .applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUI/Plugins"),
         node: URL? = PluginProcess.node, timeout: TimeInterval = 30) {
        store = PluginStore(directory: directory)
        self.node = node
        self.timeout = timeout
    }

    public func list() throws -> [PluginInfo] {
        try store.approvals().map { id, approval in
            do {
                let manifest = try store.load(id, approved: approval).manifest
                let blocked = manifest.blocked ?? (node == nil ? PluginError.noNode : nil)
                return PluginInfo(id: id, name: manifest.name, version: manifest.version, enabled: approval.enabled,
                                  capabilities: manifest.capabilities, unavailableReason: blocked?.localizedDescription)
            } catch {
                // Never fall back to unknown code; keep damaged installations removable.
                return PluginInfo(id: id, name: id, version: "", enabled: false, capabilities: [],
                                  unavailableReason: error.localizedDescription)
            }
        }.sorted { $0.id < $1.id }
    }

    func install(from url: URL, confirm: @MainActor @Sendable (PluginPreview) -> Bool) async throws {
        let package = try PluginPackage(url: url)
        let id = package.manifest.id
        let previous = try store.approvals()[id]
        let preview = PluginPreview(manifest: package.manifest, packageDigest: package.packageDigest,
                                    replacing: previous != nil)
        guard await confirm(preview) else { return }
        try Task.checkCancellation()
        try store.install(package, replacing: previous)
        stop(id)
    }

    func setEnabled(_ enabled: Bool, for id: String) throws {
        if enabled && node == nil { throw PluginError.noNode }
        if !enabled { stop(id) }
        try store.setEnabled(enabled, for: id)
    }

    func uninstall(_ id: String) throws {
        stop(id)
        try store.uninstall(id)
    }

    private func stop(_ id: String) {
        for (token, request) in running where request.plugin == id {
            running.removeValue(forKey: token)?.process.stop()
        }
    }

    public func search(pluginID: String, query: String, limit: Int = 20) async throws -> [PluginSong] {
        guard (1...100).contains(limit), !query.isEmpty, query.utf8.count <= 4096 else { throw PluginError.invalidRequest }
        let songs: [PluginSong] = try await call(pluginID, method: "search", args: [query, limit])
        guard songs.count <= limit, songs.allSatisfy({
            !$0.songmid.isEmpty && $0.songmid.utf8.count <= 4096 && !$0.songname.isEmpty &&
            (0...Double(Int32.max)).contains($0.interval ?? 0)
        }) else { throw PluginError.invalidResult }
        return songs
    }

    public func resolveStream(pluginID: String, songmid: String, quality: PluginQuality = .k320,
                              mediaMid: String? = nil) async throws -> PluginStream {
        guard !songmid.isEmpty, songmid.utf8.count <= 4096, (mediaMid?.utf8.count ?? 0) <= 4096 else {
            throw PluginError.invalidRequest
        }
        var args = [songmid, quality.rawValue]
        if let mediaMid { args.append(mediaMid) }
        let stream: PluginStream = try await call(pluginID, method: "stream", args: args)
        guard stream.valid else { throw PluginError.invalidResult }
        return stream
    }

    public func lyrics(pluginID: String, songmid: String) async throws -> PluginLyrics {
        guard !songmid.isEmpty, songmid.utf8.count <= 4096 else { throw PluginError.invalidRequest }
        let result: OnlineLyricsResult? = try await call(pluginID, method: "lyrics", args: [songmid])
        var fields: [String: String] = [:]
        if let text = result?.lyrics, !text.isEmpty { fields["LYRICS"] = text }
        // As in lrcParser.ts, keep the fallback even for an unrecognised word timing format.
        if let text = result?.wordLyrics, !text.isEmpty, let format = result?.wordLyricsFormat,
           format == "qrc" || format == "yrc" {
            fields[format.uppercased()] = text
        }
        return PluginLyrics(fields: fields)
    }

    private func call<T: Decodable>(_ id: String, method: String, args: [Any]) async throws -> T {
        guard let approval = try store.approvals()[id] else { throw PluginError.unavailable }
        guard approval.enabled else { throw PluginError.disabled }
        guard running.count < 4 else { throw PluginError.busy }
        let (manifest, code) = try store.load(id, approved: approval)
        if let blocked = manifest.blocked { throw blocked }
        guard manifest.capabilities.contains(method) else { throw PluginError.unsupported }
        guard let node else { throw PluginError.noNode }
        var request = try JSONSerialization.data(withJSONObject: [
            "id": id, "main": manifest.main, "method": method, "args": args
        ])
        request.append(10)
        request.append(code)
        try Task.checkCancellation()
        let process = try PluginProcess(node: node)
        let token = UUID()
        running[token] = (id, process)
        defer { running.removeValue(forKey: token) }
        let data = try await process.response(to: request, timeout: timeout)
        try Task.checkCancellation()
        guard running[token]?.process === process else { throw CancellationError() }
        guard let result = try? JSONDecoder().decode(T.self, from: data) else { throw PluginError.invalidResult }
        return result
    }
}
