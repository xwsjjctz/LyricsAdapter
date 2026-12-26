// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import GRDB
import XCTest
@testable import LyricsAdapter

final class LibraryStoreTests: XCTestCase {
    private func workspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func legacy(_ folder: URL) -> Session {
        let tracks = ["丙 #3", "乙 %2", "甲"].map {
            Track(url: folder.appending(path: "\($0).flac"), title: $0, artist: "原作者", album: "唱片", duration: 120)
        }
        let list = Playlist(id: UUID(), name: "反序", ids: [tracks[1].id, tracks[0].id])
        let shelf = Shelf.playlist(list.id)
        return Session(local: tracks, library: .local, activeID: tracks[1].id, time: 12.345,
                       preferences: Preferences(volume: 0.25, muted: true, mode: .repeatOne, list: true),
                       playlists: [list, Playlist(id: UUID(), name: "空", ids: [])],
                       shelf: .source(.local), active: Route(shelf: shelf),
                       filters: [shelf: GroupFilter(grouping: .artist, name: "原作者")],
                       captions: [tracks[1].id: CaptionChoice(url: folder.appending(path: "词.lrc"), advanceMS: 42)])
    }

    @MainActor
    func testSwitcherAlternatesRecentVisitsAndFreezesOrderUntilCommit() throws {
        let folder = try workspace()
        let session = legacy(folder)
        let url = folder.appending(path: "session.json")
        try JSONEncoder().encode(session).write(to: url)
        let player = Player(sessionURL: url)
        defer { player.terminate() }
        let local = Shelf.source(.local)
        let a = player.visiblePlaylistShelves[0]
        let b = player.visiblePlaylistShelves[1]
        player.browse(b)
        player.browse(a)
        player.cyclePlaylist(reverse: false, modifier: .command)
        XCTAssertEqual(player.cycleOrder, [a, b, local])
        XCTAssertEqual(player.cycleChoice, b)
        XCTAssertEqual(player.shelf, a)
        player.cyclePlaylist(reverse: false, modifier: .command)
        XCTAssertEqual(player.cycleChoice, local)
        player.cyclePlaylist(reverse: true, modifier: .command)
        XCTAssertEqual(player.cycleChoice, b)
        player.commitCycle()
        XCTAssertEqual(player.shelf, b)
        player.cyclePlaylist(reverse: false, modifier: .command)
        XCTAssertEqual(player.cycleChoice, a)
        player.cycleChoice = nil
        player.cyclePlaylist(reverse: false, modifier: .control)
        XCTAssertEqual(player.cycleModifier, .control)
        XCTAssertEqual(player.cycleChoice, a)
        player.commitCycle()
        XCTAssertEqual(player.shelf, a)
        player.cyclePlaylist(reverse: false, modifier: .command)
        XCTAssertEqual(player.cycleChoice, b)
        player.togglePlaylistVisibility(b)
        player.commitCycle()
        XCTAssertEqual(player.shelf, a)
        player.cyclePlaylist(reverse: false, modifier: .command)
        XCTAssertEqual(player.cycleChoice, local)
        XCTAssertEqual(player.current, session.local[1])
        XCTAssertEqual(player.active, session.active)
    }

    @MainActor
    func testHiddenPlaylistKeepsPlaybackAndCanBeRestoredAfterRestart() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let session = legacy(folder)
        try JSONEncoder().encode(session).write(to: folder.appending(path: "session.json"))
        let shelf = try XCTUnwrap(session.active?.shelf)
        let player = Player(databaseURL: db)
        player.browse(shelf)
        player.togglePlaylistVisibility(shelf)
        XCTAssertFalse(player.visibleShelves.contains(shelf))
        XCTAssertEqual(player.active, session.active)
        XCTAssertEqual(player.current, session.local[1])
        XCTAssertEqual(player.clock.time, session.time, accuracy: 0.001)
        player.terminate()

        let restored = Player(databaseURL: db)
        XCTAssertTrue(restored.catalog.playlistShelves.contains(shelf))
        XCTAssertFalse(restored.visibleShelves.contains(shelf))
        XCTAssertEqual(restored.shelf, .source(.local))
        restored.togglePlaylistVisibility(shelf)
        XCTAssertTrue(restored.visibleShelves.contains(shelf))
        XCTAssertNil(restored.preferences.hiddenPlaylists)
        restored.terminate()
    }

    @MainActor
    func testMigrationPreservesOrderReferencesAndPausedStateAcrossEdits() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let json = folder.appending(path: "session.json")
        let demo = folder.appending(path: "demo.json")
        let session = legacy(folder)
        let bytes = try JSONEncoder().encode(session)
        try bytes.write(to: json)
        try Data("not the selected legacy file".utf8).write(to: demo)
        let tracks = session.local
        let list = try XCTUnwrap(session.playlists?.first)
        let player = Player(databaseURL: db, previousURL: demo)
        XCTAssertNil(player.message)
        XCTAssertEqual(player.local, tracks)
        XCTAssertEqual(player.current, tracks[1])
        XCTAssertEqual(player.clock.time, 12.345, accuracy: 0.0001)
        XCTAssertFalse(player.playing)
        XCTAssertEqual(player.active, session.active)
        XCTAssertEqual(player.shelf, .source(.local))
        XCTAssertEqual(player.captionChoice.advanceMS, 42)
        XCTAssertEqual(player.catalog.playlists.map(\.name), ["反序", "空"])
        XCTAssertEqual(player.preferences.mode, .repeatOne)
        player.reorder(from: 0, to: 2, after: true)
        player.seek(55.25)
        player.terminate()

        let restored = Player(databaseURL: db)
        XCTAssertNil(restored.message)
        XCTAssertEqual(restored.local, [tracks[1], tracks[2], tracks[0]])
        XCTAssertEqual(restored.current, tracks[1])
        XCTAssertEqual(restored.clock.time, 55.25)
        XCTAssertFalse(restored.playing)
        restored.browse(.playlist(list.id))
        XCTAssertEqual(restored.filter.name, "原作者")
        XCTAssertEqual(restored.tracks, [tracks[1], tracks[0]])
        restored.browse(.source(.local))
        restored.removeSelected([tracks[1].id], from: .source(.local))
        restored.terminate()

        let final = Player(databaseURL: db)
        defer { final.terminate() }
        XCTAssertEqual(final.local, [tracks[2], tracks[0]])
        XCTAssertEqual(final.catalog.playlists.first?.ids, [tracks[0].id])
        XCTAssertEqual(final.current, tracks[0])
        XCTAssertEqual(final.clock.time, 0)
        XCTAssertEqual(try Data(contentsOf: json), bytes)
    }

    @MainActor
    func testExplicitSnapshotCanSeedAnIndependentDatabaseWithoutBeingModified() throws {
        let folder = try workspace()
        let old = folder.appending(path: "original.json")
        let snapshot = folder.appending(path: "snapshot.json")
        let session = legacy(folder)
        let source = try JSONEncoder().encode(session)
        try source.write(to: old)
        let portable = Player(sessionURL: snapshot, previousURL: old)
        portable.seek(8.5)
        portable.terminate()
        XCTAssertEqual(try Data(contentsOf: old), source)
        let bytes = try Data(contentsOf: snapshot)
        let migrated = Player(databaseURL: folder.appending(path: "library.sqlite"), sessionURL: snapshot)
        XCTAssertEqual(migrated.local, session.local)
        XCTAssertEqual(migrated.clock.time, 8.5)
        migrated.removeSelected([session.activeID], from: .source(.local))
        migrated.terminate()
        XCTAssertEqual(try Data(contentsOf: snapshot), bytes)
    }

    @MainActor
    func testDemoFallbackAndDeletingEverythingDoNotReimport() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let demo = folder.appending(path: "demo.json")
        var session = legacy(folder)
        session.shelf = nil
        session.library = .retired
        session.local.append(session.local[0])
        session.playlists?[0].ids += [session.activeID, "stale"]
        let bytes = try JSONEncoder().encode(session)
        try bytes.write(to: demo)
        let first = Player(databaseURL: db, previousURL: demo)
        XCTAssertNil(first.message)
        XCTAssertEqual(first.local.count, 3)
        XCTAssertEqual(first.catalog.playlists.first?.ids.count, 2)
        XCTAssertEqual(first.shelf, .source(.local))
        XCTAssertEqual(first.clock.time, session.time)
        first.removeSelected(Set(first.local.map(\.id)), from: .source(.local))
        first.terminate()

        let empty = Player(databaseURL: db, previousURL: demo)
        defer { empty.terminate() }
        XCTAssertNil(empty.message)
        XCTAssertNil(empty.current)
        XCTAssertTrue(empty.local.isEmpty)
        XCTAssertEqual(empty.catalog.playlists.map(\.ids), [[], []])
        XCTAssertEqual(try Data(contentsOf: demo), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "session.json").path))
    }

    @MainActor
    func testInvalidCurrentJSONDoesNotFallBackOrPublishDatabase() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let json = folder.appending(path: "session.json")
        let demo = folder.appending(path: "demo.json")
        try JSONEncoder().encode(legacy(folder)).write(to: demo)
        let bad = Data("bad json".utf8)
        try bad.write(to: json)
        let player = Player(databaseURL: db, sessionURL: json, previousURL: demo)
        XCTAssertNotNil(player.message)
        XCTAssertNil(player.current)
        player.terminate()
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
        XCTAssertEqual(try Data(contentsOf: json), bad)
    }

    @MainActor
    func testInvalidTrackDoesNotPublishAnEmptyReplacementDatabase() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let json = folder.appending(path: "session.json")
        var state = legacy(folder)
        state.local = [Track(url: folder.appending(path: "broken.mp3"), title: "", artist: "", album: "", duration: 0)]
        let original = try JSONEncoder().encode(state)
        try original.write(to: json)
        let player = Player(databaseURL: db)
        XCTAssertNotNil(player.message)
        player.terminate()
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
        XCTAssertEqual(try Data(contentsOf: json), original)
    }

    @MainActor
    func testExistingDatabaseIsProtectedOnCorruptionOrUnsupportedVersion() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let json = folder.appending(path: "session.json")
        try JSONEncoder().encode(legacy(folder)).write(to: json)
        func checkProtected() throws {
            let original = try Data(contentsOf: db)
            let player = Player(databaseURL: db)
            XCTAssertNotNil(player.message)
            XCTAssertNil(player.current)
            player.save()
            player.terminate()
            XCTAssertEqual(try Data(contentsOf: db), original)
        }
        for corrupt in [Data(), Data("not SQLite".utf8)] {
            try corrupt.write(to: db)
            try checkProtected()
        }
        for sql in ["UPDATE session SET preferences = 'bad json'", "DELETE FROM session",
                    "INSERT INTO grdb_migrations VALUES ('future')"] {
            try FileManager.default.removeItem(at: db)
            Player(databaseURL: db).terminate()
            let queue = try DatabaseQueue(path: db.path)
            try queue.write { try $0.execute(sql: sql) }
            try queue.close()
            try checkProtected()
        }
    }

    @MainActor
    func testCatalogAndProgressRollBackTogetherAndCanRetry() throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let session = legacy(folder)
        try JSONEncoder().encode(session).write(to: folder.appending(path: "session.json"))
        let player = Player(databaseURL: db)
        let queue = try DatabaseQueue(path: db.path)
        try queue.write { try $0.execute(sql: """
            CREATE TRIGGER refuseSave BEFORE UPDATE ON session BEGIN SELECT RAISE(ABORT, 'fail'); END
            """) }
        player.seek(19)
        player.reorder(from: 0, to: 1, after: nil)
        XCTAssertNotNil(player.message)
        try queue.read { db in
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT id FROM track ORDER BY position"), session.local.map(\.id))
            XCTAssertEqual(try Double.fetchOne(db, sql: "SELECT time FROM session"), session.time)
        }
        try queue.write { try $0.execute(sql: "DROP TRIGGER refuseSave") }
        player.terminate()
        let retry = Player(databaseURL: db)
        defer { retry.terminate() }
        XCTAssertEqual(retry.local, [session.local[1], session.local[0], session.local[2]])
        XCTAssertEqual(retry.clock.time, 19)
    }

    private func silentFLAC(in folder: URL) throws -> URL {
        let url = folder.appending(path: "silence.flac")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData?[0].initialize(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        return url
    }

    @MainActor
    func testRestoredFilenameAndUnknownArtistAreRepairedWithoutRewritingTheLibrary() async throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let json = folder.appending(path: "session.json")
        let source = try silentFLAC(in: folder)
        let url = folder.appending(path: "A - B.flac")
        try await AudioTagEditor.exportCopy(of: source, to: url, title: "曲名", artist: "歌手", album: "唱片")
        let original = try Data(contentsOf: url)
        let missing = Track(url: folder.appending(path: "gone.flac"), title: "gone", artist: "未知歌手",
                            album: "", duration: 90)
        let stale = Track(url: url, title: "A - B", artist: "未知歌手", album: "", duration: 1)
        let list = Playlist(id: UUID(), name: "旧歌单", ids: [stale.id, missing.id])
        let profile = Session(local: [missing, stale], library: .local, activeID: stale.id, time: 0.25,
                              preferences: Preferences(muted: true, list: true), playlists: [list])
        let bytes = try JSONEncoder().encode(profile)
        try bytes.write(to: json)
        let store = try LibraryStore(databaseURL: db, sessionURL: json, previousURL: nil)
        let queue = try DatabaseQueue(path: db.path)
        try await queue.write { db in
            try db.execute(sql: "CREATE TRIGGER noDelete BEFORE DELETE ON track BEGIN SELECT RAISE(ABORT, 'rewrite'); END")
        }
        let player = Player(databaseURL: db)
        defer { player.terminate() }
        player.browse(.playlist(list.id))
        for _ in 0..<500 {
            if player.current?.artist == "歌手" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let repaired = Track(url: url, title: "曲名", artist: "歌手", album: "唱片", duration: 1)
        XCTAssertNil(player.message)
        XCTAssertEqual(player.current, repaired)
        XCTAssertEqual(player.tracks, [repaired, missing])
        XCTAssertEqual(player.local, [missing, repaired])
        XCTAssertFalse(player.playing)
        XCTAssertEqual(player.clock.time, 0.25)
        XCTAssertEqual(try store.read().local, [missing, repaired])
        XCTAssertEqual(try Data(contentsOf: json), bytes)
        XCTAssertEqual(try Data(contentsOf: url), original)
        let reopened = Player(databaseURL: db)
        defer { reopened.terminate() }
        XCTAssertEqual(reopened.current, repaired)
        XCTAssertEqual(reopened.clock.time, 0.25)
        XCTAssertFalse(reopened.playing)
        XCTAssertEqual(reopened.tracks, [repaired, missing])
    }

    func testRepairIgnoresCompleteRowsAndNonLocalFiles() async throws {
        let folder = try workspace()
        let source = try silentFLAC(in: folder)
        let url = folder.appending(path: "filename.flac")
        try await AudioTagEditor.exportCopy(of: source, to: url, title: "标签标题", artist: "歌手", album: "唱片")
        let link = folder.appending(path: "alias.flac")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let complete = Track(url: url, title: "filename", artist: "已有歌手", album: "已有专辑", duration: 1)
        let remote = try XCTUnwrap(URL(string: "lyricsadapter-cloud://track/item.flac"))
        let excluded = [link, remote].map { Track(url: $0, title: "", artist: "未知歌手", album: "", duration: 1) }
        let unchanged = await Importer.metadataRepairs(in: [complete] + excluded)
        XCTAssertTrue(unchanged.isEmpty)
        let incomplete = Track(url: url, title: "  ", artist: "已有歌手", album: "已有专辑", duration: 1)
        let updated = await Importer.metadataRepairs(in: [incomplete])
        XCTAssertEqual(updated[incomplete], Track(url: url, title: "标签标题", artist: "已有歌手",
                                                  album: "已有专辑", duration: 1))
    }

    func testMissingTitleDoesNotDiscardArtistAndRepairPreservesKnownLabels() async throws {
        let folder = try workspace()
        let source = try silentFLAC(in: folder)
        let url = folder.appending(path: "filename.flac")
        try await AudioTagEditor.exportCopy(of: source, to: url, title: "", artist: "歌手", album: "唱片")
        let imported = await Importer.track(at: url)
        XCTAssertEqual(imported?.title, "filename")
        XCTAssertEqual(imported?.artist, "歌手")
        XCTAssertEqual(imported?.album, "唱片")
        let original = Track(url: url, title: "手动标题", artist: "手动歌手", album: "  ", duration: 1)
        let changes = await Importer.metadataRepairs(in: [original])
        XCTAssertEqual(changes[original], Track(url: url, title: "手动标题", artist: "手动歌手", album: "唱片", duration: 1))
        var catalog = Catalog(local: [original])
        catalog.removeLocal([original.id])
        let replacement = Track(url: url, title: "新文件", artist: "新歌手", album: "", duration: 2)
        catalog.append([replacement])
        XCTAssertTrue(catalog.applyMetadata(changes).isEmpty)
        XCTAssertEqual(catalog.local, [replacement])
    }

    @MainActor
    func testEmptyProfileImportsAndProgressDoesNotRewriteCatalog() async throws {
        let folder = try workspace()
        let db = folder.appending(path: "library.sqlite")
        let player = Player(databaseURL: db)
        XCTAssertNil(player.message)
        XCTAssertNil(player.current)
        XCTAssertTrue(player.local.isEmpty)

        let url = try silentFLAC(in: folder)
        player.add([url])
        for _ in 0..<500 {
            if player.importStatus == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(player.importStatus)
        XCTAssertNil(player.message)
        XCTAssertEqual(player.local.map(\.id), [url.path])
        let queue = try DatabaseQueue(path: db.path)
        try await queue.write { db in
            for op in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: "CREATE TRIGGER prevent\(op) BEFORE \(op) ON track BEGIN SELECT RAISE(ABORT, 'rewrite'); END")
            }
        }
        player.seek(0.4)
        player.preferences.volume = 0.75
        player.save()
        XCTAssertNil(player.message)
        player.terminate()
        let reopened = Player(databaseURL: db)
        defer { reopened.terminate() }
        XCTAssertEqual(reopened.local, player.local)
        XCTAssertEqual(reopened.clock.time, 0.4)
        XCTAssertFalse(reopened.playing)
        XCTAssertEqual(reopened.preferences.volume, 0.75)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
