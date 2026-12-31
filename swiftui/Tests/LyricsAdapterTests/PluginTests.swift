// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import XCTest
@testable import LyricsAdapter

final class PluginTests: XCTestCase {
    private var root: URL!
    private var directory: URL { root.appending(path: "Plugins") }
    private var package: URL { root.appending(path: "local.laplugin") }
    private var service: PluginService!
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        service = PluginService(directory: directory, secretStorage: InMemoryPluginSecrets())
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: root)
    }

    // Self-contained test data. No imports, external requests, credentials or plugin repository.
    private static let source = #"""
    exports.createPlugin = () => ({
      provider: {
        id: 'fixture',
        requiresCookie() { return false; },
        async searchMusic(query, limit) {
          if (query !== '测试\n曲目' || limit !== 8) return [];
          return [{songmid:'song', songname:'测试曲目', singer:[{name:'A'}], interval:60, mediaMid:'file'}];
        },
        async getMusicUrl(id, quality, mediaMid) {
          if (id !== 'song' || quality !== '320' || mediaMid !== 'file') return null;
          return {url:'https://audio.invalid/example.m4a', bitrate:'128 kbps', quality:'m4a'};
        },
        getCoverUrl() { return 'https://cover.invalid/a.jpg'; },
        async getRecommendedSongs() { return []; },
        async getLyrics(id) {
          if (arguments.length !== 1) throw new Error('Expected only songmid');
          switch (id) {
            case 'song': return {lyrics:' [00:01]测试\r\n', wordLyrics:'[1000,500](1000,500,0)字', wordLyricsFormat:'yrc'};
            case 'qrc': return {lyrics:'', wordLyrics:'<Lyric_1 LyricContent="[0,500]字(0,500)"/>', wordLyricsFormat:'qrc'};
            case 'other': return {lyrics:'原文', wordLyrics:'unknown', wordLyricsFormat:'ttml', TTML:'ignored'};
            case 'malformed': return {lyrics:123};
            case 'oversized': return {lyrics:'x'.repeat(1024 * 1024)};
            default: return null;
          }
        },
        async getPlaylists() { return []; },
        async getPlaylistSongs() { return []; }
      },
      async validateCookie() { return {valid:false}; },
      async invoke() { return null; },
      streamHeaders() { return {'User-Agent':'Fixture'}; }
    });
    """#

    @discardableResult
    private func write(_ fields: [String: Any] = [:], code: String = source, checksum: String? = nil) throws -> URL {
        var manifest: [String: Any] = [
            "id": "fixture", "name": "离线测试", "version": "1.2.3-rc.1+build", "apiVersion": 1,
            "main": "music.cjs", "requiresCookie": false, "capabilities": ["search", "stream"]
        ]
        manifest.merge(fields) { _, new in new }
        let hash = SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        try JSONSerialization.data(withJSONObject: [
            "manifest": manifest, "code": code, "sha256": checksum ?? hash
        ]).write(to: package)
        return package
    }

    private func expect(_ expected: PluginError, _ action: () async throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do { try await action(); XCTFail("Expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? PluginError, expected, file: file, line: line) }
    }

    private func installEnabled(_ target: PluginService, at file: URL) async throws {
        try await target.install(from: file) { _ in true }
        try await target.setEnabled(true, for: "fixture")
    }

    func testPackageFormatAndManifestValidation() throws {
        let valid = try PluginPackage(url: write())
        XCTAssertEqual(valid.manifest.main, "music.cjs")
        XCTAssertEqual(valid.code, Data(Self.source.utf8))
        for invalid: [String: Any] in [
            ["id": "../foo"], ["id": "a\n"], ["id": String(repeating: "a", count: 65)], ["id": "UPPER"],
            ["name": " "], ["name": "Line\nbreak"], ["version": "1.2"], ["version": "1.02.0"],
            ["version": "1.0.0-01"], ["apiVersion": 2], ["apiVersion": true], ["platform": [:]],
            ["manifestVersion": 1], ["requiresCookie": 1], ["capabilities": [1]],
            ["main": "sub/music.cjs"], ["main": "../music.cjs"], ["main": "test.cjs\n"],
            ["main": "/music.cjs"], ["main": "music.js"], ["main": "C:\\evil.cjs"],
            ["homepage": "file:///"], ["extra": String(repeating: "a", count: 65536)],
            ["update": ["kind": "official"]], ["update": ["kind": "manifest", "url": "http://test.invalid"]]
        ] {
            XCTAssertThrowsError(try PluginPackage(url: write(invalid)))
        }
        XCTAssertThrowsError(try PluginPackage(url: write(checksum: String(repeating: "0", count: 64)))) {
            XCTAssertEqual($0 as? PluginError, .checksum)
        }
        var oversized = Data(#"{"manifest":{},"code":""#.utf8)
        oversized.append(Data(repeating: 65, count: 20 * 1024 * 1024 + 1))
        oversized.append(Data(#"","sha256":""}"#.utf8))
        try oversized.write(to: package)
        XCTAssertThrowsError(try PluginPackage(url: package)) { XCTAssertEqual($0 as? PluginError, .oversized) }
        try Data("PK\u{3}\u{4}".utf8).write(to: package)
        XCTAssertThrowsError(try PluginPackage(url: package))
        let handle = try FileHandle(forWritingTo: package)
        try handle.truncate(atOffset: UInt64(24 * 1024 * 1024 + 1))
        try handle.close()
        XCTAssertThrowsError(try PluginPackage(url: package)) { XCTAssertEqual($0 as? PluginError, .oversized) }
    }

    func testApprovalAppliesOnlyToTheReviewedBytesAndReplacementStartsDisabled() async throws {
        let file = try write()
        try await service.install(from: file) { preview in
            XCTAssertFalse(preview.replacing)
            XCTAssertEqual(preview.manifest.id, "fixture")
            XCTAssertEqual(preview.packageDigest.count, 64)
            return false
        }
        XCTAssertFalse(files.fileExists(atPath: directory.path))
        await expect(.unavailable) { _ = try await service.search(pluginID: "fixture", query: "ignored") }
        try await service.install(from: file) { _ in
            try? Data("changed".utf8).write(to: file)
            return true
        }
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "fixture/music.cjs")), Data(Self.source.utf8))
        await expect(.disabled) { _ = try await service.search(pluginID: "fixture", query: "ignored") }
        let reloaded = PluginService(directory: directory, secretStorage: InMemoryPluginSecrets())
        try await reloaded.setEnabled(true, for: "fixture") // Enabling does not start a process.
        let updated = try write(["version": "2.0.0"])
        try await service.install(from: updated) { _ in false }
        let kept = try await reloaded.list()
        XCTAssertTrue(try XCTUnwrap(kept.first).canSearch)
        try await service.install(from: updated) { preview in
            XCTAssertTrue(preview.replacing)
            return true
        }
        let replaced = try await reloaded.list()
        XCTAssertFalse(try XCTUnwrap(replaced.first).enabled)
        XCTAssertEqual(replaced.first?.version, "2.0.0")
        try await reloaded.uninstall("fixture")
        let remaining = try await service.list()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: directory.appending(path: "fixture").path))
    }

    func testUnsupportedAndLoginRequiredSourcesRemainDisabled() async throws {
        let target = PluginService(directory: directory, secretStorage: InMemoryPluginSecrets())
        try await target.install(from: write(["requiresCookie": true])) { _ in true }
        try await target.setEnabled(true, for: "fixture")
        let info = try await target.list().first
        XCTAssertEqual(info?.requiresCookie, true)
        XCTAssertEqual(info?.hasCookie, false)
        try await target.install(from: write(["capabilities": ["lyrics"]])) { _ in true }
        await expect(.unsupported) { try await target.setEnabled(true, for: "fixture") }
        try await installEnabled(target, at: write(["capabilities": ["search"]]))
        await expect(.unsupported) { _ = try await target.resolveStream(pluginID: "fixture", songmid: "ignored") }
        await expect(.unsupported) { _ = try await target.lyrics(pluginID: "fixture", songmid: "song") }
    }

    func testInstalledCodeAndManifestAreVerifiedAgainBeforeExecution() async throws {
        let target = PluginService(directory: directory, secretStorage: InMemoryPluginSecrets())
        try await installEnabled(target, at: write())
        let entry = directory.appending(path: "fixture/music.cjs")
        try Data("changed".utf8).write(to: entry)
        await expect(.checksum) { _ = try await target.search(pluginID: "fixture", query: "ignored") }
        try Data(Self.source.utf8).write(to: entry)
        try Data("{}".utf8).write(to: directory.appending(path: "fixture/manifest.json"))
        await expect(.checksum) { _ = try await target.search(pluginID: "fixture", query: "ignored") }
        let damaged = try await target.list()
        XCTAssertFalse(try XCTUnwrap(damaged.first).canSearch)
        try await target.uninstall("fixture")
    }

    func testUnmanagedDirectoriesAndSymbolicLinksAreNotTrusted() async throws {
        let file = try write()
        let alias = root.appending(path: "link.laplugin")
        try files.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try PluginPackage(url: alias))
        try files.createSymbolicLink(at: directory, withDestinationURL: root)
        await expect(.unsafePath) { try await service.install(from: file) { _ in true } }
        try files.removeItem(at: directory)
        let folder = directory.appending(path: "fixture")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        await expect(.unavailable) { _ = try await service.search(pluginID: "fixture", query: "ignored") }
        await expect(.unsafePath) { try await service.install(from: file) { _ in true } }
        try files.removeItem(at: folder)
        try await service.install(from: file) { _ in true }
        let entry = folder.appending(path: "music.cjs")
        try files.removeItem(at: entry)
        try files.createSymbolicLink(at: entry, withDestinationURL: file)
        let installed = try await service.list()
        XCTAssertNotNil(installed.first?.unavailableReason)
        try files.removeItem(at: folder)
        try files.createSymbolicLink(at: folder, withDestinationURL: root)
        await expect(.unsafePath) { try await service.uninstall("fixture") }
        XCTAssertTrue(files.fileExists(atPath: file.path))
    }

    func testListingPluginsAndSavedFieldsDoesNotReadSecretValues() async throws {
        struct ProtectedSecrets: PluginSecretStorage {
            func containsSecret(pluginID: String, name: String) -> Bool {
                pluginID == "fixture" && ["cookie", "token"].contains(name)
            }
            func readSecret(pluginID: String, name: String) -> String {
                XCTFail("Checking login state must not request password data")
                return ""
            }
            func writeSecrets(pluginID: String, entries: [String: String]) { XCTFail("Unexpected write") }
            func importIfAbsent(pluginID: String, entries: [String: String]) throws -> Bool {
                throw PluginError.unavailable
            }
        }
        let target = PluginService(directory: directory, secretStorage: ProtectedSecrets())
        try await installEnabled(target, at: write())
        let installed = try await target.list()
        let saved = await target.hasSecretConfiguration(pluginID: "fixture", key: "token")
        XCTAssertTrue(try XCTUnwrap(installed.first).hasCookie)
        XCTAssertTrue(saved)
    }

    @MainActor
    func testSignedInPlaylistsAreBrowsableAndSeparateFromOnlineSearch() async throws {
        let code = Self.source
            .replacingOccurrences(of: "async getPlaylists() { return []; }", with: """
                async getPlaylists() { return [{ id:'a', name:'收藏', songCount:31, source:'other' }]; }
                """)
            .replacingOccurrences(of: "async getPlaylistSongs() { return []; }", with: """
                async getPlaylistSongs(id, offset, limit) {
                  return Array.from({length:Math.min(limit,31-offset)}, (_, i) =>
                    ({songmid:String(offset+i), songname:id+String(offset+i), singer:[]}));
                }
                """)
        try await installEnabled(service, at: write(["capabilities": ["search", "stream", "playlists"]], code: code))
        let player = Player(sessionURL: root.appending(path: "private.json"))
        defer { player.terminate() }
        await player.refreshPlaylists(using: service)
        XCTAssertEqual(player.catalog.shelves, [.source(.local)])
        await service.saveCookie(pluginID: "fixture", cookie: "fixture-cookie")
        await player.refreshPlaylists(using: service, loadRemote: false)
        XCTAssertTrue(player.catalog.playlistShelves.isEmpty)
        let plugins = try await service.list()
        XCTAssertTrue(try XCTUnwrap(plugins.first).canLoadPlaylists)
        await player.refreshPlaylists(using: service)
        let shelf = Shelf.provider(ProviderPlaylistID(pluginID: "fixture", playlistID: "a"))
        XCTAssertEqual(player.catalog.playlistShelves, [shelf])
        XCTAssertEqual(player.catalog.count(shelf), 31)
        XCTAssertTrue(player.catalog.tracks(shelf).isEmpty)
        player.browse(shelf)
        await player.loadPlaylistSongs(using: service)
        XCTAssertEqual(player.tracks.last?.title, "a30")
        XCTAssertEqual(player.tracks.count, 31)
        XCTAssertTrue(player.catalog.online.tracks.isEmpty)
        XCTAssertNil(player.current)
        await service.saveCookie(pluginID: "fixture", cookie: "")
        await player.refreshPlaylists(using: service)
        XCTAssertTrue(player.catalog.playlistShelves.isEmpty)
        XCTAssertEqual(player.shelf, .source(.local))
    }

    func testAnonymousNodeSearchAndStreamAndDisable() async throws {
        try await installEnabled(service, at: write())
        let songs = try await service.search(pluginID: "fixture", query: "测试\n曲目", limit: 8)
        let song = try XCTUnwrap(songs.first)
        XCTAssertEqual(song.singer.first?.name, "A")
        XCTAssertEqual(song.interval, 60)
        XCTAssertEqual(song.coverURL?.host, "cover.invalid")
        let stream = try await service.resolveStream(pluginID: "fixture", songmid: song.songmid, mediaMid: song.mediaMid)
        XCTAssertEqual(stream.url.absoluteString, "https://audio.invalid/example.m4a")
        XCTAssertEqual(stream.quality, .m4a)
        XCTAssertEqual(stream.headers["User-Agent"], "Fixture")
        try await service.setEnabled(false, for: "fixture")
        await expect(.disabled) { _ = try await service.resolveStream(pluginID: "fixture", songmid: song.songmid) }
    }

    func testAnonymousNodeLyricsPreserveRawCaptionFields() async throws {
        try await installEnabled(service, at: write(["capabilities": ["stream", "lyrics"]]))
        let plugins = try await service.list()
        XCTAssertTrue(try XCTUnwrap(plugins.first).canFetchLyrics)
        let song = try await service.lyrics(pluginID: "fixture", songmid: "song")
        XCTAssertEqual(song.fields, ["LYRICS": " [00:01]测试\r\n", "YRC": "[1000,500](1000,500,0)字"])
        let qrc = try await service.lyrics(pluginID: "fixture", songmid: "qrc")
        XCTAssertEqual(qrc.fields, ["QRC": #"<Lyric_1 LyricContent="[0,500]字(0,500)"/>"#])
        let fallback = try await service.lyrics(pluginID: "fixture", songmid: "other")
        XCTAssertEqual(fallback.fields, ["LYRICS": "原文"])
        let missing = try await service.lyrics(pluginID: "fixture", songmid: "missing")
        XCTAssertTrue(missing.fields.isEmpty)
        try await service.setEnabled(false, for: "fixture")
        await expect(.disabled) { _ = try await service.lyrics(pluginID: "fixture", songmid: "song") }
    }

    func testLyricsRejectInvalidRequestsAndResponses() async throws {
        try await installEnabled(service, at: write(["capabilities": ["stream", "lyrics"]]))
        for id in ["", String(repeating: "字", count: 1366)] {
            await expect(.invalidRequest) { _ = try await service.lyrics(pluginID: "fixture", songmid: id) }
        }
        for id in ["malformed", "oversized"] {
            await expect(.invalidResult) { _ = try await service.lyrics(pluginID: "fixture", songmid: id) }
        }
    }

    @MainActor
    func testOnlineQueueDefersResolutionAndFeedsTheOriginalWordTimeline() async throws {
        try await installEnabled(service, at: write(["capabilities": ["search", "stream", "lyrics"]]))
        let songs = try await service.search(pluginID: "fixture", query: "测试\n曲目", limit: 8)
        let playlist = RemotePlaylist.online(songs, from: "fixture", using: service)
        let track = try XCTUnwrap(playlist.tracks.first)
        XCTAssertEqual(track.library, .online)
        XCTAssertEqual(track.duration, 60)
        XCTAssertEqual(track.artworkURL?.host, "cover.invalid")
        XCTAssertFalse(track.url.absoluteString.contains("fixture"))
        XCTAssertNil(try JSONEncoder().encode(track).range(of: Data("cover.invalid".utf8)))
        let resolve = try XCTUnwrap(playlist.resolver(for: track))
        let link = try await resolve(.k320)
        XCTAssertEqual(link.quality, .m4a)
        XCTAssertEqual(link.headers["User-Agent"], "Fixture")
        let fetch = try XCTUnwrap(link.lyrics)
        let caption = try await CaptionFile.online(fetch(), duration: track.duration)
        XCTAssertEqual(caption.source, "YRC")
        XCTAssertEqual(caption.lines.first?.words.first?.text, "字")
        XCTAssertEqual(caption.lines.first?.words.first?.time, 1)
        try await service.setEnabled(false, for: "fixture")
        do {
            _ = try await resolve(.k320)
            XCTFail("An old result must not bypass a disabled plugin")
        } catch PluginError.disabled {}
    }

    func testRuntimeIdentityLoginAndUnsafeStreamRejection() async throws {
        for (original, replacement, reason): (String, String, PluginError) in [
            ("id: 'fixture'", "id: 'different'", .incompatible),
            ("https://audio.invalid/example.m4a", "file:///test", .invalidResult),
            ("'User-Agent'", "'Cookie'", .invalidResult),
            ("'Fixture'", "'a\\r\\nb'", .invalidResult)
        ] {
            let source = Self.source.replacingOccurrences(of: original, with: replacement)
            try await installEnabled(service, at: write(code: source))
            await expect(reason) {
                _ = try await service.resolveStream(pluginID: "fixture", songmid: "song", mediaMid: "file")
            }
        }
    }

    func testTimeoutReapsProcessAndNextRequestCanRun() async throws {
        let deadline = PluginService(directory: directory, secretStorage: InMemoryPluginSecrets(), timeout: 0.05)
        let slowSource = Self.source.replacingOccurrences(
            of: "async searchMusic(query, limit) {",
            with: "async searchMusic(query, limit) { await new Promise(() => {});"
        )
        try await installEnabled(deadline, at: write(code: slowSource))
        await expect(.timeout) { _ = try await deadline.search(pluginID: "fixture", query: "ignored") }
        try await installEnabled(service, at: write())
        let songs = try await service.search(pluginID: "fixture", query: "测试\n曲目", limit: 8)
        XCTAssertEqual(songs.count, 1)
    }
}
