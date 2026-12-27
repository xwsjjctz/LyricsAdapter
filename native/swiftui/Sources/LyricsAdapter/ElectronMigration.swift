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
        let currentTrackId: String?
        let currentTime: Double?
        let volume: Double?
        let playbackMode: String?
    }

    /// Reads Electron's local library, playback preferences and resume point
    /// in strict read-only mode. Returns `nil` if the database does not exist,
    /// has no migratable state, or cannot be opened/decoded cleanly.
    static func readSession(from databaseURL: URL) -> Session? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }

        var config = Configuration()
        config.readonly = true
        guard let queue = try? DatabaseQueue(path: databaseURL.path, configuration: config) else {
            return nil
        }

        return try? queue.read { db in
            var tracks: [Track] = []
            var seenPaths = Set<String>()
            var electronIdToPath: [String: String] = [:]

            if try db.tableExists("tracks") {
                let rows = try Row.fetchCursor(
                    db,
                    sql: "SELECT track_id, record_json FROM tracks WHERE slot_id = 'local' ORDER BY position ASC"
                )
                let decoder = JSONDecoder()
                while let row = try rows.next() {
                    let trackId: String = row["track_id"] ?? ""
                    guard let json: String = row["record_json"],
                          let data = json.data(using: .utf8),
                          let record = try? decoder.decode(ElectronTrackRecord.self, from: data),
                          let rawPath = record.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !rawPath.isEmpty else { continue }

                    let url = URL(fileURLWithPath: rawPath).standardizedFileURL
                    guard Importer.formats.contains(url.pathExtension.lowercased()),
                          seenPaths.insert(url.path).inserted else { continue }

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
                    if !trackId.isEmpty { electronIdToPath[trackId] = track.id }
                    if let recId = record.id, !recId.isEmpty { electronIdToPath[recId] = track.id }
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
                    knownPaths: seenPaths,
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
            preferences.lyricSize = min(40, max(24, fontSize))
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
        knownPaths: Set<String>,
        preferences: inout Preferences,
        activeID: inout String,
        time: inout Double
    ) {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // Electron stores per-slot JSON strings (e.g. `playback["local"] = "{...}"` or `playback["playback"]`),
        // or direct playback keys depending on the historical schema revision.
        var candidateSlots: [ElectronPlaybackSlot] = []
        let decoder = JSONDecoder()
        for key in ["local", "playback", "active"] {
            if let str = rawObject[key] as? String,
               let slotData = str.data(using: .utf8),
               let decoded = try? decoder.decode(ElectronPlaybackSlot.self, from: slotData) {
                candidateSlots.append(decoded)
            } else if let dict = rawObject[key] as? [String: Any],
                      let slotData = try? JSONSerialization.data(withJSONObject: dict),
                      let decoded = try? decoder.decode(ElectronPlaybackSlot.self, from: slotData) {
                candidateSlots.append(decoded)
            }
        }
        if let topLevel = try? decoder.decode(ElectronPlaybackSlot.self, from: data) {
            candidateSlots.append(topLevel)
        }

        for slot in candidateSlots {
            if let vol = slot.volume, vol.isFinite {
                preferences.volume = min(1, max(0, vol))
                break
            }
        }
        for slot in candidateSlots {
            if let mode = slot.playbackMode {
                switch mode {
                case "shuffle": preferences.mode = .shuffle
                case "repeat-one", "repeatOne": preferences.mode = .repeatOne
                case "order": preferences.mode = .order
                default: break
                }
                break
            }
        }
        for slot in candidateSlots {
            guard let id = slot.currentTrackId, !id.isEmpty else { continue }
            if let mapped = electronIdToPath[id], knownPaths.contains(mapped) {
                activeID = mapped
                if let t = slot.currentTime, t.isFinite, t >= 0 { time = t }
                break
            }
            let normalized = URL(fileURLWithPath: id).standardizedFileURL.path
            if knownPaths.contains(normalized) {
                activeID = normalized
                if let t = slot.currentTime, t.isFinite, t >= 0 { time = t }
                break
            }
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
