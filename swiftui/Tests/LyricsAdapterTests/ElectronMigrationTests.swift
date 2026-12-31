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

    func testWrappedSlotUsesOriginalPositionsAndPersistsRepairedDuration() throws {
        let playback = #"{"localSlot":{"currentTrackIndex":2,"currentTime":5,"volume":0.65,"playbackMode":"shuffle"}}"#
        let json = try JSONEncoder().encode(["_json": playback])
        let db = try createElectronDB(tracks: [
            ("local", 0, "a", #"{"filePath":"/a.mp3"}"#),
            ("local", 1, "skip", #"{"filePath":"/a.txt"}"#),
            ("local", 2, "b", #"{"filePath":"/b.m4a"}"#)
        ], playbackJSON: String(decoding: json, as: UTF8.self))
        let store = try LibraryStore(databaseURL: root.appending(path: "native.sqlite"),
                                     sessionURL: root.appending(path: "session.json"), previousURL: nil,
                                     electronDatabaseURL: db)
        let saved = try store.read()
        XCTAssertEqual(saved.activeID, "/b.m4a")
        XCTAssertEqual(saved.time, 5)
        XCTAssertEqual(saved.preferences.volume, 0.65)
        XCTAssertEqual(saved.preferences.mode, .shuffle)
        let repair = Track(url: saved.local[1].url, title: "B", artist: "artist", album: "", duration: 42)
        try store.save(saved, catalogChanged: false, metadataUpdates: [repair])
        XCTAssertEqual(try store.read().local.last, repair)
    }

    func testRemoteSlotSuppliesVolumeAndModeButNotLocalPosition() throws {
        let playback = """
        {"activeSlotId":"cloud","cloudSlot":{"currentTrackIndex":0,"currentTime":51,"volume":0.8,"playbackMode":"repeat-one"},
         "localSlot":{"currentTrackId":"stale","currentTrackIndex":1,"currentTime":9,"volume":0.1,"playbackMode":"order"}}
        """
        let db = try createElectronDB(tracks: [
            ("local", 0, "a", #"{"filePath":"/a.mp3"}"#),
            ("local", 1, "b", #"{"filePath":"/b.mp3"}"#)
        ], playbackJSON: playback)
        let session = try XCTUnwrap(ElectronMigration.readSession(from: db))
        XCTAssertEqual(session.activeID, "/b.mp3")
        XCTAssertEqual(session.time, 9)
        XCTAssertEqual(session.preferences.volume, 0.8)
        XCTAssertEqual(session.preferences.mode, .repeatOne)
    }

    func testExistingDatabaseAppendsMissingPathsOnceAndRetriesFailedTransaction() throws {
        let electron = try createElectronDB(tracks: [
            ("local", 0, "a", #"{"filePath":"/music/../keep.mp3","title":"Old"}"#),
            ("local", 1, "b", #"{"filePath":"/first.mp3"}"#),
            ("local", 2, "c", #"{"filePath":"/last.mp3"}"#)
        ])
        let original = try Data(contentsOf: electron)
        let database = root.appending(path: "native.sqlite")
        let legacy = root.appending(path: "session.json")
        func openStore(_ source: URL?) throws -> LibraryStore {
            try LibraryStore(databaseURL: database, sessionURL: legacy, previousURL: nil, electronDatabaseURL: source)
        }
        let keep = Track(url: URL(fileURLWithPath: "/keep.mp3"), title: "Edited", artist: "A", album: "B", duration: 60)
        let list = Playlist(id: UUID(), name: "Native", ids: [keep.id])
        var native = Session(local: [keep], library: .local, activeID: keep.id, time: 11,
                             preferences: Preferences(), playlists: [list])
        native.preferences.volume = 0.21
        try openStore(nil).save(native, catalogChanged: true)
        let admin = try DatabaseQueue(path: database.path)
        try admin.write { db in
            try db.execute(sql: """
                CREATE TRIGGER failImport BEFORE INSERT ON track WHEN NEW.id = '/last.mp3'
                BEGIN SELECT RAISE(ABORT, 'simulate interrupted import'); END;
                """)
        }
        let failed = try openStore(electron)
        XCTAssertTrue(failed.mergeFailed)
        XCTAssertEqual(try failed.read().local, [keep])
        try admin.write { try $0.execute(sql: "DROP TRIGGER failImport") }
        let store = try openStore(electron)
        let merged = try store.read()
        XCTAssertEqual(merged.local.map(\.id), [keep.id, "/first.mp3", "/last.mp3"])
        XCTAssertEqual(merged.local.first, keep)
        XCTAssertEqual(merged.playlists?.first?.id, list.id)
        XCTAssertEqual(merged.playlists?.first?.ids, list.ids)
        XCTAssertEqual(merged.activeID, keep.id)
        XCTAssertEqual(merged.time, 11)
        XCTAssertEqual(merged.preferences.volume, 0.21)
        try store.save(native, catalogChanged: true)
        XCTAssertEqual(try openStore(electron).read().local, [keep])
        XCTAssertEqual(try Data(contentsOf: electron), original)
    }

    @MainActor
    func testCorruptSourceRejectsHandoffAndDoesNotPublishEmptyLibrary() throws {
        let electron = root.appending(path: "state.sqlite3")
        let native = root.appending(path: "library.sqlite")
        try Data("corrupt".utf8).write(to: electron)
        let player = Player(databaseURL: native, electronDatabaseURL: electron)
        player.terminate()
        XCTAssertFalse(player.profileReady)
        XCTAssertFalse(FileManager.default.fileExists(atPath: native.path))
        XCTAssertEqual(try Data(contentsOf: electron), Data("corrupt".utf8))
    }

    func testMissingOrCorruptElectronDatabaseFallsBackCleanly() throws {
        let missing = root.appending(path: "missing.sqlite3")
        XCTAssertNil(ElectronMigration.readSession(from: missing))

        let corrupt = root.appending(path: "corrupt.sqlite3")
        try Data("not-a-sqlite-file".utf8).write(to: corrupt)
        XCTAssertNil(ElectronMigration.readSession(from: corrupt))
    }
}
