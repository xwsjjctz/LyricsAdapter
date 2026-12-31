// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import GRDB

/// One-time read-only importer for migrating an existing Electron desktop
/// profile (`~/.la/state.sqlite3`) when a user upgrades in-place to the
/// SwiftUI native macOS app.
///
/// Never writes, creates, locks for writing, or deletes anything under `~/.la`,
/// so users can always roll back cleanly.
enum ElectronMigration {
    /// Positive sentinel satisfying `LibraryStore`'s `duration > 0` constraint
    /// until `Importer.metadataRepairs` loads the real track duration off-main.
    static let placeholderDuration: TimeInterval = 0.001

    static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".la/state.sqlite3")
    }

    /// Decide whether to offer the optional download without opening any credentials.
    static func hasAccountData(at databaseURL: URL) -> Bool {
        let files = FileManager.default
        for name in ["plugin", "music-plugins"] {
            let folder = databaseURL.deletingLastPathComponent().appending(path: name)
            if let ids = try? files.contentsOfDirectory(atPath: folder.path),
               ids.contains(where: { PluginManifest.validID($0) &&
                   files.fileExists(atPath: folder.appending(path: $0).appending(path: "manifest.json").path) }) {
                return true
            }
        }
        var config = Configuration()
        config.readonly = true
        guard let queue = try? DatabaseQueue(path: databaseURL.path, configuration: config) else { return false }
        return (try? queue.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM settings
                  WHERE key IN ('webdav-config','gdrive-config') AND length(value) > 0)
                """)
        }) == true
    }

    private struct ElectronTrackRecord: Decodable {
        let id: String?
        let filePath: String?
        let title: String?
        let artist: String?
        let album: String?
        let duration: Double?
    }

    private struct ElectronPlaybackSlot: Decodable {
        let currentTrackIndex: Int?
        let currentTrackId: String?
        let currentTime: Double?
        let volume: Double?
        let playbackMode: String?
    }

    /// Reads Electron's local library, playback preferences and resume point
    /// in strict read-only mode. Returns `nil` if the database does not exist,
    /// has no migratable state, or cannot be opened/decoded cleanly.
    static func readSession(from databaseURL: URL) -> Session? {
        try? validatedSession(from: databaseURL)
    }

    static func validatedSession(from databaseURL: URL) throws -> Session? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }

        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: databaseURL.path, configuration: config)
        return try queue.read { db in
            guard try db.tableExists("tracks") || db.tableExists("settings") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var tracks: [Track] = []
            var seenPaths = Set<String>()
            var positions: [Int: String] = [:]
            var electronIdToPath: [String: String] = [:]

            if try db.tableExists("tracks") {
                let rows = try Row.fetchCursor(
                    db,
                    sql: "SELECT position, track_id, record_json FROM tracks WHERE slot_id = 'local' ORDER BY position ASC"
                )
                let decoder = JSONDecoder()
                while let row = try rows.next() {
                    let trackId: String = row["track_id"] ?? ""
                    guard let json: String = row["record_json"],
                          let data = json.data(using: .utf8),
                          let record = try? decoder.decode(ElectronTrackRecord.self, from: data),
                          let rawPath = record.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                          rawPath.hasPrefix("/") else { continue }

                    let url = URL(fileURLWithPath: rawPath).standardizedFileURL
                    guard Importer.formats.contains(url.pathExtension.lowercased()) else { continue }
                    positions[try row.decode(forColumn: "position")] = url.path
                    if !trackId.isEmpty { electronIdToPath[trackId] = url.path }
                    if let recId = record.id, !recId.isEmpty { electronIdToPath[recId] = url.path }
                    guard seenPaths.insert(url.path).inserted else { continue }

                    let fallbackTitle = url.deletingPathExtension().lastPathComponent
                    let title = record.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let artist = record.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let album = record.album?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let duration: TimeInterval
                    if let d = record.duration, d.isFinite, d > 0 {
                        duration = d
                    } else {
                        duration = placeholderDuration
                    }

                    let track = Track(
                        url: url,
                        title: (title?.isEmpty == false ? title! : fallbackTitle),
                        artist: (artist?.isEmpty == false ? artist! : "未知歌手"),
                        album: album ?? "",
                        duration: duration
                    )
                    tracks.append(track)
                }
            }

            var settings: [String: String] = [:]
            if try db.tableExists("settings") {
                let rows = try Row.fetchCursor(db, sql: "SELECT key, value FROM settings")
                while let row = try rows.next() {
                    if let key: String = row["key"], let value: String = row["value"] {
                        settings[key] = value
                    }
                }
            }

            var playbackJSON: String?
            if try db.tableExists("workspace_state") {
                playbackJSON = try String.fetchOne(
                    db,
                    sql: "SELECT playback_json FROM workspace_state WHERE singleton = 1"
                )
            }

            // Do not create a migrated session if Electron had neither local tracks nor settings.
            if tracks.isEmpty && settings.isEmpty && (playbackJSON == nil || playbackJSON == "{}") {
                return nil
            }

            var preferences = Preferences()
            applySettings(settings, to: &preferences)

            var activeID = ""
            var resumeTime: Double = 0
            if let playbackJSON, let data = playbackJSON.data(using: .utf8) {
                applyPlayback(
                    data,
                    electronIdToPath: electronIdToPath,
                    positions: positions, knownPaths: seenPaths,
                    preferences: &preferences,
                    activeID: &activeID,
                    time: &resumeTime
                )
            }

            return Session(
                local: tracks,
                library: .local,
                activeID: activeID,
                time: resumeTime,
                preferences: preferences
            )
        }
    }

    private static func applySettings(_ settings: [String: String], to preferences: inout Preferences) {
        if let rawLang = settings["app-language"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if rawLang == "en" || rawLang.hasPrefix("en-") || rawLang.hasPrefix("en_") {
                preferences.language = .en
            } else if rawLang == "zh" || rawLang.hasPrefix("zh-") || rawLang.hasPrefix("zh_") {
                preferences.language = .zhHans
            }
        }

        if let theme = settings["app-theme"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !theme.isEmpty {
            let lightThemes: Set<String> = ["default-light", "brutalist"]
            preferences.lightAppearance = lightThemes.contains(theme)
        }

        if let layout = settings["la_library_layout"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if layout == "list" { preferences.list = true }
            else if layout == "wall" { preferences.list = false }
        }

        if let blur = doubleSetting(settings["la_focus_bg_blur_radius"]) {
            preferences.blur = min(80, max(40, blur))
        }
        if let fontSize = doubleSetting(settings["la_focus_lyrics_font_size"]) {
            preferences.lyricSize = Preferences.clampedLyricSize(fontSize)
        }
        if let spacing = doubleSetting(settings["la_focus_lyric_line_spacing"]) {
            preferences.lineGap = min(60, max(10, spacing))
        }
        if let inactiveBlur = doubleSetting(settings["la_focus_inactive_lyric_blur"]) {
            preferences.blurLyrics = inactiveBlur > 0
        }
        if let wordSync = boolSetting(settings["la_focus_amll_lyrics_enabled"]) {
            preferences.wordSync = wordSync
        }
        if let flowing = boolSetting(settings["la_focus_amll_background_enabled"]) {
            preferences.flowingBackdrop = flowing
        }
        if let glass = boolSetting(settings["la_focus_glass_expansion"]) {
            preferences.glassExpansion = glass
        }
        if let opacity = doubleSetting(settings["la_bg_blur_trans"]) {
            preferences.backdropOpacity = min(1, max(0, opacity))
        }
    }

    private static func applyPlayback(
        _ data: Data,
        electronIdToPath: [String: String],
        positions: [Int: String], knownPaths: Set<String>,
        preferences: inout Preferences,
        activeID: inout String,
        time: inout Double
    ) {
        guard var rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // 0.7.x wraps all slots in one JSON string. Indices refer to original
        // SQLite positions, including skipped formats and duplicate paths.
        if let nested = rawObject["_json"] as? String,
           let slots = try? JSONSerialization.jsonObject(with: Data(nested.utf8)) as? [String: Any] {
            rawObject = slots
        }
        // Older snapshots also store individual slots as JSON strings.
        let decoder = JSONDecoder()
        func slot(_ value: Any?) -> ElectronPlaybackSlot? {
            if let text = value as? String {
                return try? decoder.decode(ElectronPlaybackSlot.self, from: Data(text.utf8))
            }
            guard let dict = value as? [String: Any],
                  let bytes = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
            return try? decoder.decode(ElectronPlaybackSlot.self, from: bytes)
        }
        let local = ["localSlot", "local", "playback"].compactMap { slot(rawObject[$0]) }
        let legacy = [slot(rawObject["active"]), slot(rawObject)].compactMap { $0 }
        let active = rawObject["activeSlotId"] as? String
        let remote = ["cloud", "online", "playlist"].contains(active ?? "")
        // Volume and mode follow the active slot. Never apply a remote index or
        // elapsed time to the local queue when starting paused.
        let selected = active.flatMap { slot(rawObject[$0 + "Slot"]) }
        let settings = [selected].compactMap { $0 } + local + legacy
        if let volume = settings.compactMap(\.volume).first, volume.isFinite {
            preferences.volume = min(1, max(0, volume))
        }
        switch settings.compactMap(\.playbackMode).first {
        case "shuffle": preferences.mode = .shuffle
        case "repeat-one", "repeatOne": preferences.mode = .repeatOne
        case "order": preferences.mode = .order
        default: break
        }
        for item in remote ? local : local + legacy {
            var target: String?
            if let id = item.currentTrackId, !id.isEmpty {
                target = electronIdToPath[id]
                if target == nil, id.hasPrefix("/") {
                    let path = URL(fileURLWithPath: id).standardizedFileURL.path
                    if knownPaths.contains(path) { target = path }
                }
            }
            guard let path = target ?? item.currentTrackIndex.flatMap({ positions[$0] }) else { continue }
            activeID = path
            if let t = item.currentTime, t.isFinite, t >= 0 { time = t }
            break
        }
    }

    private static func doubleSetting(_ raw: String?) -> Double? {
        guard let raw, let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite else { return nil }
        return value
    }

    private static func boolSetting(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }
}
