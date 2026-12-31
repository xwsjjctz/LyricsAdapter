// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import XCTest
@testable import LyricsAdapter

private final class GDriveMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

final class GDriveTests: XCTestCase {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GDriveMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func jsonResponse(url: URL, status: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }

    override func tearDown() {
        GDriveMockURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - PKCE & ID Token

    func testPKCEPairFormatAndSHA256Challenge() {
        let pair = GDriveAuth.createPKCEPair()
        // 48 random bytes base64url encoded without padding -> 64 chars
        XCTAssertEqual(pair.verifier.count, 64)
        // SHA-256 (32 bytes) base64url encoded without padding -> 43 chars
        XCTAssertEqual(pair.challenge.count, 43)

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        XCTAssertTrue(pair.verifier.unicodeScalars.allSatisfy { allowed.contains($0) })
        XCTAssertTrue(pair.challenge.unicodeScalars.allSatisfy { allowed.contains($0) })

        let expectedDigest = SHA256.hash(data: Data(pair.verifier.utf8))
        XCTAssertEqual(pair.challenge, GDriveAuth.base64URLEncode(Data(expectedDigest)))

        let another = GDriveAuth.createPKCEPair()
        XCTAssertNotEqual(pair.verifier, another.verifier)
    }

    func testExtractEmailFromIDToken() {
        let header = GDriveAuth.base64URLEncode(Data(#"{"alg":"RS256"}"#.utf8))
        let payload = GDriveAuth.base64URLEncode(Data(#"{"sub":"123","email":"listener@example.com"}"#.utf8))
        let jwt = "\(header).\(payload).signature"
        XCTAssertEqual(GDriveAuth.extractEmailFromIDToken(jwt), "listener@example.com")

        let noEmailPayload = GDriveAuth.base64URLEncode(Data(#"{"sub":"123"}"#.utf8))
        XCTAssertNil(GDriveAuth.extractEmailFromIDToken("\(header).\(noEmailPayload).sig"))
        XCTAssertNil(GDriveAuth.extractEmailFromIDToken("not-a-jwt"))
        XCTAssertNil(GDriveAuth.extractEmailFromIDToken(nil))
        XCTAssertNil(GDriveAuth.extractEmailFromIDToken(""))
    }

    // MARK: - Auth Config & Token Refresh

    func testConfigPreservesSecretAndClearsTokensOnClientChange() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gdrive-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let configURL = tempDir.appendingPathComponent("gdrive.json")
        let store = InMemoryGDriveSecretStore()
        let auth = GDriveAuth(
            configURL: configURL,
            secretStore: store,
            session: makeSession(),
            openURL: { _ in false }
        )

        try await auth.saveConfig(
            clientId: "client-1",
            clientSecret: "secret-1",
            folderId: "folderA1",
            folderName: "Music"
        )
        var status = await auth.status()
        XCTAssertTrue(status.configured)
        XCTAssertTrue(status.hasClientSecret)
        XCTAssertFalse(status.authorized)
        XCTAssertEqual(status.folderId, "folderA1")
        XCTAssertEqual(status.folderName, "Music")

        // Empty/nil secret preserves existing stored secret and folder
        try await auth.saveConfig(clientId: "client-1", clientSecret: "", folderId: nil, folderName: nil)
        XCTAssertEqual(try store.readClientSecret(), "secret-1")
        status = await auth.status()
        XCTAssertEqual(status.folderId, "folderA1")

        // Seed a valid token, then verify clientId change clears tokens
        let seeded = GDriveTokens(
            accessToken: "acc-1",
            refreshToken: "ref-1",
            expiresAt: Date().timeIntervalSince1970 + 3600,
            scope: GDriveAuth.oauthScope,
            accountEmail: "user@example.com"
        )
        try store.saveTokensData(JSONEncoder().encode(seeded))
        status = await auth.status()
        XCTAssertTrue(status.authorized)
        XCTAssertEqual(status.accountEmail, "user@example.com")

        try await auth.saveConfig(clientId: "client-2", clientSecret: nil, folderId: nil, folderName: nil)
        status = await auth.status()
        XCTAssertFalse(status.authorized)
        XCTAssertNil(status.accountEmail)
    }

    // MARK: - Validators

    func testValidatorsAndMediaURL() {
        XCTAssertTrue(GDriveClient.isValidFileId("root"))
        XCTAssertTrue(GDriveClient.isValidFileId("1AbCdEf_0123-XYZ"))
        XCTAssertFalse(GDriveClient.isValidFileId("abc")) // shorter than 4
        XCTAssertFalse(GDriveClient.isValidFileId("bad/id"))
        XCTAssertFalse(GDriveClient.isValidFileId("bad id"))
        XCTAssertFalse(GDriveClient.isValidFileId(String(repeating: "a", count: 129)))

        for name in ["song.mp3", "SONG.FLAC", "track.m4a", "a.aac", "b.wav", "c.ogg", "d.opus", "e.aiff", "f.alac"] {
            XCTAssertTrue(GDriveClient.isAudioFileName(name), name)
        }
        for name in ["cover.jpg", "notes.txt", ".mp3", "song.lrc", "song.mp3.bak"] {
            XCTAssertFalse(GDriveClient.isAudioFileName(name), name)
        }

        for name in ["song.lrc", "song.TTML", "song.qrc", "song.yrc"] {
            XCTAssertTrue(GDriveClient.isLyricsFileName(name), name)
        }
        for name in [".lrc", "song.mp3", "song.txt"] {
            XCTAssertFalse(GDriveClient.isLyricsFileName(name), name)
        }

        XCTAssertEqual(
            GDriveClient.mediaURL(for: "file_1234")?.absoluteString,
            "https://www.googleapis.com/drive/v3/files/file_1234?alt=media"
        )
        XCTAssertNil(GDriveClient.mediaURL(for: "bad/id"))
    }

    // MARK: - Folder Listing & Shortcut Resolution

    func testListFoldersResolvesShortcutsAndPaginates() async throws {
        var requests = 0
        GDriveMockURLProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-folders")
            let url = request.url!
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let pageToken = components.queryItems?.first(where: { $0.name == "pageToken" })?.value
            if pageToken == nil {
                return self.jsonResponse(url: url, body: """
                {
                  "nextPageToken": "page2",
                  "files": [
                    { "id": "folder_z", "name": "Zeta", "mimeType": "application/vnd.google-apps.folder" },
                    {
                      "id": "shortcut_1",
                      "name": "Alpha Shared",
                      "mimeType": "application/vnd.google-apps.shortcut",
                      "shortcutDetails": {
                        "targetId": "target_alpha",
                        "targetMimeType": "application/vnd.google-apps.folder"
                      }
                    },
                    {
                      "id": "shortcut_file",
                      "name": "Ignored Song",
                      "mimeType": "application/vnd.google-apps.shortcut",
                      "shortcutDetails": {
                        "targetId": "target_song",
                        "targetMimeType": "audio/flac"
                      }
                    }
                  ]
                }
                """)
            }
            return self.jsonResponse(url: url, body: """
            {
              "files": [
                { "id": "target_alpha", "name": "Alpha Duplicate", "mimeType": "application/vnd.google-apps.folder" },
                { "id": "folder_b", "name": "Beta", "mimeType": "application/vnd.google-apps.folder" }
              ]
            }
            """)
        }

        let client = GDriveClient(session: makeSession(), tokenProvider: { "tok-folders" })
        let folders = try await client.listFolders(parentId: "root")
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(
            folders,
            [
                GDriveFolder(id: "target_alpha", name: "Alpha Shared"),
                GDriveFolder(id: "folder_b", name: "Beta"),
                GDriveFolder(id: "folder_z", name: "Zeta")
            ]
        )
    }

    // MARK: - Recursive Scan, Sidecar Matching & RemotePlaylist

    func testScanAudioFilesRecursesAndMatchesSidecarPriority() async throws {
        var progressCounts: [Int] = []
        let recorder = ProgressRecorder()

        GDriveMockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-scan")
            let url = request.url!
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let q = components.queryItems?.first(where: { $0.name == "q" })?.value ?? ""

            // Root shortcut metadata probe
            if url.path == "/drive/v3/files/root_folder" {
                return self.jsonResponse(url: url, body: """
                { "id": "root_folder", "name": "Music", "mimeType": "application/vnd.google-apps.folder" }
                """)
            }

            if q.contains("'root_folder' in parents") {
                return self.jsonResponse(url: url, body: """
                {
                  "files": [
                    { "id": "audio_1", "name": "Track One.flac", "mimeType": "audio/flac", "size": "12345", "modifiedTime": "2025-01-01T00:00:00Z" },
                    { "id": "lrc_1", "name": "track one.lrc", "mimeType": "text/plain" },
                    { "id": "qrc_1", "name": "Track One.qrc", "mimeType": "text/plain" },
                    { "id": "ttml_1", "name": "TRACK ONE.ttml", "mimeType": "application/xml" },
                    { "id": "audio_2", "name": "Track Two.mp3", "mimeType": "audio/mpeg", "size": "54321" },
                    { "id": "yrc_2", "name": "track two.yrc", "mimeType": "text/plain" },
                    { "id": "lrc_2", "name": "track two.lrc", "mimeType": "text/plain" },
                    {
                      "id": "sub_shortcut",
                      "name": "Linked Album",
                      "mimeType": "application/vnd.google-apps.shortcut",
                      "shortcutDetails": {
                        "targetId": "sub_folder",
                        "targetMimeType": "application/vnd.google-apps.folder"
                      }
                    }
                  ]
                }
                """)
            }

            if q.contains("'sub_folder' in parents") {
                return self.jsonResponse(url: url, body: """
                {
                  "files": [
                    { "id": "audio_3", "name": "Track Three.m4a", "mimeType": "audio/mp4", "size": "999" },
                    { "id": "lrc_3", "name": "Track Three.lrc", "mimeType": "text/plain" },
                    { "id": "ttml_other", "name": "Track One.ttml", "mimeType": "application/xml" }
                  ]
                }
                """)
            }

            return self.jsonResponse(url: url, status: 404, body: #"{"error":{"message":"Not found"}}"#)
        }

        let client = GDriveClient(session: makeSession(), tokenProvider: { "tok-scan" })
        let files = try await client.scanAudioFiles(folderId: "root_folder") { count in
            recorder.append(count)
        }
        progressCounts = recorder.values

        XCTAssertEqual(progressCounts, [2, 3])
        XCTAssertEqual(files.count, 3)

        let one = try XCTUnwrap(files.first(where: { $0.id == "audio_1" }))
        XCTAssertEqual(one.size, 12345)
        XCTAssertEqual(one.modifiedTime, "2025-01-01T00:00:00Z")
        XCTAssertEqual(one.lyricsFileId, "ttml_1")
        XCTAssertEqual(one.lyricsExtension, "ttml")

        let two = try XCTUnwrap(files.first(where: { $0.id == "audio_2" }))
        XCTAssertEqual(two.lyricsFileId, "yrc_2")
        XCTAssertEqual(two.lyricsExtension, "yrc")

        let three = try XCTUnwrap(files.first(where: { $0.id == "audio_3" }))
        XCTAssertEqual(three.lyricsFileId, "lrc_3")
        XCTAssertEqual(three.lyricsExtension, "lrc")
    }

    @MainActor
    func testRemotePlaylistResolverAttachesBearerHeaderAndSidecarLyrics() async throws {
        GDriveMockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-token")
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://www.googleapis.com/drive/v3/files/lrc_abc1?alt=media"
            )
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain; charset=utf-8"]
            )!
            return (response, Data("[00:01.00]Hello Drive".utf8))
        }

        let client = GDriveClient(session: makeSession(), tokenProvider: { "fresh-token" })
        let files = [
            GDriveAudioFile(
                id: "audio_xyz1",
                name: "Evening Song.flac",
                size: 4096,
                modifiedTime: nil,
                lyricsFileId: "lrc_abc1",
                lyricsExtension: "lrc"
            )
        ]

        let playlist = client.remotePlaylist(from: files)
        XCTAssertEqual(playlist.tracks.count, 1)
        let track = playlist.tracks[0]
        XCTAssertEqual(track.library, .cloud)
        XCTAssertEqual(track.title, "Evening Song")

        let resolver = try XCTUnwrap(playlist.resolver(for: track))
        let stream = try await resolver(.flac)
        XCTAssertEqual(
            stream.url.absoluteString,
            "https://www.googleapis.com/drive/v3/files/audio_xyz1?alt=media"
        )
        XCTAssertEqual(stream.headers, ["Authorization": "Bearer fresh-token"])
        XCTAssertEqual(stream.quality, .flac)

        let fetchLyrics = try XCTUnwrap(stream.lyrics)
        let fields = try await fetchLyrics()
        XCTAssertEqual(fields, ["LYRICS": "[00:01.00]Hello Drive"])
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []

    var values: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ value: Int) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(value)
    }
}
