// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import XCTest
@testable import LyricsAdapter

final class PluginCatalogTests: XCTestCase {
    private static let v2URL = URL(string: "\(OfficialPluginCatalog.packageDirectory)catalog.v2.json")!
    private static let v1URL = URL(string: "\(OfficialPluginCatalog.packageDirectory)catalog.json")!
    private static let releaseURL = URL(string: "https://api.github.com/repos/\(OfficialPluginCatalog.repository)/releases/latest")!
    private static let sampleDigest = String(repeating: "a", count: 64)

    private actor RequestLog {
        private(set) var urls: [URL] = []

        func record(_ url: URL) {
            urls.append(url)
        }
    }

    private static func response(
        url: URL,
        status: Int,
        body: Data = Data(),
        headers: [String: String] = [:]
    ) -> (Data, URLResponse) {
        let http = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, http)
    }

    private func jsonData(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testParseValidCatalogV2WithBuiltInAndExtraPlugins() async throws {
        let log = RequestLog()
        let v2Payload = try jsonData([
            "apiVersion": 2,
            "plugins": [
                [
                    "id": "translator",
                    "name": "Lyrics Translator",
                    "kind": "lyrics.translation",
                    "version": "2.0.0-beta.1",
                    "url": "https://github.com/xwsjjctz/LyricsAdapter-Extra/releases/download/v2.0.0-beta.1/translator.laplugin",
                    "sha256": Self.sampleDigest,
                    "description": "Translate lyrics inline"
                ],
                [
                    "id": "netease",
                    "name": "NetEase Override Name Ignored",
                    "kind": "music.source",
                    "version": "1.2.0",
                    "url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.2.0/netease.laplugin",
                    "sha256": Self.sampleDigest
                ],
                [
                    "id": "qq",
                    "name": "QQ Override Name Ignored",
                    "kind": "music.source",
                    "version": "1.1.0",
                    "file": "qq.laplugin",
                    "sha256": Self.sampleDigest,
                    "description": "Official QQ Music source"
                ]
            ]
        ])

        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                let url = request.url!
                await log.record(url)
                if url == Self.v2URL {
                    return Self.response(url: url, status: 200, body: v2Payload)
                }
                XCTFail("Unexpected request: \(url)")
                return Self.response(url: url, status: 404)
            },
            retryDelay: 0
        )

        let entries = try await catalog.list()
        XCTAssertEqual(entries.map(\.id), ["qq", "netease", "translator"])

        XCTAssertEqual(entries[0].name, "QQ 音乐")
        XCTAssertEqual(entries[0].kind, .musicSource)
        XCTAssertEqual(entries[0].version, "1.1.0")
        XCTAssertEqual(entries[0].description, "Official QQ Music source")
        XCTAssertEqual(entries[0].downloadURL?.absoluteString, "\(OfficialPluginCatalog.packageDirectory)qq.laplugin")
        XCTAssertEqual(entries[0].sha256, Self.sampleDigest)
        XCTAssertTrue(entries[0].isAvailable)

        XCTAssertEqual(entries[1].name, "网易云音乐")
        XCTAssertEqual(entries[1].version, "1.2.0")
        XCTAssertEqual(
            entries[1].downloadURL?.absoluteString,
            "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.2.0/netease.laplugin"
        )

        XCTAssertEqual(entries[2].name, "Lyrics Translator")
        XCTAssertEqual(entries[2].kind, .lyricsTranslation)
        XCTAssertEqual(entries[2].version, "2.0.0-beta.1")
        XCTAssertEqual(entries[2].description, "Translate lyrics inline")
        XCTAssertEqual(
            entries[2].downloadURL?.absoluteString,
            "https://github.com/xwsjjctz/LyricsAdapter-Extra/releases/download/v2.0.0-beta.1/translator.laplugin"
        )

        let requested = await log.urls
        XCTAssertEqual(requested, [Self.v2URL])
    }

    func testPartialCatalogV2KeepsBuiltInEntriesAsUnreleased() async throws {
        let v2Payload = try jsonData([
            "apiVersion": 2,
            "plugins": [
                [
                    "id": "kugou",
                    "name": "KuGou",
                    "kind": "music.source",
                    "version": "0.1.0",
                    "file": "kugou.laplugin",
                    "sha256": Self.sampleDigest
                ]
            ]
        ])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                Self.response(url: request.url!, status: 200, body: v2Payload)
            },
            retryDelay: 0
        )

        let entries = try await catalog.list()
        XCTAssertEqual(entries.map(\.id), ["qq", "netease", "kugou"])
        XCTAssertFalse(entries[0].isAvailable)
        XCTAssertNil(entries[0].version)
        XCTAssertFalse(entries[1].isAvailable)
        XCTAssertNil(entries[1].version)
        XCTAssertTrue(entries[2].isAvailable)
    }

    func testInvalidCatalogV2ThrowsWithoutDowngradingToV1OrReleases() async throws {
        let log = RequestLog()
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                let url = request.url!
                await log.record(url)
                if url == Self.v2URL {
                    return Self.response(url: url, status: 200, body: Data("{not json".utf8))
                }
                XCTFail("Must not downgrade after invalid v2 catalog: \(url)")
                return Self.response(url: url, status: 404)
            },
            retryDelay: 0
        )

        do {
            _ = try await catalog.list()
            XCTFail("Expected invalidCatalog error")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .invalidCatalog)
        }

        let requested = await log.urls
        XCTAssertEqual(requested, [Self.v2URL])
    }

    func testInvalidCatalogV2ApiVersionThrowsWithoutDowngrade() async throws {
        let badPayload = try jsonData(["apiVersion": 3, "plugins": []])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                Self.response(url: request.url!, status: 200, body: badPayload)
            },
            retryDelay: 0
        )

        do {
            _ = try await catalog.list()
            XCTFail("Expected invalidCatalog error")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .invalidCatalog)
        }
    }

    func testFallbackFrom404V2ToValidV1Catalog() async throws {
        let log = RequestLog()
        let v1Payload = try jsonData([
            "apiVersion": 1,
            "plugins": [
                [
                    "id": "qq",
                    "version": "1.0.2",
                    "file": "qq.laplugin",
                    "sha256": Self.sampleDigest
                ]
            ]
        ])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                let url = request.url!
                await log.record(url)
                if url == Self.v2URL {
                    return Self.response(url: url, status: 404)
                }
                if url == Self.v1URL {
                    return Self.response(url: url, status: 200, body: v1Payload)
                }
                XCTFail("Unexpected request: \(url)")
                return Self.response(url: url, status: 404)
            },
            retryDelay: 0
        )

        let entries = try await catalog.list()
        XCTAssertEqual(entries.map(\.id), ["qq", "netease"])
        XCTAssertEqual(entries[0].version, "1.0.2")
        XCTAssertEqual(entries[0].downloadURL?.absoluteString, "\(OfficialPluginCatalog.packageDirectory)qq.laplugin")
        XCTAssertEqual(entries[0].sha256, Self.sampleDigest)
        XCTAssertNil(entries[1].version)
        XCTAssertFalse(entries[1].isAvailable)

        let requested = await log.urls
        XCTAssertEqual(requested, [Self.v2URL, Self.v1URL])
    }

    func testCatalogV1RejectsUnknownPluginID() async throws {
        let v1Payload = try jsonData([
            "apiVersion": 1,
            "plugins": [
                [
                    "id": "thirdparty",
                    "version": "1.0.0",
                    "file": "thirdparty.laplugin",
                    "sha256": Self.sampleDigest
                ]
            ]
        ])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                if request.url == Self.v2URL {
                    return Self.response(url: request.url!, status: 404)
                }
                return Self.response(url: request.url!, status: 200, body: v1Payload)
            },
            retryDelay: 0
        )

        do {
            _ = try await catalog.list()
            XCTFail("Expected invalidEntry error")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .invalidEntry)
        }
    }

    func testFallbackToGitHubLatestReleaseWhenBothCatalogsMissing() async throws {
        let log = RequestLog()
        let releasePayload = try jsonData([
            "tag_name": "v1.4.0",
            "assets": [
                [
                    "name": "netease.laplugin",
                    "browser_download_url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.4.0/netease.laplugin",
                    "digest": "sha256:\(Self.sampleDigest)"
                ]
            ]
        ])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                let url = request.url!
                await log.record(url)
                if url == Self.v2URL || url == Self.v1URL {
                    return Self.response(url: url, status: 404)
                }
                if url == Self.releaseURL {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
                    return Self.response(url: url, status: 200, body: releasePayload)
                }
                XCTFail("Unexpected request: \(url)")
                return Self.response(url: url, status: 404)
            },
            retryDelay: 0
        )

        let entries = try await catalog.list()
        XCTAssertEqual(entries.map(\.id), ["qq", "netease"])
        XCTAssertFalse(entries[0].isAvailable)
        XCTAssertTrue(entries[1].isAvailable)
        XCTAssertEqual(entries[1].version, "1.4.0")
        XCTAssertEqual(entries[1].sha256, Self.sampleDigest)

        let requested = await log.urls
        XCTAssertEqual(requested, [Self.v2URL, Self.v1URL, Self.releaseURL])
    }

    func testAllMissingReturnsBuiltInEntriesAsUnreleased() async throws {
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                Self.response(url: request.url!, status: 404)
            },
            retryDelay: 0
        )

        let entries = try await catalog.list()
        XCTAssertEqual(entries, OfficialPluginCatalog.builtInEntries)
        XCTAssertFalse(entries[0].isAvailable)
        XCTAssertFalse(entries[1].isAvailable)
    }

    func testRejectsUntrustedOrMalformedDownloadURLs() async throws {
        let invalidEntries: [[String: Any]] = [
            // Non-owner GitHub repository
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "https://github.com/attacker/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Non-HTTPS URL
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "http://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Query parameter
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin?foo=bar",
                "sha256": Self.sampleDigest
            ],
            // Fragment
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin#frag",
                "sha256": Self.sampleDigest
            ],
            // Userinfo
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "https://user@github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Wrong asset filename
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/netease.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Both file and url
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "file": "qq.laplugin",
                "url": "https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Traversal in file
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "file": "../qq.laplugin",
                "sha256": Self.sampleDigest
            ],
            // Invalid SHA-256 (uppercase)
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "1.0.0",
                "file": "qq.laplugin",
                "sha256": String(repeating: "A", count: 64)
            ],
            // Invalid SemVer
            [
                "id": "qq", "name": "QQ", "kind": "music.source", "version": "v1.0.0",
                "file": "qq.laplugin",
                "sha256": Self.sampleDigest
            ]
        ]

        for entry in invalidEntries {
            let payload = try jsonData(["apiVersion": 2, "plugins": [entry]])
            let catalog = OfficialPluginCatalog(
                fetcher: { request in
                    Self.response(url: request.url!, status: 200, body: payload)
                },
                retryDelay: 0
            )
            do {
                _ = try await catalog.list()
                XCTFail("Expected invalidEntry for \(entry)")
            } catch {
                XCTAssertEqual(error as? PluginCatalogError, .invalidEntry)
            }
        }
    }

    func testReleaseFallbackRejectsNonOwnerOrHTTPAssetURL() async throws {
        let badRelease = try jsonData([
            "tag_name": "v1.0.0",
            "assets": [
                [
                    "name": "qq.laplugin",
                    "browser_download_url": "http://github.com/xwsjjctz/LyricsAdapter-Music-Plugins/releases/download/v1.0.0/qq.laplugin"
                ]
            ]
        ])
        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                if request.url == Self.releaseURL {
                    return Self.response(url: request.url!, status: 200, body: badRelease)
                }
                return Self.response(url: request.url!, status: 404)
            },
            retryDelay: 0
        )

        do {
            _ = try await catalog.list()
            XCTFail("Expected invalidEntry for insecure release asset URL")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .invalidEntry)
        }
    }

    func testDownloadPackageVerifiesSHA256AndCleansMismatch() async throws {
        let payload = Data("{\"manifest\":{},\"code\":\"ok\",\"sha256\":\"0\"}".utf8)
        let goodDigest = sha256Hex(payload)
        let packageURL = URL(string: "\(OfficialPluginCatalog.packageDirectory)qq.laplugin")!

        let catalog = OfficialPluginCatalog(
            fetcher: { request in
                Self.response(url: request.url!, status: 200, body: payload)
            },
            retryDelay: 0
        )

        let validEntry = OfficialPluginEntry(
            id: "qq",
            name: "QQ 音乐",
            kind: .musicSource,
            version: "1.0.0",
            description: nil,
            downloadURL: packageURL,
            sha256: goodDigest
        )
        let tempURL = try await catalog.downloadPackage(validEntry)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        XCTAssertEqual(tempURL.pathExtension, "laplugin")
        XCTAssertEqual(try Data(contentsOf: tempURL), payload)

        let badEntry = OfficialPluginEntry(
            id: "qq",
            name: "QQ 音乐",
            kind: .musicSource,
            version: "1.0.0",
            description: nil,
            downloadURL: packageURL,
            sha256: String(repeating: "0", count: 64)
        )
        do {
            _ = try await catalog.downloadPackage(badEntry)
            XCTFail("Expected checksumMismatch")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .checksumMismatch)
        }

        let unreleasedEntry = OfficialPluginEntry(
            id: "qq",
            name: "QQ 音乐",
            kind: .musicSource,
            version: nil,
            description: nil,
            downloadURL: nil,
            sha256: nil
        )
        do {
            _ = try await catalog.downloadPackage(unreleasedEntry)
            XCTFail("Expected unreleased")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .unreleased)
        }

        let unknownEntry = OfficialPluginEntry(
            id: "../evil",
            name: "Evil",
            kind: .musicSource,
            version: "1.0.0",
            description: nil,
            downloadURL: packageURL,
            sha256: nil
        )
        do {
            _ = try await catalog.downloadPackage(unknownEntry)
            XCTFail("Expected unknownPlugin")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .unknownPlugin)
        }
    }

    func testDownloadPackageRetriesTransientErrorAndRejectsOversized() async throws {
        actor Counter {
            var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }
        let counter = Counter()
        let payload = Data("ok".utf8)
        let url = URL(string: "\(OfficialPluginCatalog.packageDirectory)qq.laplugin")!
        let retryingCatalog = OfficialPluginCatalog(
            fetcher: { request in
                let attempt = await counter.next()
                if attempt < 3 {
                    throw URLError(.timedOut)
                }
                return Self.response(url: request.url!, status: 200, body: payload)
            },
            retryDelay: 0
        )
        let entry = OfficialPluginEntry(
            id: "qq",
            name: "QQ 音乐",
            kind: .musicSource,
            version: "1.0.0",
            description: nil,
            downloadURL: url,
            sha256: sha256Hex(payload)
        )
        let file = try await retryingCatalog.downloadPackage(entry)
        defer { try? FileManager.default.removeItem(at: file) }
        let attempts = await counter.count
        XCTAssertEqual(attempts, 3)

        let oversizedCatalog = OfficialPluginCatalog(
            fetcher: { request in
                Self.response(
                    url: request.url!,
                    status: 200,
                    body: Data("x".utf8),
                    headers: ["Content-Length": "\(OfficialPluginCatalog.packageLimit + 1)"]
                )
            },
            retryDelay: 0
        )
        do {
            _ = try await oversizedCatalog.downloadPackage(entry)
            XCTFail("Expected oversized error")
        } catch {
            XCTAssertEqual(error as? PluginCatalogError, .oversized)
        }
    }

    func testEntryMatchesSearchQuery() {
        let entry = OfficialPluginEntry(
            id: "netease-extra",
            name: "网易云扩展",
            kind: .lyricsTranslation,
            version: "1.0.0",
            description: "Bilingual subtitles for songs",
            downloadURL: nil,
            sha256: nil
        )
        XCTAssertTrue(entry.matches(""))
        XCTAssertTrue(entry.matches("   "))
        XCTAssertTrue(entry.matches("NETEASE"))
        XCTAssertTrue(entry.matches("网易云"))
        XCTAssertTrue(entry.matches("bilingual"))
        XCTAssertTrue(entry.matches("lyrics.translation"))
        XCTAssertFalse(entry.matches("spotify"))
    }
}
