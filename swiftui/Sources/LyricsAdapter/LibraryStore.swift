// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import GRDB

/// Native sessions own preferences, edits and playback. Electron can contribute
/// missing local files once, including when a legacy native session exists.
final class LibraryStore {
    private let queue: DatabaseQueue
    private(set) var mergeFailed = false
    private(set) var startedFromElectron = false

    // GRDB encodes the nested Codable preferences and routes as JSON columns.
    // Neither the tracks nor the playlist contents belong to this hot row.
    private struct State: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "session"
        var id = 1
        let activeID: String
        let time: Double
        let preferences: Preferences
        let shelf: Shelf
        let active: Route?
        let filters: [Shelf: GroupFilter]?
        let captions: [Track.ID: CaptionChoice]?
    }

    init(databaseURL: URL, sessionURL: URL, previousURL: URL?, electronDatabaseURL: URL? = nil) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("library-v1") { db in
            try db.execute(sql: """
                CREATE TABLE track (
                    id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL UNIQUE,
                    url TEXT NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL,
                    album TEXT NOT NULL, duration REAL NOT NULL CHECK (duration > 0)
                ) STRICT;
                CREATE TABLE playlist (
                    id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL UNIQUE, name TEXT NOT NULL
                ) STRICT;
                CREATE TABLE playlistItem (
                    playlistID TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    trackID TEXT NOT NULL REFERENCES track(id) ON DELETE CASCADE,
                    PRIMARY KEY (playlistID, position), UNIQUE (playlistID, trackID)
                ) STRICT;
                CREATE TABLE session (
                    id INTEGER PRIMARY KEY CHECK (id = 1), activeID TEXT NOT NULL, time REAL NOT NULL,
                    preferences TEXT NOT NULL, shelf TEXT NOT NULL, active TEXT, filters TEXT, captions TEXT
                ) STRICT;
                """)
        }

        let files = FileManager.default
        if !files.fileExists(atPath: databaseURL.path) {
            let native = try Session.read(sessionURL, previous: previousURL)
            let electron = try electronDatabaseURL.flatMap(ElectronMigration.validatedSession(from:))
            startedFromElectron = native == nil && electron != nil
            var initial = native ?? electron
                ?? Session(local: [], library: .local, activeID: "", time: 0, preferences: Preferences())
            let catalog = Catalog(local: initial.local, playlists: initial.playlists ?? [])
            initial.local = catalog.local
            initial.playlists = catalog.playlists

            // Publish only a complete import. A failed decode, disk-full error
            // or interrupted first launch must not leave an empty live profile.
            let folder = databaseURL.deletingLastPathComponent()
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let staging = folder.appending(path: ".\(UUID()).sqlite")
            defer { try? files.removeItem(at: staging) }
            let fresh = try DatabaseQueue(path: staging.path)
            try migrator.migrate(fresh)
            try fresh.write { db in
                try Self.write(initial, catalogChanged: true, in: db)
                if let electron { try Self.merge(electron, in: db) }
            }
            try fresh.close()
            try files.moveItem(at: staging, to: databaseURL)
        }

        queue = try DatabaseQueue(path: databaseURL.path)
        let current = try queue.read { db in
            let applied = try migrator.appliedIdentifiers(db)
            guard !applied.isEmpty, applied == Set(migrator.migrations.prefix(applied.count)),
                  try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok" else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try db.checkForeignKeys()
            return applied.count == migrator.migrations.count
        }
        if !current { try migrator.migrate(queue) }
        if let electronDatabaseURL, files.fileExists(atPath: electronDatabaseURL.path),
           try !queue.read({ try $0.tableExists("electronImport") }) {
            // Validate the complete native profile before attempting any writes.
            _ = try read()
            do {
                if let electron = try ElectronMigration.validatedSession(from: electronDatabaseURL) {
                    try queue.write { try Self.merge(electron, in: $0) }
                }
            }
            catch { mergeFailed = true } // Keep the native library usable and retry at next launch.
        }
    }

    private static func merge(_ source: Session, in db: Database) throws {
        guard try !db.tableExists("electronImport") else { return }
        let paths = try String.fetchAll(db, sql: "SELECT id FROM track")
        var seen = Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let additions = source.local.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
        if !additions.isEmpty {
            let last = try Int.fetchOne(db, sql: "SELECT MAX(position) FROM track") ?? -1
            guard last <= Int.max - additions.count else { throw CocoaError(.fileReadCorruptFile) }
            try insert(additions, startingAt: last + 1, in: db)
        }
        // Committed with the rows, so a later native deletion stays deleted.
        try db.execute(sql: "CREATE TABLE electronImport (added INTEGER NOT NULL) STRICT")
        try db.execute(sql: "INSERT INTO electronImport VALUES (?)", arguments: [additions.count])
    }

    func read() throws -> Session {
        try queue.read { db in
            guard let state = try State.fetchOne(db, key: 1), state.time.isFinite else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var tracks: [Track] = []
            let rows = try Row.fetchCursor(db, sql: "SELECT * FROM track ORDER BY position")
            while let row = try rows.next() {
                let track = try Track(url: row.decode(forColumn: "url"), title: row.decode(forColumn: "title"),
                                      artist: row.decode(forColumn: "artist"), album: row.decode(forColumn: "album"),
                                      duration: row.decode(forColumn: "duration"))
                guard track.url.isFileURL, track.id == (try row.decode(forColumn: "id")),
                      track.duration.isFinite, track.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
                tracks.append(track)
            }
            let playlists = try Row.fetchAll(db, sql: "SELECT id, name FROM playlist ORDER BY position").map { row in
                let key: String = try row.decode(forColumn: "id")
                guard let id = UUID(uuidString: key) else { throw CocoaError(.fileReadCorruptFile) }
                let ids = try String.fetchAll(db, sql: """
                    SELECT trackID FROM playlistItem WHERE playlistID = ? ORDER BY position
                    """, arguments: [key])
                return try Playlist(id: id, name: row.decode(forColumn: "name"), ids: ids)
            }
            return Session(local: tracks, library: .local, activeID: state.activeID, time: state.time,
                           preferences: state.preferences, playlists: playlists, shelf: state.shelf,
                           active: state.active, filters: state.filters, captions: state.captions)
        }
    }

    func save(_ session: Session, catalogChanged: Bool, metadataUpdates: [Track] = []) throws {
        try queue.write { db in
            if !catalogChanged, !metadataUpdates.isEmpty {
                let update = try db.makeStatement(sql: """
                    UPDATE track SET title = ?, artist = ?, album = ?, duration = ? WHERE id = ?
                    """)
                for track in metadataUpdates {
                    try update.execute(arguments: [track.title, track.artist, track.album, track.duration, track.id])
                }
            }
            try Self.write(session, catalogChanged: catalogChanged, in: db)
        }
    }

    private static func insert(_ tracks: [Track], startingAt start: Int, in db: Database) throws {
        let insertTrack = try db.makeStatement(sql: """
            INSERT INTO track (id, position, url, title, artist, album, duration) VALUES (?, ?, ?, ?, ?, ?, ?)
            """)
        for (position, track) in tracks.enumerated() {
            try insertTrack.execute(arguments: [track.id, start + position, track.url, track.title,
                                                track.artist, track.album, track.duration])
        }
    }

    private static func write(_ session: Session, catalogChanged: Bool, in db: Database) throws {
        if catalogChanged {
            try db.execute(sql: "DELETE FROM playlist; DELETE FROM track;")
            try insert(session.local, startingAt: 0, in: db)
            let insertItem = try db.makeStatement(sql: """
                INSERT INTO playlistItem (playlistID, position, trackID) VALUES (?, ?, ?)
                """)
            for (position, list) in (session.playlists ?? []).enumerated() {
                try db.execute(sql: "INSERT INTO playlist (id, position, name) VALUES (?, ?, ?)",
                               arguments: [list.id.uuidString, position, list.name])
                for (index, id) in list.ids.enumerated() {
                    try insertItem.execute(arguments: [list.id.uuidString, index, id])
                }
            }
        }
        let state = State(activeID: session.activeID, time: session.time, preferences: session.preferences,
                          shelf: session.shelf ?? .source(session.library), active: session.active,
                          filters: session.filters, captions: session.captions)
        try state.save(db)
    }
}
