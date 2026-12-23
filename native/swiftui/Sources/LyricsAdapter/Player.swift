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
    var volume = 0.5
    var muted = false
    var mode = PlayMode.order
    var list = false
    var lyricSize = 36.0
    var lineGap = 30.0
    var blur = 80.0
    var blurLyrics = true
    var wordSync = true
    var menuLyrics = false
    var flowingBackdrop: Bool?
    var backdropOpacity: Double?
    var glassExpansion: Bool?
}

/// Optional additions keep the original 0.1 session readable. Never replace an
/// unreadable session with an empty one if decoding fails.
private struct Session: Codable {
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

    static let file = URL.applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUI/session.json")
    static let previous = URL.applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUIDemo/session.json")
}

/// Only views consuming the audio clock need to refresh on each tick.
@Observable final class PlaybackClock {
    var time: TimeInterval = 0
    var captionTime: TimeInterval = 0
    var level = 0.0
    var line = -1
    var seekGeneration = 0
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

enum Panel { case music, commands, settings, credits }

@MainActor @Observable final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var catalog = Catalog()
    private(set) var shelf: Shelf = .source(.local)
    private(set) var active = Route(shelf: .source(.local))
    private var filters: [Shelf: GroupFilter] = [:]
    private var captionChoices: [Track.ID: CaptionChoice] = [:]
    private(set) var captionSource = ""
    var selecting = false
    var selection: Set<Track.ID> = []
    var pendingRemoval: Set<Track.ID> = []
    var cycleChoice: Shelf?
    @ObservationIgnored var scrollOffsets: [BrowserPage: CGFloat] = [:]
    @ObservationIgnored private var allowSaving = true
    @ObservationIgnored private let systemPlayer = SystemPlayer()
    @ObservationIgnored private let sessionFile: URL
    private(set) var current: Track?
    private(set) var playing = false
    private(set) var preparing = false
    private(set) var lyrics: [LyricLine] = []
    private(set) var importStatus: String?
    var preferences = Preferences() {
        didSet {
            if preferences.volume != oldValue.volume || preferences.muted != oldValue.muted {
                audio?.volume = outputVolume
            }
            if preferences.list != oldValue.list { endSelection() }
        }
    }
    var focus = false {
        didSet { if focus && current == nil { focus = false } }
    }
    var panel: Panel?
    var message: String?
    var locateRequest = 0
    let clock = PlaybackClock()

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var captions: Task<Void, Never>?
    @ObservationIgnored private var playWhenReady = false

    var local: [Track] { catalog.local }
    var filter: GroupFilter { preferences.list ? filters[shelf] ?? GroupFilter() : GroupFilter() }
    var browser: Route { Route(shelf: shelf, filter: filter) }
    var tracks: [Track] { catalog.tracks(browser) }
    private var queue: [Track] { catalog.tracks(active) }
    var captionChoice: CaptionChoice { current.flatMap { captionChoices[$0.id] } ?? CaptionChoice() }
    var canManage: Bool { shelf == .source(.local) && !tracks.isEmpty }
    var canReorder: Bool { shelf == .source(.local) && !selecting && filter.grouping == .all }
    private var outputVolume: Float { preferences.muted ? 0 : Float(preferences.volume) }

    // Explicit locations let integration tests use a private profile without
    // falling back to the user's library. The old session is only ever read.
    init(sessionURL: URL? = nil, previousURL: URL? = nil) {
        sessionFile = sessionURL ?? Session.file
        super.init()
        let previous = previousURL ?? (sessionURL == nil ? Session.previous : nil)
        let readFrom = FileManager.default.fileExists(atPath: sessionFile.path) ? sessionFile : previous
        if let readFrom, FileManager.default.fileExists(atPath: readFrom.path) {
            do {
                let saved = try JSONDecoder().decode(Session.self, from: Data(contentsOf: readFrom))
                catalog = Catalog(local: saved.local, playlists: saved.playlists ?? [])
                preferences = saved.preferences
                preferences.blur = min(80, max(40, preferences.blur))
                preferences.lyricSize = min(40, max(24, preferences.lyricSize))
                preferences.lineGap = min(48, max(12, preferences.lineGap))
                preferences.volume = min(1, max(0, preferences.volume))
                shelf = saved.shelf ?? .source(saved.library)
                if !catalog.shelves.contains(shelf) { shelf = .source(.local) }
                filters = (saved.filters ?? [:]).filter { catalog.shelves.contains($0.key) }
                let localIDs = Set(local.map(\.id))
                captionChoices = (saved.captions ?? [:]).filter { localIDs.contains($0.key) }
                if let track = local.first(where: { $0.id == saved.activeID }) {
                    current = track
                    active = saved.active ?? Route(shelf: .source(.local))
                    clock.time = max(0, min(saved.time, track.duration))
                } else {
                    current = local.first
                }
                reconcile()
            } catch {
                allowSaving = false
                message = "无法读取原有会话，已保留文件。本次更改不会保存，请退出后检查 session.json。"
            }
        }
        systemPlayer.connect(to: self)
        if let current { load(current, at: clock.time, autoplay: false) }
    }

    func save() {
        guard allowSaving else { return }
        let session = Session(local: local, library: .local, activeID: current?.id ?? "",
                              time: clock.time, preferences: preferences, playlists: catalog.playlists,
                              shelf: shelf, active: active, filters: filters, captions: captionChoices)
        do {
            try FileManager.default.createDirectory(at: sessionFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(session).write(to: sessionFile, options: .atomic)
        } catch {
            message = "无法保存播放进度，请检查应用支持目录的写入权限。"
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

    func add(_ urls: [URL]) {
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
                message = "没有新增曲目。请检查是否已导入，或选择可播放的 MP3、FLAC 文件。"
                return
            }
            catalog.append(additions)
            browse(.source(.local))
            setFilter(GroupFilter())
            if current == nil, let first = local.first {
                active = browser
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
        guard playing else { return }
        audio?.pause()
        if let audio { updateTime(audio.currentTime) }
        stopClock()
        save()
    }

    func terminate() {
        if playing { pause() } else { save() }
        loading?.cancel()
        captions?.cancel()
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

    func seek(_ seconds: Double, start: Bool = false) {
        guard let current, seconds.isFinite else { return }
        let time = min(max(0, seconds), max(0, current.duration - 0.01))
        clock.seekGeneration &+= 1
        audio?.currentTime = time
        updateTime(time, discontinuity: true)
        if start && !playing { resume() }
        else { syncSystem() }
    }

    func setVolume(_ value: Double) {
        preferences.volume = max(0, min(1, value))
        preferences.muted = false
    }

    func locate() {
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
        catalog.removeLocal(ids)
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
        save()
    }

    func seekLyric(_ line: LyricLine) {
        seek(line.time - Double(captionChoice.advanceMS) / 1000, start: true)
    }

    private func refreshLyrics() {
        captions?.cancel()
        guard let track = current else { return }
        let preferred = captionChoice.url
        captions = Task {
            let result = await CaptionFile.prepared(for: track, preferred: preferred)
            guard !Task.isCancelled, current?.id == track.id else { return }
            lyrics = result.lines
            captionSource = result.source
            updateTime(clock.time, discontinuity: true)
        }
    }

    private func load(_ track: Track?, at time: Double, autoplay: Bool) {
        loading?.cancel()
        captions?.cancel()
        audio?.stop()
        audio = nil
        stopClock()
        current = track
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
        refreshLyrics()
        syncSystem()
        loading = Task {
            do {
                guard !Task.isCancelled else { return }
                let sound = try AVAudioPlayer(contentsOf: track.url)
                sound.delegate = self
                sound.isMeteringEnabled = true
                sound.volume = outputVolume
                sound.currentTime = clock.time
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
        clock.level = 0
        playing = false
        syncSystem()
    }

    private func syncSystem() {
        guard let current else { return }
        systemPlayer.update(track: current, elapsed: clock.time, playing: playing)
    }

    @objc private func tick() {
        guard let audio else { return }
        let currentTime = audio.currentTime
        let jumped = abs(currentTime - clock.time) >= 0.35
        if jumped { clock.seekGeneration &+= 1 }
        updateTime(currentTime, discontinuity: jumped)
        audio.updateMeters()
        clock.level = min(1, pow(10, Double(audio.averagePower(forChannel: 0)) / 32))
    }

    private func updateTime(_ time: Double, discontinuity: Bool = false) {
        clock.time = time
        let captionTime = time + Double(captionChoice.advanceMS) / 1000
        clock.captionTime = captionTime
        clock.position(captionTime, lyrics: lyrics, discontinuity: discontinuity)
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
