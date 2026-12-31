// SPDX-License-Identifier: GPL-3.0-only
// Native catalog; interaction references and differences are listed in NOTICES.md.
import Foundation
import CoreGraphics

/// A playlist owns references, not copies of tracks, artwork or lyrics.
struct Playlist: Identifiable, Codable {
    let id: UUID
    var name: String
    var ids: [Track.ID]
}

struct ProviderPlaylistID: Hashable, Codable, Sendable {
    let pluginID: String
    let playlistID: String
}

struct ProviderPlaylist {
    let id: ProviderPlaylistID
    let source: String
    let info: PluginPlaylist
}

enum Shelf: Hashable, Codable {
    case source(Library)
    case playlist(UUID)
    case cloud(CloudProviderChoice)
    case provider(ProviderPlaylistID)
    case electronPlaylist

    var isRemote: Bool {
        switch self {
        case .electronPlaylist, .cloud, .provider, .source(.cloud), .source(.online): true
        default: false
        }
    }

    var playlistID: UUID? {
        if case let .playlist(id) = self { return id }
        return nil
    }
}

enum Grouping: String, CaseIterable, Codable {
    case all = "全部", artist = "歌手", album = "专辑"

    func labels(for track: Track) -> [String] {
        switch self {
        case .all: return []
        case .album: return [track.album.isEmpty ? "未知专辑" : track.album]
        case .artist:
            let parts = track.artist.components(separatedBy: CharacterSet(charactersIn: "/&、"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            var seen = Set<String>()
            return parts.isEmpty ? ["未知歌手"] : parts.filter { seen.insert($0).inserted }
        }
    }
}

struct GroupFilter: Codable, Hashable {
    var grouping: Grouping = .all
    var name: String?
}

/// The playing route does not follow the browser until the user starts a song.
struct Route: Hashable, Codable {
    var shelf: Shelf
    var filter = GroupFilter()
}

struct BrowserPage: Hashable {
    let route: Route
    let list: Bool
}

struct Catalog {
    private(set) var local: [Track] = []
    private(set) var playlists: [Playlist] = []
    private var lookup: [Track.ID: Track] = [:]
    private var remoteLists: [Shelf: RemotePlaylist] = [:]
    private var providerOrder: [ProviderPlaylistID] = []
    private(set) var providers: [ProviderPlaylistID: ProviderPlaylist] = [:]
    private var importedNames: [ProviderPlaylistID: String] = [:]
    private var importedCovers: [ProviderPlaylistID: CGImage] = [:]

    mutating func setImportedEdits(_ libraries: [String: ElectronQueues]) {
        importedNames.removeAll()
        importedCovers.removeAll()
        for (plugin, library) in libraries {
            for edit in library.edits {
                let id = ProviderPlaylistID(pluginID: plugin, playlistID: edit.id)
                importedNames[id] = edit.name
                importedCovers[id] = edit.thumbnail()
            }
        }
    }

    func importedCover(_ shelf: Shelf) -> CGImage? {
        guard case let .provider(id) = shelf else { return nil }
        return importedCovers[id]
    }

    var online: RemotePlaylist { remoteLists[.source(.online)] ?? RemotePlaylist() }

    mutating func replace(_ list: RemotePlaylist?, for shelf: Shelf) {
        guard shelf.isRemote else { return }
        remoteLists[shelf] = list
    }

    func remoteList(for shelf: Shelf) -> RemotePlaylist? { remoteLists[shelf] }

    mutating func replaceProviders(_ lists: [ProviderPlaylist]) {
        // A new login can reuse playlist IDs. Never reuse another account's songs.
        for id in providerOrder { remoteLists[.provider(id)] = nil }
        providerOrder = lists.map(\.id)
        providers = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
    }

    init(local: [Track] = [], playlists: [Playlist] = []) {
        append(local)
        var seen = Set<UUID>()
        for var playlist in playlists where seen.insert(playlist.id).inserted {
            var ids = Set<Track.ID>()
            playlist.ids = playlist.ids.filter { lookup[$0] != nil && ids.insert($0).inserted }
            self.playlists.append(playlist)
        }
    }

    var libraryShelves: [Shelf] {
        online.tracks.isEmpty ? [.source(.local)] : [.source(.local), .source(.online)]
    }
    var cloudShelves: [Shelf] { CloudProviderChoice.allCases.map(Shelf.cloud).filter { remoteLists[$0] != nil } }
    var playlistShelves: [Shelf] {
        playlists.map { .playlist($0.id) } + cloudShelves + (remoteLists[.electronPlaylist] == nil ? [] : [.electronPlaylist]) + providerOrder.map(Shelf.provider)
    }
    var shelves: [Shelf] { libraryShelves + playlistShelves }

    func subtitle(_ shelf: Shelf) -> String {
        let total = count(shelf)
        let countLabel = L10n.resolvedLanguage() == .en ? (total == 1 ? "1 song" : "\(total) songs") : "\(total) 首"
        if case let .provider(id) = shelf, let source = providers[id]?.source {
            return "\(countLabel) · \(source)"
        }
        return countLabel
    }

    func count(_ shelf: Shelf) -> Int {
        if case let .provider(id) = shelf, remoteLists[shelf] == nil { return providers[id]?.info.songCount ?? 0 }
        return tracks(shelf).count
    }

    func title(_ shelf: Shelf) -> String {
        switch shelf {
        case .cloud(let provider): return provider.displayName(for: L10n.currentLanguageSnapshot())
        case .electronPlaylist: return L10n.resolvedLanguage() == .en ? "Electron playlist queue" : "Electron 歌单队列"
        case .provider(let id): return importedNames[id] ?? providers[id]?.info.name ?? "歌单"
        case .source(let library): return library.rawValue
        case .playlist(let id): return playlists.first { $0.id == id }?.name ?? "歌单"
        }
    }

    func tracks(_ shelf: Shelf) -> [Track] {
        switch shelf {
        case .source(.retired): return []
        case .source(.local): return local
        case .electronPlaylist, .cloud, .provider, .source(.cloud), .source(.online): return remoteLists[shelf]?.tracks ?? []
        case .playlist(let id): return playlists.first { $0.id == id }?.ids.compactMap { lookup[$0] } ?? []
        }
    }

    func tracks(_ route: Route) -> [Track] {
        let items = tracks(route.shelf)
        guard let name = route.filter.name else { return items }
        return items.filter { route.filter.grouping.labels(for: $0).contains(name) }
    }

    func groups(_ shelf: Shelf, by grouping: Grouping) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for track in tracks(shelf) {
            for key in grouping.labels(for: track) { counts[key, default: 0] += 1 }
        }
        return counts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    mutating func append(_ items: [Track]) {
        for track in items where track.url.isFileURL
            && track.duration.isFinite && track.duration > 0 && lookup[track.id] == nil {
            local.append(track)
            lookup[track.id] = track
        }
    }

    /// Match the entire previous row, not its old index or path alone: the
    /// user may have removed, reordered or re-imported it while reading tags.
    mutating func applyMetadata(_ changes: [Track: Track]) -> [Track] {
        var updated: [Track] = []
        for index in local.indices {
            guard let track = changes[local[index]], track.id == local[index].id else { continue }
            local[index] = track
            lookup[track.id] = track
            updated.append(track)
        }
        return updated
    }

    mutating func removeLocal(_ ids: Set<Track.ID>) {
        let removed = Set(local.lazy.map(\.id)).intersection(ids)
        local.removeAll { removed.contains($0.id) }
        for id in removed { lookup.removeValue(forKey: id) }
        for index in playlists.indices { playlists[index].ids.removeAll(where: removed.contains) }
    }

    /// Wall drops swap positions. List drops insert before/after the target.
    mutating func reorderLocal(_ from: Int, _ to: Int, after: Bool?) {
        guard from != to, local.indices.contains(from), local.indices.contains(to) else { return }
        if let after {
            let moved = local.remove(at: from)
            local.insert(moved, at: to + (after ? 1 : 0) - (from < to ? 1 : 0))
        } else {
            local.swapAt(from, to)
        }
    }
}
