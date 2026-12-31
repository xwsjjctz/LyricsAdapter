// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import GRDB
@testable import LyricsAdapter

private actor DAVFixtureStore: WebDAVCredentialStore {
    var value: WebDAVAccount?
    func read() throws -> WebDAVAccount {
        guard let value else { throw WebDAVError.notSaved }
        return value
    }
    func save(_ account: WebDAVAccount) { value = account }
    func clear() { value = nil }
}

final class ElectronAccountTests: XCTestCase {
    private var root: URL!
    private var config: URL { root.appending(path: "gdrive.json") }
    private var directory: URL { root.appending(path: "Plugins") }
    private let keys = InMemoryPluginSecrets()
    private let driveKeys = InMemoryGDriveSecretStore()
    private let dav = DAVFixtureStore()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func fixture(digest: String? = nil, withLibrary: Bool = false) throws -> ElectronAccounts {
        let code = Data("throw Error('never evaluated during import')".utf8)
        let manifest = Data(#"{"id":"qq","name":"Test","version":"1.0.0","apiVersion":1,"main":"main.cjs","requiresCookie":true,"capabilities":["search"]}"#.utf8)
        let track: [String: Any] = ["slot": "playlist", "position": 1, "mid": "m2", "title": "Second",
                                    "artist": "Artist", "album": "", "duration": 80, "resume": 7.5]
        var first = track
        first["position"] = 0
        first["mid"] = "m1"
        first["title"] = "First"
        first.removeValue(forKey: "resume")
        var online = first
        online["slot"] = "online"
        let library: [String: Any] = ["tracks": [track, first, online],
                                      "edits": [["id": "123", "hidden": true, "name": "Mine"]]]
        let payload: [String: Any] = [
            "version": 1, "skipped": 0,
            "dav": ["serverUrl": "https://dav.invalid/root", "username": "user", "password": "private-password"],
            "drive": ["clientId": "client", "folderId": "folder01", "folderName": "Audio", "clientSecret": "private-client"],
            "tokens": ["refreshToken": "private-refresh", "expiresAt": 1_900_000_000_123, "accountEmail": "a@example.invalid"],
            "plugins": [["id": "qq", "library": withLibrary ? library : NSNull() as Any, "source": code.base64EncodedString(), "manifestData": manifest.base64EncodedString(),
                         "digest": digest ?? PluginPackage.digest(code), "wasEnabled": true,
                         "secrets": ["cookie": "private-cookie", "credential": "private-credential"],
                         "settings": ["plugin:qq:storage:page": "3"]]],
            "cloud": [["webdavPath": "/a/Song 1.mp3"], ["webdavPath": "/a/Song 1.mp3"],
                      ["webdavPath": "/%2e%2e/escape.mp3"], ["webdavPath": "https://other.invalid/path.flac"],
                      ["gdriveFileId": "file01", "fileName": "Drive.m4a"], ["gdriveFileId": "../file", "fileName": "x.m4a"]]
        ]
        return try JSONDecoder().decode(ElectronAccounts.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    @MainActor
    func testImportsOnlyAbsentAccountsAndRestoresCloudWithoutSwitchingPlayback() async throws {
        let google = GDriveAuth(configURL: config, secretStore: driveKeys)
        let service = PluginService(directory: directory, secretStorage: keys)
        let source = try fixture()
        let result = try await source.apply(webDAV: dav, google: google, service: service, enablePrevious: false)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(result.plugins, 1)
        XCTAssertEqual(result.driveFolder, "folder01")
        XCTAssertEqual(try driveKeys.readClientSecret(), "private-client")
        let tokens = try JSONDecoder().decode(GDriveTokens.self, from: XCTUnwrap(try driveKeys.readTokensData()))
        XCTAssertEqual(tokens.expiresAt, 1_900_000_000.123, accuracy: 0.001)
        XCTAssertEqual(tokens.refreshToken, "private-refresh")
        XCTAssertEqual(result.webdav?.username, "user")
        let list = try await service.list()
        XCTAssertEqual(list.first?.enabled, false)
        XCTAssertEqual(keys.snapshot(pluginID: "qq")["credential"], "private-credential")
        XCTAssertEqual(PluginSettingsStorage(pluginsDirectory: directory).readSetting(pluginID: "qq", key: "storage:page"), "3")
        let player = Player(sessionURL: root.appending(path: "session.json"))
        defer { player.terminate() }
        let before = player.shelf
        XCTAssertEqual(player.restoreElectronCloud(result), 2)
        XCTAssertEqual(player.shelf, before)
        XCTAssertFalse(player.playing)
        let remote = try XCTUnwrap(player.catalog.remoteList(for: .cloud(.pan123)))
        let resolver = try XCTUnwrap(remote.resolver(for: XCTUnwrap(remote.tracks.first)))
        let stream = try await resolver(.k320)
        XCTAssertEqual(stream.url.absoluteString, "https://dav.invalid/root/a/Song%201.mp3")
        XCTAssertEqual(stream.headers["Authorization"], result.webdav?.authorization)
        player.save()
        for path in [config, directory.appending(path: "qq/.settings.json"), root.appending(path: "session.json")] {
            let data = try Data(contentsOf: path)
            XCTAssertNil(data.range(of: Data("private-".utf8)))
            XCTAssertNil(data.range(of: Data("dav.invalid".utf8)))
        }
        try await google.setFolder(id: "replacement", name: "Native")
        let again = try await source.apply(webDAV: dav, google: google, service: service, enablePrevious: true)
        XCTAssertEqual(again.skipped, 3)
        XCTAssertEqual(player.restoreElectronCloud(again), 0)
        let saved = await google.config()
        XCTAssertEqual(saved.folderId, "replacement")
        let retained = try await service.list()
        XCTAssertEqual(retained.first?.enabled, false)
    }


    @MainActor
    func testQueueOrderPausedResumeAndPluginLifetime() async throws {
        let source = try fixture(withLibrary: true)
        let google = GDriveAuth(configURL: config, secretStore: driveKeys)
        let service = PluginService(directory: directory, secretStorage: keys)
        let result = try await source.apply(webDAV: dav, google: google, service: service, enablePrevious: false)
        let database = root.appending(path: "library.sqlite")
        let electron = root.appending(path: "state.sqlite3")
        let db = try DatabaseQueue(path: electron.path)
        try await db.write { try $0.execute(sql: "CREATE TABLE settings(key TEXT,value TEXT); INSERT INTO settings VALUES('app-language','en')") }
        let player = Player(databaseURL: database, electronDatabaseURL: electron)
        defer { player.terminate() }
        let imported = try await player.restoreElectronLibrary(result, service: service, automatic: true)
        XCTAssertEqual(imported, 5)
        XCTAssertEqual(player.catalog.tracks(Shelf.electronPlaylist).map(\.title), ["First", "Second"])
        XCTAssertEqual(player.catalog.online.tracks.count, 1)
        XCTAssertEqual(player.current?.title, "Second")
        XCTAssertEqual(player.clock.time, 7.5)
        XCTAssertFalse(player.playing)
        XCTAssertFalse(player.preparing)
        XCTAssertEqual(player.shelf, .source(.local))
        let id = Shelf.provider(ProviderPlaylistID(pluginID: "qq", playlistID: "123"))
        XCTAssertEqual(player.catalog.title(id), "Mine")
        XCTAssertTrue(player.preferences.hiddenPlaylists?.contains(id) == true)
        let reopened = Player(databaseURL: database)
        defer { reopened.terminate() }
        await reopened.refreshPlaylists(using: service, loadRemote: false)
        XCTAssertEqual(reopened.catalog.tracks(Shelf.electronPlaylist).count, 2)
        XCTAssertTrue(reopened.preferences.hiddenPlaylists?.contains(id) == true)
        try await service.uninstall("qq")
        await reopened.refreshPlaylists(using: service)
        XCTAssertTrue(reopened.catalog.tracks(Shelf.electronPlaylist).isEmpty)
        XCTAssertTrue(reopened.catalog.online.tracks.isEmpty)
    }

    func testInvalidPluginDoesNotBlockOtherAccountsOrBindOrphanSecrets() async throws {
        let google = GDriveAuth(configURL: config, secretStore: driveKeys)
        let service = PluginService(directory: directory, secretStorage: keys)
        let result = try await fixture(digest: "incorrect").apply(webDAV: dav, google: google, service: service, enablePrevious: true)
        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.driveImported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(keys.snapshot(pluginID: "qq").isEmpty)
        keys.writeSecrets(pluginID: "qq", entries: ["other": "existing"])
        let again = try await fixture().apply(webDAV: dav, google: google, service: service, enablePrevious: true)
        XCTAssertEqual(again.skipped, 3)
        XCTAssertEqual(keys.snapshot(pluginID: "qq"), ["other": "existing"])
    }

    func testWriteFailureRollsBackOnlyNewSecrets() async throws {
        let google = GDriveAuth(configURL: root.appending(path: "blocked/gdrive.json"), secretStore: driveKeys)
        try Data().write(to: root.appending(path: "blocked"))
        try FileManager.default.createDirectory(at: directory.appending(path: "qq"), withIntermediateDirectories: true)
        let service = PluginService(directory: directory, secretStorage: keys)
        let result = try await fixture().apply(webDAV: dav, google: google, service: service, enablePrevious: true)
        XCTAssertEqual(result.failed, 2)
        XCTAssertNil(try driveKeys.readTokensData())
        XCTAssertNil(try driveKeys.readClientSecret())
        XCTAssertTrue(keys.snapshot(pluginID: "qq").isEmpty)
    }

    func testAssistantPinsVersionAndRejectsModifiedArchive() throws {
        let hash = String(repeating: "a", count: 64)
        XCTAssertNil(ElectronAssistant(version: "../0.8.0", digest: hash))
        let assistant = try XCTUnwrap(ElectronAssistant(version: "0.8.0", digest: hash))
        XCTAssertEqual(assistant.url.lastPathComponent, "LyricsAdapter-Migration-0.8.0-mac-arm64.zip")
        let fake = root.appending(path: "fake.zip")
        try Data("bad".utf8).write(to: fake)
        XCTAssertThrowsError(try assistant.unpackAndRead(fake)) { XCTAssertEqual($0 as? PluginError, .checksum) }
    }
}
