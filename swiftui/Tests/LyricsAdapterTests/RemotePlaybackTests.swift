// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import XCTest
@testable import LyricsAdapter

final class RemotePlaybackTests: XCTestCase {
    private func workspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor
    func testTransientQueueNeverReplacesLocalResumeOrWritesSearchResults() throws {
        let root = try workspace()
        let database = root.appending(path: "library.sqlite")
        let track = Track(url: root.appending(path: "local.flac"), title: "Local", artist: "", album: "", duration: 90)
        let state = Session(local: [track], library: .local, activeID: track.id, time: 21.5, preferences: Preferences(muted: true))
        try JSONEncoder().encode(state).write(to: root.appending(path: "session.json"))
        let player = Player(databaseURL: database)
        let songs = ["one", "two", "one"].compactMap { id in
            RemoteSong(library: .online, key: "fixture/" + id, title: "PrivateTitle", artist: "PrivateArtist") { _ in
                throw CancellationError() // no network
            }
        }
        XCTAssertEqual(player.visibleShelves, [.source(.local)])
        player.showRemote(RemotePlaylist(songs), library: .online)
        XCTAssertEqual(player.visibleShelves, [.source(.local), .source(.online)])
        XCTAssertEqual(player.current, track)
        XCTAssertEqual(player.tracks.count, 2)
        player.play(songs[0].track)
        player.showRemote(RemotePlaylist(), library: .online)
        XCTAssertEqual(player.visibleShelves, [.source(.local)])
        XCTAssertEqual(player.shelf, .source(.local))
        XCTAssertEqual(player.tracks, [track])
        player.step(1)
        XCTAssertEqual(player.current?.id, songs[1].track.id)
        player.locate()
        XCTAssertEqual(player.tracks.count, 2)
        player.showCategory(.artist, "PrivateArtist")
        player.terminate()

        let restored = Player(databaseURL: database)
        defer { restored.terminate() }
        XCTAssertEqual(restored.local, [track])
        XCTAssertEqual(restored.current, track)
        XCTAssertEqual(restored.clock.time, 21.5)
        XCTAssertEqual(restored.shelf, .source(.local))
        XCTAssertFalse(restored.playing)
        let bytes = try Data(contentsOf: database)
        for field in ["PrivateArtist", "PrivateTitle", "lyricsadapter-online"] {
            XCTAssertNil(bytes.range(of: Data(field.utf8)))
        }
    }

    @MainActor
    func testOnlineShelfAppearsOnlyAfterAddingOrPlayingAResult() throws {
        let root = try workspace()
        let player = Player(sessionURL: root.appending(path: "session.json"))
        defer { player.terminate() }
        let entries = ["first", "second"].compactMap { key in
            RemoteSong(library: .online, key: key, title: key) { _ in throw CancellationError() }
        }
        let results = RemotePlaylist(entries)
        XCTAssertEqual(results.tracks.count, 2)
        XCTAssertEqual(player.visibleShelves, [.source(.local)])
        player.addOnlineSong(entries[0], playNow: true)
        XCTAssertEqual(player.catalog.online.tracks.map(\.title), ["first"])
        XCTAssertEqual(player.visibleShelves, [.source(.local), .source(.online)])
        player.browse(.source(.local))
        player.addOnlineSong(entries[1], playNow: false)
        player.addOnlineSong(entries[0], playNow: false)
        XCTAssertEqual(player.shelf, .source(.local))
        XCTAssertEqual(player.catalog.online.tracks.map(\.title), ["first", "second"])
        XCTAssertEqual(player.current?.id, entries[0].track.id)
    }

    @MainActor
    func testConnectedCloudProvidersAppearAsSeparatePlaylists() throws {
        let root = try workspace()
        let player = Player(sessionURL: root.appending(path: "session.json"))
        defer { player.terminate() }
        func cloudSong(_ key: String) throws -> RemoteSong {
            try XCTUnwrap(RemoteSong(library: .cloud, key: key, title: key) { _ in throw CancellationError() })
        }
        player.connectCloud(RemotePlaylist([try cloudSong("WebDAV")]), .pan123)
        player.connectCloud(RemotePlaylist([try cloudSong("Drive")]), .gdrive)
        XCTAssertEqual(player.catalog.libraryShelves, [.source(.local)])
        XCTAssertEqual(player.catalog.playlistShelves, [.cloud(.pan123), .cloud(.gdrive)])
        player.connectCloud(RemotePlaylist(), .pan123)
        XCTAssertEqual(player.catalog.playlistShelves, [.cloud(.gdrive)])
        XCTAssertEqual(player.tracks.first?.title, "Drive")
    }

    @MainActor
    func testLoopbackWebDAVPlaybackSeekSwitchDownloadAndDisconnect() async throws {
        guard let raw = ProcessInfo.processInfo.environment["LYRICSADAPTER_LOOPBACK_PORT"],
              let port = UInt16(raw), port > 0 else {
            throw XCTSkip("Set LYRICSADAPTER_LOOPBACK_PORT to an isolated WebDAV audio fixture port.")
        }
        let account = try WebDAVAccount(server: "http://127.0.0.1:\(port)/", username: "loopback", password: "loopback")
        let songs = try await WebDAVClient().scan(account)
        let first = try XCTUnwrap(songs.first)
        let root = try workspace()
        let db = root.appending(path: "library.sqlite")
        let player = Player(databaseURL: db)
        defer { player.terminate() }
        player.preferences.muted = true
        player.connectCloud(songs)
        XCTAssertEqual(player.tracks.count, songs.count)
        XCTAssertNil(player.current)
        player.play(try XCTUnwrap(player.tracks.first))
        for (i, song) in songs.enumerated() {
            if i > 0 { player.step(1) }
            XCTAssertEqual(player.current?.title, song.title)
            try await until(player) { player.playing && player.clock.time > 0.08 && (player.current?.duration ?? 0) > 0 }
            // Some external fixtures start with a long silence. Opt in for
            // fixtures with a known audible section near the start.
            if ProcessInfo.processInfo.environment["LYRICSADAPTER_CHECK_LEVEL"] == "1" {
                try await until(player) { player.clock.posterLevel > 0.05 }
            }
            player.browse(.source(.local))
            XCTAssertEqual(player.active.shelf, .cloud(.pan123))
            XCTAssertTrue(player.playing)
            let duration = try XCTUnwrap(player.current?.duration)
            player.seek(duration * 0.55)
            try await until(player) { player.playing && player.clock.time > duration * 0.55 + 0.1 }
            player.pause()
            XCTAssertFalse(player.playing)
            XCTAssertEqual(player.clock.posterLevel, 0)
            XCTAssertEqual(player.clock.time, duration * 0.55, accuracy: 2)
            player.toggle()
            try await until(player) { player.playing }
            player.locate()
            XCTAssertEqual(player.shelf, .cloud(.pan123))
        }
        let target = root.appending(path: "download." + first.url.pathExtension)
        try await RemoteAudioDownload.save(url: first.url, headers: first.headers, to: target) { _ in }
        let file = try AVAudioFile(forReading: target)
        XCTAssertGreaterThan(file.length, 0)
        player.save()
        let stored = try Data(contentsOf: db)
        for field in [account.authorization, "127.0.0.1", "lyricsadapter-cloud", first.title] {
            XCTAssertNil(stored.range(of: Data(field.utf8)))
        }
        player.connectCloud([])
        XCTAssertNil(player.current)
        XCTAssertFalse(player.playing)
        XCTAssertTrue(player.tracks.isEmpty)
        print("Remote check: \(songs.count) tracks played, seeked and resumed; download decodable.")
    }

    @MainActor
    private func until(_ player: Player, _ done: () -> Bool) async throws {
        for _ in 0..<300 {
            if done() { return }
            if player.message != nil { throw URLError(.cannotDecodeContentData) }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw URLError(.timedOut)
    }
}
