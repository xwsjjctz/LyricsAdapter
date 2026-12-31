// SPDX-License-Identifier: GPL-3.0-only
// Playback and browsing semantics adapted from LyricsAdapter; see NOTICES.md.
import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

enum PlayMode: String, Codable, CaseIterable {
    case order = "顺序播放", shuffle = "随机播放", repeatOne = "单曲循环"

    var symbol: String {
        switch self {
        case .order: "repeat"
        case .shuffle: "shuffle"
        case .repeatOne: "repeat.1"
        }
    }

    var next: Self {
        switch self {
        case .order: .shuffle
        case .shuffle: .repeatOne
        case .repeatOne: .order
        }
    }
}

struct Preferences: Codable {
    static let lyricSizeRange = 24.0...42.0

    static func clampedLyricSize(_ size: Double) -> Double {
        min(lyricSizeRange.upperBound, max(lyricSizeRange.lowerBound, size))
    }

    var volume = 0.5
    var muted = false
    var mode = PlayMode.order
    var list = false
    var lyricSize = 42.0
    var lineGap = 36.0
    var blur = 80.0
    var blurLyrics = true
    var wordSync = true
    var menuLyrics = false // Keep the legacy field for older readers. The desktop item is always present.
    var flowingBackdrop: Bool?
    var backdropOpacity: Double?
    var glassExpansion: Bool?
    var lightAppearance: Bool?
    var shortcuts: ShortcutPreferences?
    var language: AppLanguage?
    var onlineQuality: PluginQuality?
    var hiddenPlaylists: Set<Shelf>?
}

/// Optional additions keep the original 0.1 session readable. Never replace an
/// unreadable session with an empty one if decoding fails.
struct Session: Codable {
    var local: [Track]
    var library: Library
    var activeID: String
    var time: Double
    var preferences: Preferences
    var playlists: [Playlist]?
    var shelf: Shelf?
    var active: Route?
    var filters: [Shelf: GroupFilter]?
    var captions: [Track.ID: CaptionChoice]?

    static let database = URL.applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUI/library.sqlite")
    static let previous = URL.applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUIDemo/session.json")

    static func read(_ file: URL, previous: URL?) throws -> Session? {
        for url in [file, previous].compactMap({ $0 }) {
            do {
                let saved = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
                // Do not turn a malformed legacy library into a valid, empty SQLite profile.
                guard saved.local.allSatisfy({ $0.url.isFileURL && $0.duration.isFinite && $0.duration > 0 })
                else { throw CocoaError(.fileReadCorruptFile) }
                return saved
            } catch CocoaError.fileReadNoSuchFile {
                continue
            }
        }
        return nil
    }
}

/// Only views consuming the audio clock need to refresh on each tick.
@Observable final class PlaybackClock {
    var time: TimeInterval = 0
    var captionTime: TimeInterval = 0
    private(set) var level = 0.0
    private(set) var posterLevel = 0.0
    @ObservationIgnored private var peak = 0.12
    @ObservationIgnored private var envelope = 0.0
    var line = -1
    private(set) var seekGeneration = 0
    private(set) var lastSeekWasLyricTap = false

    /// Preserve the raw backdrop level. Adapt the poster to each recording
    /// with a fast attack and a softer release, independent of the frame rate.
    func updateMeter(_ sample: Double, elapsed: Double) {
        level = sample.isFinite ? min(1, max(0, sample)) : 0
        let dt = min(0.1, max(0, elapsed))
        peak = max(0.12, level, peak * exp(-dt / 8))
        let ratio = max(0, level - 0.016) / (peak - 0.016)
        let target = ratio * ratio
        envelope += (target - envelope) * (1 - exp(-dt * (target > envelope ? 16 : 5)))
        let next = (envelope * 64).rounded() / 64
        if next != posterLevel { posterLevel = next }
    }

    func resetMeter() {
        level = 0
        peak = 0.12
        envelope = 0
        posterLevel = 0
    }

    func markSeek(lyricTap: Bool = false) {
        resetMeter()
        lastSeekWasLyricTap = lyricTap
        seekGeneration &+= 1
    }
    private(set) var continuing: Set<Int> = []
    @ObservationIgnored private var overlapEnds: [Int: Double] = [:]
    @ObservationIgnored private var nextEnd = Double.infinity

    /// Only a line boundary, expiry or time discontinuity can change the set
    /// of earlier lines still being sung. Do not redraw every row on each tick.
    func position(_ seconds: Double, lyrics: [LyricLine], discontinuity: Bool) {
        let index = Lyrics.index(at: seconds, in: lyrics)
        let rebuild = discontinuity || index < line
        let oldIndex = line
        if index != line { line = index }
        guard rebuild || oldIndex != index || seconds >= nextEnd else { return }
        if rebuild { overlapEnds.removeAll(keepingCapacity: true) }
        else { overlapEnds = overlapEnds.filter { $0.value > seconds } }
        let start = rebuild ? 0 : max(0, oldIndex)
        if index > start {
            for i in start..<index where lyrics[i].end > seconds {
                overlapEnds[i] = lyrics[i].end
            }
        }
        nextEnd = overlapEnds.values.min() ?? .infinity
        let live = Set(overlapEnds.keys)
        if live != continuing { continuing = live }
    }
}

enum Panel {
    case music, commands, managePlaylists, settings, credits, online
    var isPalette: Bool { self == .music || self == .commands || self == .managePlaylists }
}

@MainActor @Observable final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var catalog = Catalog()
    private(set) var shelf: Shelf = .source(.local) {
        didSet {
            guard oldValue != shelf else { return }
            let available = Set(visibleShelves)
            recentShelves = ([oldValue] + recentShelves.filter { $0 != oldValue })
                .filter { $0 != shelf && available.contains($0) }
            cycleChoice = nil
        }
    }
    private(set) var active = Route(shelf: .source(.local))
    private var filters: [Shelf: GroupFilter] = [:]
    private var captionChoices: [Track.ID: CaptionChoice] = [:]
    private(set) var captionSource = ""
    private(set) var m4aAudio: M4AAudio?
    var audioQuality: String {
        guard let audio = m4aAudio else { return "" }
        if audio.codec == "ALAC", L10n.resolvedLanguage(for: language) == .zhHans {
            return audio.rate > 48_000 ? "高解析度无损" : "无损"
        }
        return audio.quality
    }
    var selecting = false
    var selection: Set<Track.ID> = []
    var pendingRemoval: Set<Track.ID> = []
    @ObservationIgnored private var recentShelves: [Shelf] = []
    private(set) var cycleOrder: [Shelf] = []
    private(set) var cycleModifier: NSEvent.ModifierFlags = []
    var cycleChoice: Shelf?
    @ObservationIgnored var scrollOffsets: [BrowserPage: CGFloat] = [:]
    @ObservationIgnored private var catalogChanged = false
    @ObservationIgnored private let systemPlayer = SystemPlayer()
    @ObservationIgnored private var menuBarLyrics: MenuBarLyrics?
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var snapshotURL: URL?
    var profileReady: Bool { store?.mergeFailed == false }
    private(set) var current: Track?
    private(set) var playing = false
    private(set) var preparing = false
    private(set) var lyrics: [LyricLine] = []
    private(set) var importStatus: String?
    var accountImportStatus: String?
    var preferences = Preferences() {
        didSet {
            if preferences.volume != oldValue.volume || preferences.muted != oldValue.muted {
                audio?.volume = outputVolume
                stream?.setVolume(outputVolume)
            }
            if preferences.list != oldValue.list { endSelection() }
        }
    }
    var focus = false {
        didSet { if focus && current == nil { focus = false } }
    }
    var panel: Panel?
    var recordingShortcut = false
    var message: String?
    var locateRequest = 0
    let clock = PlaybackClock()

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var captions: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var removedDuringRepair = Set<Track.ID>()
    @ObservationIgnored private var playWhenReady = false

    var local: [Track] { catalog.local }
    var listFilter: GroupFilter { filters[shelf] ?? GroupFilter() }
    var filter: GroupFilter { preferences.list ? listFilter : GroupFilter() }
    var browser: Route { Route(shelf: shelf, filter: filter) }
    var tracks: [Track] { catalog.tracks(browser) }
    private var queue: [Track] {
        if current?.url.isFileURL == false { return streamQueue.tracks }
        return catalog.tracks(active)
    }
    var captionChoice: CaptionChoice { current.flatMap { captionChoices[$0.id] } ?? CaptionChoice() }
    var canManage: Bool { shelf == .source(.local) && !tracks.isEmpty }
    var canReorder: Bool { shelf == .source(.local) && !selecting && filter.grouping == .all }
    var shortcuts: ShortcutPreferences {
        get { preferences.shortcuts ?? ShortcutPreferences() }
        set {
            preferences.shortcuts = newValue.hasCustomBindings ? newValue : nil
            save()
        }
    }
    var language: AppLanguage {
        get { preferences.language ?? .system }
        set {
            preferences.language = newValue == .system ? nil : newValue
            L10n.currentLanguage = newValue
            L10n.applySystemMenuLocalization(for: newValue)
            L10n.localizeMainMenu(language: newValue)
            save()
        }
    }
    private var outputVolume: Float { VolumeCurve.outputGain(for: preferences.volume, muted: preferences.muted) }

    // The app always uses SQLite. An explicit JSON-only profile remains a
    // portable snapshot; neither kind of private profile reads the app's files.
    init(databaseURL: URL? = nil, sessionURL: URL? = nil, previousURL: URL? = nil, electronDatabaseURL: URL? = nil) {
        super.init()
        do {
            let saved: Session?
            if databaseURL == nil, let sessionURL {
                saved = try Session.read(sessionURL, previous: previousURL)
                snapshotURL = sessionURL
            } else {
                let database = databaseURL ?? Session.database
                let legacy = sessionURL ?? database.deletingLastPathComponent().appending(path: "session.json")
                let previous = previousURL ?? (databaseURL == nil ? Session.previous : nil)
                let electronDB = electronDatabaseURL ?? (databaseURL == nil ? ElectronMigration.defaultDatabaseURL : nil)
                let library = try LibraryStore(
                    databaseURL: database,
                    sessionURL: legacy,
                    previousURL: previous,
                    electronDatabaseURL: electronDB
                )
                saved = try library.read()
                store = library
                if library.mergeFailed {
                    message = "未能合并 Electron 曲库，已保留原曲库，下次启动会重试。"
                } else if databaseURL == nil, electronDatabaseURL == nil {
                    ElectronUpdateCache.cleanAfterUpgrade()
                }
            }
            if let saved {
                catalog = Catalog(local: saved.local, playlists: saved.playlists ?? [])
                preferences = saved.preferences
                preferences.blur = min(80, max(40, preferences.blur))
                preferences.lyricSize = Preferences.clampedLyricSize(preferences.lyricSize)
                preferences.lineGap = min(48, max(12, preferences.lineGap))
                preferences.volume = min(1, max(0, preferences.volume))
                L10n.currentLanguage = preferences.language ?? .system
                shelf = saved.shelf ?? .source(saved.library)
                if shelf.isRemote { shelf = .source(.local) }
                if !visibleShelves.contains(shelf) { shelf = .source(.local) }
                filters = (saved.filters ?? [:]).filter { !$0.key.isRemote && catalog.shelves.contains($0.key) }
                let localIDs = Set(local.map(\.id))
                captionChoices = (saved.captions ?? [:]).filter { localIDs.contains($0.key) }
                if let track = local.first(where: { $0.id == saved.activeID }) {
                    current = track
                    active = saved.active ?? Route(shelf: .source(.local))
                    clock.time = max(0, track.duration == ElectronMigration.placeholderDuration
                                     ? saved.time : min(saved.time, track.duration))
                } else {
                    current = local.first
                }
                reconcile()
                catalogChanged = false
            }
        } catch {
            // No writer is installed until the entire profile has been read.
            message = "无法读取原有曲库或会话，已保留文件。本次更改不会保存，请退出后检查存档。"
        }
        systemPlayer.connect(to: self)
        if let current {
            load(current, at: clock.time, autoplay: false)
        }
        if !local.isEmpty {
            metadataTask = Task(priority: .utility) { [weak self, restored = local] in
                var repairs = await Importer.metadataRepairs(in: restored)
                guard let self else { return }
                defer {
                    metadataTask = nil
                    removedDuringRepair.removeAll()
                }
                guard !Task.isCancelled, !repairs.isEmpty else { return }
                // A removed URL may already have been re-imported with identical
                // placeholders but different file contents.
                if !removedDuringRepair.isEmpty {
                    repairs = repairs.filter { !self.removedDuringRepair.contains($0.key.id) }
                }
                let updated = catalog.applyMetadata(repairs)
                guard !updated.isEmpty else { return }
                // Updating displayed labels must not restart audio, lyrics, or the playback clock.
                if let current = self.current, let replacement = repairs[current] {
                    self.current = replacement
                    syncSystem()
                }
                if let snapshot = localResume, let replacement = repairs[snapshot.track] {
                    localResume?.track = replacement
                }
                reconcile()
                save(metadataUpdates: updated)
            }
        }
    }

    // Only local ids and times are written to the local session database.
    // Remote credentials and temporary download links never enter the index.
    @ObservationIgnored private var localResume: (track: Track, time: Double, route: Route)?
    @ObservationIgnored private var streamQueue = RemotePlaylist()
    @ObservationIgnored private var stream: StreamPlayback?
    @ObservationIgnored private var downloading: Task<Void, Never>?
    private(set) var downloadProgress: Double?
    var editing: Track?

    // Keep the full catalog available to playback, locate and visibility management.
    var visiblePlaylistShelves: [Shelf] {
        let hidden = preferences.hiddenPlaylists ?? []
        return catalog.playlistShelves.filter { !hidden.contains($0) }
    }
    var visibleShelves: [Shelf] { catalog.libraryShelves + visiblePlaylistShelves }

    // Freeze recency for the whole gesture. Only a committed visit changes it.
    func cyclePlaylist(reverse: Bool, modifier: NSEvent.ModifierFlags) {
        let visible = visibleShelves
        var available = Set(visible)
        if cycleChoice == nil {
            cycleOrder = ([shelf] + recentShelves + visible).filter { available.remove($0) != nil }
            cycleModifier = modifier
        } else {
            cycleOrder.removeAll { !available.contains($0) }
        }
        guard !cycleOrder.isEmpty else { cycleChoice = nil; return }
        let index = cycleOrder.firstIndex(of: cycleChoice ?? shelf) ?? (reverse ? 0 : -1)
        cycleChoice = cycleOrder[(index + cycleOrder.count + (reverse ? -1 : 1)) % cycleOrder.count]
    }

    func commitCycle(_ selected: Shelf? = nil) {
        let destination = selected ?? cycleChoice
        cycleChoice = nil
        guard let destination, visibleShelves.contains(destination) else { return }
        browse(destination)
    }

    func togglePlaylistVisibility(_ item: Shelf) {
        guard catalog.playlistShelves.contains(item) else { return }
        var hidden = preferences.hiddenPlaylists ?? []
        if !hidden.insert(item).inserted { hidden.remove(item) }
        preferences.hiddenPlaylists = hidden.isEmpty ? nil : hidden
        if cycleChoice == item { cycleChoice = nil }
        save()
    }

    @ObservationIgnored private var importedQueues = Set<Shelf>()
    @ObservationIgnored private var loadedPluginIDs = Set<String>()
    private(set) var playlistRevision = 0
    func retryPlaylistSongs() { playlistRevision += 1 }
    private(set) var playlistFailures: [String] = []
    private(set) var loadingSongs: ProviderPlaylistID?
    private(set) var failedSongs: ProviderPlaylistID?

    func refreshPlaylists(using service: PluginService = .shared, loadRemote: Bool = true) async {
        var lists: [ProviderPlaylist] = []
        var failures: [String] = []
        do {
            let libraries = try await service.importedLibraries()
            guard !Task.isCancelled else { return }
            if Set(libraries.keys) != loadedPluginIDs {
                _ = installQueues(libraries, service: service, resume: false)
            }
            guard loadRemote else { return }
            let plugins = try await service.list()
            for plugin in plugins where plugin.canLoadPlaylists {
                guard !Task.isCancelled else { return }
                do {
                    let entries = try await service.playlists(pluginID: plugin.id)
                    lists += entries.map {
                        ProviderPlaylist(id: ProviderPlaylistID(pluginID: plugin.id, playlistID: $0.id),
                                         source: plugin.name, info: $0)
                    }
                } catch {
                    failures.append(plugin.name)
                }
            }
        } catch {
            failures.append("插件")
        }
        guard !Task.isCancelled else { return }
        playlistFailures = failures
        catalog.replaceProviders(lists)
        if case .provider = shelf, !catalog.shelves.contains(shelf) {
            shelf = catalog.online.tracks.isEmpty ? .source(.local) : .source(.online)
        }
        if let cycleChoice, !catalog.shelves.contains(cycleChoice) { self.cycleChoice = nil }
        playlistRevision += 1
    }

    func loadPlaylistSongs(using service: PluginService = .shared) async {
        failedSongs = nil
        loadingSongs = nil
        guard case let .provider(id) = shelf, let entry = catalog.providers[id],
              catalog.remoteList(for: shelf) == nil else { return }
        loadingSongs = id
        defer { if !Task.isCancelled { loadingSongs = nil } }
        do {
            let songs = try await service.playlistSongs(id, count: entry.info.songCount)
            guard !Task.isCancelled, shelf == .provider(id) else { return }
            catalog.replace(.online(songs, from: id.pluginID, using: service), for: shelf)
        } catch {
            if !Task.isCancelled { failedSongs = id }
        }
    }

    // Search results, downloads and provider playlists are not playback history.
    func addOnlineSong(_ entry: RemoteSong, playNow: Bool) {
        var list = catalog.online
        list.append(entry)
        if playNow {
            showRemote(list, library: .online)
            play(entry.track)
        } else {
            importedQueues.remove(.source(.online))
            catalog.replace(list, for: .source(.online))
        }
    }

    func showRemote(_ list: RemotePlaylist, library: Library) {
        guard library == .cloud || library == .online else { return }
        if library == .cloud { connectCloud(list, .pan123); return }
        importedQueues.remove(.source(.online))
        if list.tracks.isEmpty {
            catalog.replace(nil, for: .source(.online))
            if cycleChoice == .source(.online) { cycleChoice = nil }
            if shelf == .source(.online) { browse(.source(.local)) }
            return
        }
        catalog.replace(list, for: .source(library))
        browse(.source(library))
        setFilter(GroupFilter())
    }

    // Rebuild resolvers, never streams. Only an untouched first-run player can
    // switch to the imported selection. Manual import must not interrupt audio.
    func restoreElectronLibrary(_ result: ElectronAccounts.Result, service: PluginService = .shared,
                                automatic: Bool = false) async throws -> Int {
        let libraries = try await service.importedLibraries()
        let resume = automatic && store?.startedFromElectron == true && !playing && !playWhenReady
            && current?.url.isFileURL != false && shelf == .source(.local)
        var hidden = preferences.hiddenPlaylists ?? []
        for (plugin, library) in result.libraries {
            for edit in library.edits where edit.hidden {
                hidden.insert(.provider(ProviderPlaylistID(pluginID: plugin, playlistID: edit.id)))
            }
        }
        preferences.hiddenPlaylists = hidden.isEmpty ? nil : hidden
        let count = restoreElectronCloud(result, resume: resume)
        let restored = installQueues(libraries, service: service, resume: resume)
        save()
        return count + restored
    }

    @discardableResult
    private func installQueues(_ libraries: [String: ElectronQueues], service: PluginService, resume: Bool) -> Int {
        loadedPluginIDs = Set(libraries.keys)
        catalog.setImportedEdits(libraries)
        var count = 0
        for (slot, destination) in [("online", Shelf.source(.online)), ("playlist", .electronPlaylist)] {
            guard importedQueues.contains(destination) || catalog.remoteList(for: destination) == nil else { continue }
            var rows: [(String, ElectronQueues.Entry)] = []
            for (plugin, library) in libraries {
                for item in library.tracks where item.slot == slot { rows.append((plugin, item)) }
            }
            var list = RemotePlaylist()
            var selected: (Track, Double)?
            for (plugin, entry) in rows.sorted(by: { $0.1.position < $1.1.position }) {
                guard let song = entry.song(plugin: plugin, service: service) else { continue }
                list.append(song)
                if let time = entry.resume { selected = (song.track, time) }
            }
            if list.tracks.isEmpty {
                importedQueues.remove(destination)
                catalog.replace(nil, for: destination)
                if shelf == destination { browse(.source(.local)) }
                continue
            }
            importedQueues.insert(destination)
            catalog.replace(list, for: destination)
            count += list.tracks.count
            if resume, let (track, time) = selected {
                selectImported(track, in: list, on: destination, time: time)
            }
        }
        return count
    }

    private func selectImported(_ track: Track, in list: RemotePlaylist, on destination: Shelf, time: Double) {
        if let current, current.url.isFileURL { localResume = (current, clock.time, active) }
        streamQueue = list
        active = Route(shelf: destination)
        load(track, at: time, autoplay: false)
    }

    func restoreElectronCloud(_ result: ElectronAccounts.Result, resume: Bool = false) -> Int {
        var count = 0
        if let account = result.webdav, catalog.remoteList(for: .cloud(.pan123)) == nil {
            let songs = result.cloud.compactMap { item in
                item.webdavPath.flatMap { WebDAVSong.imported(path: $0, account: account) }
            }
            let list = CloudSettingsState.remotePlaylist(from: songs)
            if !list.tracks.isEmpty { catalog.replace(list, for: .cloud(.pan123)) }
            if resume, let selected = result.cloud.first(where: { $0.resume != nil }),
               let time = selected.resume, let path = selected.webdavPath,
               let song = WebDAVSong.imported(path: path, account: account),
               let track = CloudSettingsState.remotePlaylist(from: [song]).tracks.first {
                selectImported(track, in: list, on: .cloud(.pan123), time: time)
            }
            count += list.tracks.count
        }
        if result.driveFolder != nil, catalog.remoteList(for: .cloud(.gdrive)) == nil {
            let files = result.cloud.compactMap { item -> GDriveAudioFile? in
                guard let id = item.gdriveFileId, GDriveClient.isValidFileId(id),
                      let name = item.fileName, GDriveClient.isAudioFileName(name) else { return nil }
                return GDriveAudioFile(id: id, name: name, size: 0, modifiedTime: nil,
                                       lyricsFileId: item.gdriveLrcFileId, lyricsExtension: "lrc")
            }
            let list = GDriveClient().remotePlaylist(from: files)
            if !list.tracks.isEmpty { catalog.replace(list, for: .cloud(.gdrive)) }
            if resume, let selected = result.cloud.first(where: { $0.resume != nil }),
               let time = selected.resume, let file = files.first(where: { $0.id == selected.gdriveFileId }),
               let track = GDriveClient().remotePlaylist(from: [file]).tracks.first {
                selectImported(track, in: list, on: .cloud(.gdrive), time: time)
            }
            count += list.tracks.count
        }
        return count
    }

    func connectCloud(_ songs: [WebDAVSong]) {
        let entries = songs.compactMap { song in
            RemoteSong(library: .cloud, key: song.id, title: song.title) { _ in
                StreamRequest(url: song.url, headers: song.headers)
            }
        }
        connectCloud(RemotePlaylist(entries), .pan123)
    }

    func connectCloud(_ playlist: RemotePlaylist, _ provider: CloudProviderChoice) {
        let destination = Shelf.cloud(provider)
        if playlist.tracks.isEmpty && active.shelf == destination {
            let snapshot = localResume
            let track = local.first { $0.id == snapshot?.track.id } ?? local.first
            active = snapshot?.route ?? Route(shelf: .source(.local))
            load(track, at: track?.id == snapshot?.track.id ? snapshot?.time ?? 0 : 0, autoplay: false)
            reconcile()
        }
        if playlist.tracks.isEmpty {
            catalog.replace(nil, for: destination)
            if shelf == destination { shelf = .source(.local) }
        } else {
            catalog.replace(playlist, for: destination)
            browse(destination)
            setFilter(GroupFilter())
        }
    }

    func cancelDownload() { downloading?.cancel() }

    func download(_ track: Track, quality: PluginQuality, from results: RemotePlaylist? = nil) {
        guard track.library == .online, downloading == nil,
              let resolve = (results ?? catalog.remoteList(for: shelf))?.resolver(for: track) else { return }
        downloadProgress = 0
        downloading = Task { [self] in
            defer { downloading = nil; downloadProgress = nil }
            do {
                let request = try await resolve(quality)
                try Task.checkCancellation()
                let ext: String
                switch request.quality {
                case .flac: ext = "flac"
                case .k128, .k320: ext = "mp3"
                case .m4a: ext = "m4a"
                case nil: ext = request.url.pathExtension.lowercased()
                }
                guard Importer.formats.contains(ext) else {
                    message = "下载地址未提供可识别的 MP3、FLAC 或 M4A 格式。"
                    return
                }
                let picker = NSSavePanel()
                picker.allowedContentTypes = [UTType(filenameExtension: ext)].compactMap { $0 }
                picker.nameFieldStringValue = track.title.replacingOccurrences(of: "/", with: "-") + "." + ext
                guard picker.runModal() == .OK, let target = picker.url else { return }
                try await RemoteAudioDownload.save(url: request.url, headers: request.headers, to: target) { [weak self] p in
                    Task { @MainActor in
                        guard let self, self.downloading != nil else { return }
                        self.downloadProgress = min(1, max(0, p))
                    }
                }
                try Task.checkCancellation()
                if importStatus != nil { message = "下载已完成，当前正在导入其他曲目，请稍后手动导入。" }
                else { add([target], browseAfterImport: false) }
            } catch {
                if !Task.isCancelled { message = "下载失败，请检查网络并选择未被占用的文件名。" }
            }
        }
    }

    // Like streamProtocol.ts, retry missing 320kbps links at 128kbps then M4A.
    // Never fall back on cancellation, denied access or an invalid response.
    private func playbackRequest(_ resolve: RemoteSong.Resolver) async throws -> StreamRequest {
        if let quality = preferences.onlineQuality, quality != .k320, current?.library == .online {
            try Task.checkCancellation()
            return try await resolve(quality)
        }
        for quality: PluginQuality in [.k320, .k128] {
            try Task.checkCancellation()
            do { return try await resolve(quality) }
            catch PluginError.failed { continue }
        }
        try Task.checkCancellation()
        return try await resolve(.m4a)
    }

    private func prepareStream(_ track: Track) {
        loading = Task { [self] in
            do {
                guard let resolve = streamQueue.resolver(for: track) else { throw URLError(.badURL) }
                try Task.checkCancellation()
                let request = try await playbackRequest(resolve)
                try Task.checkCancellation()
                let transport = try StreamPlayback(request)
                stream = transport
                if let fetch = request.lyrics { refreshLyrics(fetch) }
                transport.setVolume(outputVolume)
                transport.observe { [weak self, weak transport] event in
                    guard let self, let transport, self.stream === transport else { return }
                    self.handle(event, from: transport)
                }
            } catch {
                if !Task.isCancelled { streamFailed() }
            }
        }
    }

    private func updateStreamTrack(_ track: Track) {
        current = track
        streamQueue.update(track)
        if var list = catalog.remoteList(for: active.shelf), list.resolver(for: track) != nil {
            list.update(track)
            catalog.replace(list, for: active.shelf)
        }
        syncSystem()
    }

    private func handle(_ event: StreamPlayback.Event, from transport: StreamPlayback) {
        switch event {
        case .ready:
            preparing = false
            if clock.time > 0 { transport.seek(clock.time) }
            if playWhenReady { resume() }
        case .running(let advancing):
            if !playWhenReady { return }
            if advancing {
                preparing = false
                if !playing { startClock() }
            } else {
                preparing = true
                if playing { stopClock() }
            }
        case .duration(let seconds):
            guard let item = current, abs(item.duration - seconds) > 0.001 else { return }
            updateStreamTrack(Track(url: item.url, title: item.title, artist: item.artist, album: item.album,
                                    duration: seconds, artworkURL: item.artworkURL, embeddedCover: item.embeddedCover))
        case .metadata(let movie):
            guard let item = current else { return }
            m4aAudio = movie.audio
            let tags = movie.audio.tags
            let cover = movie.cover.map { Artwork.shared.remember($0) } ?? item.embeddedCover
            let enriched = Track(url: item.url,
                title: item.library == .cloud || item.title.isEmpty ? (tags["TITLE"] ?? item.title) : item.title,
                artist: item.artist.isEmpty ? (tags["ARTIST"] ?? tags["ALBUMARTIST"] ?? "") : item.artist,
                album: item.album.isEmpty ? (tags["ALBUM"] ?? "") : item.album,
                duration: item.duration, artworkURL: item.artworkURL, embeddedCover: cover)
            if enriched != item { updateStreamTrack(enriched) }
            if !movie.lyrics.isEmpty {
                Task { [weak self, weak transport, fields = movie.lyrics] in
                    let result = await CaptionFile.online(fields, duration: item.duration)
                    guard let self, let transport, self.stream === transport else { return }
                    self.publishCaptions(result, embedded: true)
                }
            }
        case .finished:
            guard playWhenReady else { return }
            stopClock()
            preparing = false
            playWhenReady = false
            step(1, automatic: true)
        case .failed: streamFailed()
        }
    }

    private func streamFailed() {
        stream?.close()
        stream = nil
        stopClock()
        preparing = false
        playWhenReady = false
        message = "无法播放此曲目，请检查连接或刷新音乐来源。"
    }

    func save(metadataUpdates: [Track] = []) {
        guard store != nil || snapshotURL != nil else { return }
        let remote = current?.url.isFileURL == false
        let session = Session(local: local, library: .local, activeID: (remote ? localResume?.track.id : current?.id) ?? "",
                              time: remote ? localResume?.time ?? 0 : clock.time,
                              preferences: preferences, playlists: catalog.playlists,
                              shelf: shelf.isRemote ? .source(.local) : shelf, active: remote ? localResume?.route : active,
                              filters: filters.filter { !$0.key.isRemote }, captions: captionChoices)
        do {
            if let store {
                try store.save(session, catalogChanged: catalogChanged, metadataUpdates: metadataUpdates)
            } else if let snapshotURL {
                try FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try JSONEncoder().encode(session).write(to: snapshotURL, options: .atomic)
            }
            catalogChanged = false
        } catch {
            if !metadataUpdates.isEmpty { catalogChanged = true } // Retry the repaired catalog on the next save.
            message = "无法保存曲库或播放进度，请检查应用支持目录的写入权限。"
        }
    }

    func chooseFiles(directory: Bool = false) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = directory
        picker.canChooseFiles = !directory
        picker.allowsMultipleSelection = true
        if !directory {
            picker.allowedContentTypes = Importer.formats.compactMap { UTType(filenameExtension: $0) }
        }
        picker.prompt = directory ? "导入文件夹" : "导入文件"
        if picker.runModal() == .OK { add(picker.urls) }
    }

    func add(_ urls: [URL], browseAfterImport: Bool = true) {
        guard importStatus == nil else { return }
        importStatus = "正在查找音乐…"
        let existing = Set(local.map(\.id))
        Task {
            let scan = await Task.detached {
                Importer.scan(urls, excluding: existing)
            }.value
            let files = scan.files
            var additions: [Track] = []
            for (index, file) in files.enumerated() {
                importStatus = "正在导入 \(index + 1) / \(files.count)"
                if let track = await Importer.track(at: file) { additions.append(track) }
            }
            importStatus = nil
            if additions.isEmpty {
                message = "没有新增曲目。请检查是否已导入，或选择可播放的 MP3、FLAC 或 M4A 文件。"
                return
            }
            catalog.append(additions)
            catalogChanged = true
            if browseAfterImport {
                browse(.source(.local))
                setFilter(GroupFilter())
            }
            if current == nil, let first = local.first {
                active = Route(shelf: .source(.local))
                load(first, at: 0, autoplay: false)
            }
            if scan.truncated || files.count > additions.count {
                var report = "已导入 \(additions.count) 首。"
                if files.count > additions.count { report += "另有 \(files.count - additions.count) 个文件无法读取。" }
                if scan.truncated { report += "已达扫描上限，部分目录或文件尚未导入。" }
                message = report
            }
            save()
        }
    }

    func play(_ track: Track) {
        if !track.url.isFileURL {
            guard let remote = catalog.remoteList(for: shelf), remote.resolver(for: track) != nil else { return }
            if let current, current.url.isFileURL { localResume = (current, clock.time, active) }
            streamQueue = remote.filtered(by: filter)
        }
        active = browser
        start(track)
    }

    private func start(_ track: Track) {
        if track.id == current?.id {
            if !playing { resume() }
        } else {
            load(track, at: 0, autoplay: true)
        }
    }

    func toggle() {
        if playing || (preparing && playWhenReady) { pause() }
        else { resume() }
    }

    func playCurrent() {
        if !playing { resume() }
    }

    func pause() {
        playWhenReady = false
        if let stream {
            stream.pause()
            preparing = false
            if let time = stream.elapsed { updateTime(time) }
            if playing { stopClock() }
            save()
            return
        }
        guard playing else { return }
        audio?.pause()
        if let audio { updateTime(audio.currentTime) }
        stopClock()
        save()
    }

    func installMenuBarLyrics() {
        guard menuBarLyrics == nil else { return }
        menuBarLyrics = MenuBarLyrics(player: self)
        // The last window's SwiftUI hierarchy may already be gone at quit.
        NotificationCenter.default.addObserver(self, selector: #selector(applicationWillTerminate(_:)),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func applicationWillTerminate(_ notification: Notification) { terminate() }

    func terminate() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.willTerminateNotification, object: nil)
        menuBarLyrics?.stop()
        menuBarLyrics = nil
        metadataTask?.cancel()
        if playing { pause() } else { save() }
        loading?.cancel()
        captions?.cancel()
        downloading?.cancel()
        stream?.close()
        stream = nil
        systemPlayer.disconnect()
    }

    func step(_ delta: Int, automatic: Bool = false) {
        let items = queue
        guard let current, let index = items.firstIndex(where: { $0.id == current.id }) else { return }
        if (automatic && preferences.mode == .repeatOne) || items.count == 1 {
            seek(0, start: true)
            return
        }
        let offset = preferences.mode == .shuffle ? Int.random(in: 1..<items.count) : delta
        start(items[(index + offset + items.count) % items.count])
    }

    func seek(_ seconds: Double, start: Bool = false, lyricTap: Bool = false) {
        guard let current, seconds.isFinite else { return }
        let time = min(max(0, seconds), max(0, current.duration - 0.01))
        clock.markSeek(lyricTap: lyricTap)
        audio?.currentTime = time
        stream?.seek(time)
        updateTime(time, discontinuity: true)
        if start && !playing { resume() }
        else { syncSystem() }
    }

    func setVolume(_ value: Double) {
        preferences.volume = max(0, min(1, value))
        preferences.muted = false
    }

    func toggleLibraryLayout() {
        preferences.list.toggle()
        focus = false
    }

    func locate() {
        if let track = current, !track.url.isFileURL,
           !catalog.tracks(active).contains(where: { $0.id == track.id }) {
            if !catalog.shelves.contains(active.shelf) { active.shelf = .source(.online) }
            catalog.replace(streamQueue, for: active.shelf)
        }
        browse(active.shelf)
        if preferences.list { setFilter(active.filter) }
        scrollOffsets[BrowserPage(route: browser, list: preferences.list)] = nil
        locateRequest += 1
    }

    func browse(_ destination: Shelf) {
        guard catalog.shelves.contains(destination) else { return }
        endSelection()
        shelf = destination
        panel = nil
        focus = false
    }

    func setFilter(_ filter: GroupFilter) {
        endSelection()
        filters[shelf] = filter
    }

    func showCategory(_ category: Grouping, _ name: String? = nil) {
        preferences.list = true
        setFilter(GroupFilter(grouping: category, name: name))
        panel = nil
        focus = false
    }

    func playAll(shuffle: Bool) {
        let visible = tracks
        guard let track = shuffle ? visible.randomElement() : visible.first else { return }
        if shuffle { preferences.mode = .shuffle }
        play(track)
    }

    func select(_ track: Track) {
        guard canManage else { return }
        selecting = true
        if !selection.insert(track.id).inserted { selection.remove(track.id) }
    }

    func endSelection() {
        selection.removeAll()
        selecting = false
        pendingRemoval.removeAll()
    }

    func removeSelected(_ ids: Set<Track.ID>, from source: Shelf) {
        guard shelf == source, shelf == .source(.local), !ids.isEmpty else { return }
        let removingCurrent = current.map { ids.contains($0.id) } ?? false
        let wasPlaying = playing || (preparing && playWhenReady)
        var successor: Track?
        if removingCurrent, let current {
            let items = queue
            if let at = items.firstIndex(where: { $0.id == current.id }) {
                successor = (items.dropFirst(at + 1) + items.prefix(at)).first { !ids.contains($0.id) }
            }
        }
        if let snapshot = localResume, ids.contains(snapshot.track.id) { localResume = nil }
        if metadataTask != nil { removedDuringRepair.formUnion(ids) }
        catalog.removeLocal(ids)
        catalogChanged = true
        for id in ids { captionChoices.removeValue(forKey: id) }
        endSelection()
        if removingCurrent {
            load(successor ?? local.first, at: 0, autoplay: wasPlaying)
        }
        reconcile()
        save()
    }

    /// Keep the playing identity when ordering changes; fall back to the source
    /// if a restored playlist or its current entry no longer exists.
    private func reconcile() {
        for (key, filter) in filters where filter.name != nil {
            if catalog.tracks(Route(shelf: key, filter: filter)).isEmpty {
                filters[key] = GroupFilter(grouping: filter.grouping)
            }
        }
        if current == nil || !queue.contains(where: { $0.id == current?.id }) {
            active = Route(shelf: .source(.local))
        }
    }

    func reorder(from: Int, to: Int, after: Bool?) {
        guard canReorder else { return }
        catalog.reorderLocal(from, to, after: after)
        catalogChanged = true
        save()
    }

    func seekLyric(_ line: LyricLine) {
        seek(line.time - Double(captionChoice.advanceMS) / 1000, start: true, lyricTap: true)
    }

    private func refreshLyrics(_ fetch: (@Sendable () async throws -> [String: String])? = nil) {
        captions?.cancel()
        guard let track = current else { return }
        let preferred = captionChoice.url
        captions = Task {
            let result: (source: String, lines: [LyricLine])
            if let fetch {
                let fields = (try? await fetch()) ?? [:]
                guard !Task.isCancelled else { return }
                result = await CaptionFile.online(fields, duration: current?.duration ?? 0)
            } else {
                let local = await CaptionFile.prepared(for: track, preferred: preferred)
                guard !Task.isCancelled, current?.id == track.id else { return }
                m4aAudio = local.audio
                result = (local.source, local.lines)
            }
            guard !Task.isCancelled, current?.id == track.id else { return }
            publishCaptions(result, embedded: false)
        }
    }

    // Either request can finish first. On ties prefer the provider / sidecar.
    private func publishCaptions(_ result: (source: String, lines: [LyricLine]), embedded: Bool) {
        if current?.url.isFileURL == false {
            let next = CaptionFile.rank(result.lines), previous = CaptionFile.rank(lyrics)
            guard next > previous || (next == previous && !embedded) else { return }
        }
        lyrics = result.lines
        captionSource = embedded && result.source == "在线歌词" ? "内嵌歌词" : result.source
        updateTime(clock.time, discontinuity: true)
    }

    // Opening the file and priming the decoder can block the first frames
    // of a poster expansion. Hand the new player to the main actor only once.
    private nonisolated static func openLocalAudio(_ url: URL, autoplay: Bool) async throws -> sending AVAudioPlayer {
        try Task.checkCancellation()
        let sound = try AVAudioPlayer(contentsOf: url)
        try Task.checkCancellation()
        if autoplay { sound.prepareToPlay() }
        try Task.checkCancellation()
        return sound
    }

    private func load(_ track: Track?, at time: Double, autoplay: Bool) {
        loading?.cancel()
        captions?.cancel()
        audio?.stop()
        audio = nil
        stream?.close()
        stream = nil
        if track?.url.isFileURL != false {
            localResume = nil
            streamQueue = RemotePlaylist()
        }
        stopClock()
        current = track
        m4aAudio = nil
        lyrics = []
        captionSource = ""
        updateTime(time, discontinuity: true)
        preparing = track != nil
        playWhenReady = autoplay && track != nil
        guard let track else {
            focus = false
            systemPlayer.clear()
            return
        }
        if track.url.isFileURL { refreshLyrics() } else { captionSource = "暂无歌词" }
        syncSystem()
        if !track.url.isFileURL {
            // A paused migration must not execute plugin code, resolve a URL
            // or read credentials until the user explicitly presses play.
            if autoplay { prepareStream(track) } else { preparing = false }
            return
        }
        loading = Task {
            do {
                let sound = try await Self.openLocalAudio(track.url, autoplay: autoplay)
                guard !Task.isCancelled, current?.id == track.id else { return }
                sound.delegate = self
                sound.isMeteringEnabled = true
                sound.volume = outputVolume
                if clock.time > 0 { sound.currentTime = clock.time }
                audio = sound
                preparing = false
                if playWhenReady { resume() }
            } catch {
                guard !Task.isCancelled else { return }
                preparing = false
                message = "无法播放《\(track.title)》。请确认文件存在且系统支持该音频格式。"
            }
        }
    }

    private func resume() {
        guard let current else { return }
        if let stream {
            playWhenReady = true
            preparing = true
            stream.play()
            return
        }
        if preparing {
            playWhenReady = true
            return
        }
        guard let audio else {
            load(current, at: clock.time, autoplay: true)
            return
        }
        guard audio.play() else {
            message = "播放失败，请检查当前音频输出设备。"
            return
        }
        startClock()
    }

    private func startClock() {
        playing = true
        syncSystem()
        ticker?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopClock() {
        ticker?.invalidate()
        ticker = nil
        clock.resetMeter()
        playing = false
        syncSystem()
    }

    private func syncSystem() {
        menuBarLyrics?.update(self, force: true)
        guard let current else { return }
        systemPlayer.update(track: current, elapsed: clock.time, playing: playing)
    }

    @objc private func tick() {
        guard let currentTime = audio?.currentTime ?? stream?.elapsed else { return }
        let elapsed = currentTime - clock.time
        let jumped = abs(elapsed) >= 0.35
        if jumped { clock.markSeek() }
        updateTime(currentTime, discontinuity: jumped)
        if let audio {
            audio.updateMeters()
            var power: Float = -160
            for channel in 0..<audio.numberOfChannels {
                power = max(power, audio.averagePower(forChannel: channel))
            }
            clock.updateMeter(pow(10, Double(power) / 32), elapsed: elapsed)
        } else {
            clock.updateMeter(stream?.meterLevel ?? 0, elapsed: elapsed)
        }
    }

    private func updateTime(_ time: Double, discontinuity: Bool = false) {
        clock.time = time
        let captionTime = time + Double(captionChoice.advanceMS) / 1000
        clock.captionTime = captionTime
        clock.position(captionTime, lyrics: lyrics, discontinuity: discontinuity)
        menuBarLyrics?.update(self, force: discontinuity)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.audio else { return }
            self.stopClock()
            if flag { self.step(1, automatic: true) }
            else { self.message = "音频解码中断，请尝试其他曲目。" }
        }
    }
}
