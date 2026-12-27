// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import GRDB
import XCTest
@testable import LyricsAdapter

final class ElectronMigrationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "la-electron-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func createElectronDB(
        tracks: [(slot: String, pos: Int, id: String, json: String)] = [],
        settings: [String: String] = [:],
        playbackJSON: String = "{}"
    ) throws -> URL {
        let dbURL = root.appending(path: "state.sqlite3")
        let queue = try DatabaseQueue(path: dbURL.path)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL) STRICT;
                CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL) STRICT, WITHOUT ROWID;
                CREATE TABLE workspace_state (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    library_initialized INTEGER NOT NULL CHECK (library_initialized IN (0, 1)),
                    revision INTEGER NOT NULL,
                    playback_json TEXT NOT NULL CHECK (json_valid(playback_json))
                ) STRICT;
                CREATE TABLE tracks (
                    slot_id TEXT NOT NULL CHECK (slot_id IN ('local','cloud','online','playlist')),
                    position INTEGER NOT NULL CHECK (position >= 0),
                    track_id TEXT NOT NULL,
                    record_json TEXT NOT NULL CHECK (json_valid(record_json)),
                    PRIMARY KEY (slot_id, position)
                ) STRICT, WITHOUT ROWID;
                """)
            try db.execute(
                sql: "INSERT INTO workspace_state(singleton, library_initialized, revision, playback_json) VALUES (1, 1, 1, ?)",
                arguments: [playbackJSON]
            )
            for (k, v) in settings {
                try db.execute(sql: "INSERT INTO settings(key, value, updated_at) VALUES (?, ?, 0)", arguments: [k, v])
            }
            for t in tracks {
                try db.execute(
                    sql: "INSERT INTO tracks(slot_id, position, track_id, record_json) VALUES (?, ?, ?, ?)",
                    arguments: [t.slot, t.pos, t.id, t.json]
                )
            }
        }
        return dbURL
    }

    func testOfferSkipsLocalOnlyProfilesAndOrphanCredentials() throws {
        let db = try createElectronDB(settings: ["qq_music_cookie": "enc:orphan"])
        XCTAssertFalse(ElectronMigration.hasAccountData(at: db))
        let folder = root.appending(path: "music-plugins/qq")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "manifest.json"))
        XCTAssertTrue(ElectronMigration.hasAccountData(at: db))
    }

    func testOfferRecognizesCloudConfigWithoutDecodingIt() throws {
        let db = try createElectronDB(settings: ["webdav-config": "enc:fixture"])
        XCTAssertTrue(ElectronMigration.hasAccountData(at: db))
    }

    func testMigratesLocalTracksSettingsAndPlaybackReadOnly() throws {
        let songA = root.appending(path: "Alpha.flac").path
        let songB = root.appending(path: "Beta.mp3").path
        let ignored = root.appending(path: "Notes.txt").path
        let playbackSlot = #"{"currentTrackId":"e-2","currentTime":42.5,"volume":0.72,"playbackMode":"shuffle"}"#
        let playbackJSON = try String(
            data: JSONSerialization.data(withJSONObject: ["local": playbackSlot]),
            encoding: .utf8
        )!
        let dbURL = try createElectronDB(
            tracks: [
                ("local", 0, "e-1", #"{"id":"e-1","filePath":"\#(songA)","title":"第一首","artist":"歌手甲","album":"专辑一","duration":215.5}"#),
                ("local", 1, "e-dup", #"{"id":"e-dup","filePath":"\#(songA)"}"#),
                ("local", 2, "e-ignored", #"{"id":"e-ignored","filePath":"\#(ignored)"}"#),
                ("local", 3, "e-2", #"{"id":"e-2","filePath":"\#(songB)"}"#),
                ("cloud", 0, "c-1", #"{"id":"c-1","webdavPath":"/remote.flac"}"#)
            ],
            settings: [
                "app-language": "en",
                "app-theme": "default-light",
                "la_library_layout": "list",
                "la_focus_bg_blur_radius": "64",
                "la_focus_lyrics_font_size": "32",
                "la_focus_lyric_line_spacing": "24",
                "la_focus_inactive_lyric_blur": "0",
                "la_focus_amll_lyrics_enabled": "false",
                "la_focus_amll_background_enabled": "true",
                "la_focus_glass_expansion": "true",
                "la_bg_blur_trans": "0.8"
            ],
            playbackJSON: playbackJSON
        )

        let beforeBytes = try Data(contentsOf: dbURL)
        let swiftDB = root.appending(path: "swiftui/library.sqlite")
        let swiftSession = root.appending(path: "swiftui/session.json")
        let store = try LibraryStore(
            databaseURL: swiftDB,
            sessionURL: swiftSession,
            previousURL: nil,
            electronDatabaseURL: dbURL
        )
        let restored = try store.read()

        XCTAssertEqual(restored.local.map(\.id), [songA, songB])
        XCTAssertEqual(restored.local[0].title, "第一首")
        XCTAssertEqual(restored.local[0].artist, "歌手甲")
        XCTAssertEqual(restored.local[0].album, "专辑一")
        XCTAssertEqual(restored.local[0].duration, 215.5, accuracy: 0.001)
        XCTAssertEqual(restored.local[1].title, "Beta")
        XCTAssertEqual(restored.local[1].artist, "未知歌手")
        XCTAssertEqual(restored.local[1].duration, ElectronMigration.placeholderDuration, accuracy: 0.0001)

        XCTAssertEqual(restored.activeID, songB)
        XCTAssertEqual(restored.time, 42.5, accuracy: 0.001)
        XCTAssertEqual(restored.preferences.volume, 0.72, accuracy: 0.001)
        XCTAssertEqual(restored.preferences.mode, .shuffle)
        XCTAssertEqual(restored.preferences.language, .en)
        XCTAssertEqual(restored.preferences.lightAppearance, true)
        XCTAssertEqual(restored.preferences.list, true)
        XCTAssertEqual(restored.preferences.blur, 64, accuracy: 0.001)
        XCTAssertEqual(restored.preferences.lyricSize, 32, accuracy: 0.001)
        XCTAssertEqual(restored.preferences.lineGap, 24, accuracy: 0.001)
        XCTAssertEqual(restored.preferences.blurLyrics, false)
        XCTAssertEqual(restored.preferences.wordSync, false)
        XCTAssertEqual(restored.preferences.flowingBackdrop, true)
        XCTAssertEqual(restored.preferences.glassExpansion, true)
        XCTAssertEqual(restored.preferences.backdropOpacity, 0.8)

        // Electron SQLite must remain untouched byte-for-byte.
        XCTAssertEqual(try Data(contentsOf: dbURL), beforeBytes)
    }

    func testExistingSwiftUIDatabaseNeverReimportsElectron() throws {
        let song = root.appending(path: "ElectronOnly.mp3").path
        let dbURL = try createElectronDB(tracks: [
            ("local", 0, "e-1", #"{"id":"e-1","filePath":"\#(song)","duration":120}"#)
        ])
        let swiftDB = root.appending(path: "swiftui/library.sqlite")
        let swiftSession = root.appending(path: "swiftui/session.json")

        // Create an intentionally empty SwiftUI database first.
        _ = try LibraryStore(databaseURL: swiftDB, sessionURL: swiftSession, previousURL: nil)
        // Reopening with an Electron DB present must keep the existing SwiftUI DB authoritative.
        let reopened = try LibraryStore(
            databaseURL: swiftDB,
            sessionURL: swiftSession,
            previousURL: nil,
            electronDatabaseURL: dbURL
        )
        XCTAssertTrue(try reopened.read().local.isEmpty)
    }

    func testMissingOrCorruptElectronDatabaseFallsBackCleanly() throws {
        let missing = root.appending(path: "missing.sqlite3")
        XCTAssertNil(ElectronMigration.readSession(from: missing))

        let corrupt = root.appending(path: "corrupt.sqlite3")
        try Data("not-a-sqlite-file".utf8).write(to: corrupt)
        XCTAssertNil(ElectronMigration.readSession(from: corrupt))
    }
}
