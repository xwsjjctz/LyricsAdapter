// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class NativeUpdatesTests: XCTestCase {
    private let stable = NativeUpdates(currentVersion: "1.0.0", architecture: .arm64)!

    private func release(_ version: String, arch: String = "arm64", draft: Bool = false,
                         prerelease: Bool = false, assets: [Any]? = nil) -> [String: Any] {
        let name = "LyricsAdapter-SwiftUI-\(version)-mac-\(arch).dmg"
        return ["tag_name": "v\(version)", "draft": draft, "prerelease": prerelease,
                "html_url": "https://example.org/untrusted",
                "assets": assets ?? [["name": name, "state": "uploaded", "browser_download_url": "file:///fake.dmg"]]]
    }

    private func feed(_ entries: [Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: entries)
    }

    @MainActor
    func testSettingsEntryFitsOffline() throws {
        let panel = VStack(alignment: .leading, spacing: 18) {
            NativeUpdatesView(currentVersion: "0.3.0")
            Divider()
            NativeUpdatesView()
        }.padding(22).frame(width: 640).background(.background)
        let renderer = ImageRenderer(content: panel)
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 640)
        XCTAssertGreaterThan(image.height, 44)
    }

    func testSemVerPrecedenceAndValidation() throws {
        let sequence = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta.2", "1.0.0-beta.10",
                        "1.0.0-beta.99999999999999999999999", "1.0.0-rc.1", "1.0.0", "2.0.0", "10.0.0",
                        "999999999999999999999.0.0", "1000000000000000000000.0.0"]
        for (lower, higher) in zip(sequence, sequence.dropFirst()) {
            XCTAssertLessThan(try XCTUnwrap(NativeUpdateVersion(lower)), try XCTUnwrap(NativeUpdateVersion(higher)))
        }
        XCTAssertEqual(NativeUpdateVersion("1.0.0+001"), NativeUpdateVersion("1.0.0+ci-build"))
        XCTAssertNotNil(NativeUpdateVersion("1.0.0-01a+001"))
        XCTAssertNotNil(NativeUpdateVersion("1.0.0+" + String(repeating: "a", count: 122)))
        for invalid in ["", "1.2", "v1.2.3", "01.2.3", "1.02.3", "1.2.03", "1.2.3-beta.01", "1.2.3-a..b",
                        "1.2.3+", "1.2.3+build.", "1.2.3\n", "1.2.3-测试", "1.2.3/other", "1.2.3#fragment",
                        "1.2.3+" + String(repeating: "a", count: 123)] {
            XCTAssertNil(NativeUpdates(currentVersion: invalid), invalid)
        }
    }

    func testNewestEligibleNativeBuildAndTrustedPageOnly() throws {
        let data = try feed([NSNull(), ["tag_name": 9], release("9.1.0", draft: true), release("9.0.0", arch: "x64"),
                             release("8.0.0", prerelease: true), release("7.0.0-rc.1"), release("6.0.0-beta.01"),
                             release("5.0.0/other"), release("1.9.9"), release("1.10.0+ci-2", arch: "universal"),
                             release("1.8.0"), release("1.0.0")])
        let update = try XCTUnwrap(stable.latest(in: data))
        XCTAssertEqual(update.version, "1.10.0+ci-2")
        XCTAssertEqual(update.assetName, "LyricsAdapter-SwiftUI-1.10.0+ci-2-mac-universal.dmg")
        XCTAssertEqual(update.releaseURL.absoluteString, "https://github.com/xwsjjctz/LyricsAdapter/releases/tag/v1.10.0%2Bci-2#assets")
        let intel = try XCTUnwrap(NativeUpdates(currentVersion: "1.0.0", architecture: .x64))
        XCTAssertEqual(try intel.latest(in: data)?.version, "9.0.0")
    }

    func testRejectsNonExactOrIncompleteAssetsAndPrefersUnifiedMacDMG() throws {
        let wrong = ["LyricsAdapter-2.0.1-mac-arm64.dmg", "LyricsAdapter-2.0.0-mac-x64.dmg",
                     "LyricsAdapter-SwiftUI-2.0.1-mac-arm64.dmg", "LyricsAdapter-SwiftUI-2.0.0-mac-x64.dmg",
                     "LyricsAdapter-2.0.0-mac-arm64.DMG", "LyricsAdapter-2.0.0-mac-arm64.dmg.zip"]
        let unified = "LyricsAdapter-2.0.0-mac-arm64.dmg"
        let legacyNative = "LyricsAdapter-SwiftUI-2.0.0-mac-arm64.dmg"
        var assets: [Any] = wrong.map { ["name": $0, "state": "uploaded"] }
        assets += [NSNull(), ["name": unified], ["name": unified, "state": "new"]]
        var missingDraft = release("3.0.0")
        missingDraft.removeValue(forKey: "draft")
        XCTAssertNil(try stable.latest(in: feed([missingDraft, release("2.0.0", assets: assets),
                                                 release("1.0.0+build"), release("0.9.9")])))

        // Accepts legacy SwiftUI DMG name when unified macOS DMG is absent.
        var fallbackAssets = assets
        fallbackAssets.append(["name": legacyNative, "state": "uploaded"])
        let fallbackUpdate = try XCTUnwrap(stable.latest(in: feed([release("2.0.0", assets: fallbackAssets)])))
        XCTAssertEqual(fallbackUpdate.assetName, legacyNative)

        // Prefers unified macOS DMG (`LyricsAdapter-<ver>-mac-arm64.dmg`) when present.
        assets += [["name": "LyricsAdapter-2.0.0-mac-universal.dmg", "state": "uploaded"],
                   ["name": legacyNative, "state": "uploaded"],
                   ["name": unified, "state": "uploaded"]]
        var unprefixed = release("2.0.0", assets: assets)
        unprefixed["tag_name"] = "2.0.0"
        let update = try XCTUnwrap(stable.latest(in: feed([unprefixed])))
        XCTAssertEqual(update.assetName, unified)
        XCTAssertEqual(update.releaseURL.absoluteString, "https://github.com/xwsjjctz/LyricsAdapter/releases/tag/2.0.0#assets")
    }

    func testPrereleaseChannelsMatchManualMacChecks() throws {
        let data = try feed([release("0.4.1", prerelease: true), release("0.4.2", prerelease: true)])
        let early = try XCTUnwrap(NativeUpdates(currentVersion: "0.3.0", architecture: .arm64))
        XCTAssertEqual(try early.latest(in: data)?.version, "0.4.2")
        let beta = try XCTUnwrap(NativeUpdates(currentVersion: "1.1.0-beta.2", architecture: .arm64))
        let preview = try feed([release("1.1.0-beta.10", prerelease: true), release("1.1.0-beta.01")])
        XCTAssertEqual(try beta.latest(in: preview)?.version, "1.1.0-beta.10")
        XCTAssertNil(try stable.latest(in: preview))
    }

    func testRequestIsFixedAnonymousAndEmptyListIsNotAnError() async throws {
        let update = try await stable.check { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/xwsjjctz/LyricsAdapter/releases?per_page=30")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
            XCTAssertEqual(request.timeoutInterval, 15)
            return (Data("[]".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertNil(update)
    }

    func testNetworkHTTPAndInvalidResponseDoNotMasqueradeAsNoBuild() async {
        do {
            _ = try await stable.check { _ in throw URLError(.notConnectedToInternet) }
            XCTFail("Expected a transport error")
        } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        for status in [302, 403, 500] {
            do {
                _ = try await stable.check { request in
                    (Data("[]".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
                XCTFail("Expected an HTTP error")
            } catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
        }
        XCTAssertThrowsError(try stable.latest(in: Data("{}".utf8)))
        XCTAssertThrowsError(try stable.latest(in: Data("invalid".utf8)))
    }
}
