// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class SparkleUpdaterTests: XCTestCase {
    private static let appBundleURL = URL(fileURLWithPath: "/Applications/LyricsAdapter.app")
    private static let cliBinaryURL = URL(fileURLWithPath: "/tmp/LyricsAdapter/.build/debug/LyricsAdapter")
    private static let validFeed = "https://example.com/appcast.xml"
    private static let validKey = Data(repeating: 0x2A, count: 32).base64EncodedString()
    private static let zeroKey = Data(repeating: 0x00, count: 32).base64EncodedString()

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "app.lyricsadapter.swiftui.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    private func releaseData(version: String, arch: String = "arm64") throws -> Data {
        let name = "LyricsAdapter-SwiftUI-\(version)-mac-\(arch).dmg"
        let payload: [[String: Any]] = [[
            "tag_name": "v\(version)",
            "draft": false,
            "prerelease": false,
            "assets": [["name": name, "state": "uploaded"]]
        ]]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - SparkleConfiguration

    func testValidAppBundleConfigurationIsReady() {
        let config = SparkleConfiguration(
            bundleURL: Self.appBundleURL,
            infoDictionary: [
                SparkleConfiguration.feedURLKey: Self.validFeed,
                SparkleConfiguration.publicEDKeyKey: Self.validKey,
                SparkleConfiguration.enableAutomaticChecksKey: false
            ]
        )
        XCTAssertTrue(config.isAppBundle)
        XCTAssertEqual(config.feedURL?.absoluteString, Self.validFeed)
        XCTAssertEqual(config.publicEDKey, Self.validKey)
        XCTAssertTrue(config.hasValidPublicEDKey)
        XCTAssertFalse(config.automaticChecksDefault)
        XCTAssertTrue(config.isReady)
    }

    func testRejectsMissingKeyAndInvalidKeys() {
        let missing = SparkleConfiguration(
            bundleURL: Self.appBundleURL,
            infoDictionary: [SparkleConfiguration.feedURLKey: Self.validFeed]
        )
        XCTAssertFalse(missing.isReady)
        XCTAssertFalse(missing.hasValidPublicEDKey)
        XCTAssertNil(missing.publicEDKey)

        let placeholders = [
            "",
            "   ",
            "REPLACE_WITH_ED25519_PUBLIC_KEY",
            "not-base64!!!",
            Data(repeating: 0x01, count: 16).base64EncodedString(),
            Data(repeating: 0x01, count: 33).base64EncodedString(),
            Self.zeroKey
        ]
        for key in placeholders {
            let config = SparkleConfiguration(
                bundleURL: Self.appBundleURL,
                infoDictionary: [
                    SparkleConfiguration.feedURLKey: Self.validFeed,
                    SparkleConfiguration.publicEDKeyKey: key
                ]
            )
            XCTAssertFalse(config.isReady, "Key should be rejected: \(key)")
            XCTAssertFalse(config.hasValidPublicEDKey, "Key should be invalid: \(key)")
        }
    }

    func testRejectsHTTPAndMalformedFeedURLs() {
        let invalidFeeds = [
            "",
            "   ",
            "http://example.com/appcast.xml",
            "ftp://example.com/appcast.xml",
            "file:///tmp/appcast.xml",
            "https://",
            "not a url"
        ]
        for feed in invalidFeeds {
            let config = SparkleConfiguration(
                bundleURL: Self.appBundleURL,
                infoDictionary: [
                    SparkleConfiguration.feedURLKey: feed,
                    SparkleConfiguration.publicEDKeyKey: Self.validKey
                ]
            )
            XCTAssertFalse(config.isReady, "Feed URL should be rejected: \(feed)")
            XCTAssertNil(config.feedURL, "Feed URL should not parse as valid HTTPS URL: \(feed)")
        }
    }

    func testRejectsNonAppBundleEvenWithValidKeys() {
        let config = SparkleConfiguration(
            bundleURL: Self.cliBinaryURL,
            infoDictionary: [
                SparkleConfiguration.feedURLKey: Self.validFeed,
                SparkleConfiguration.publicEDKeyKey: Self.validKey
            ]
        )
        XCTAssertFalse(config.isAppBundle)
        XCTAssertNotNil(config.feedURL)
        XCTAssertTrue(config.hasValidPublicEDKey)
        XCTAssertFalse(config.isReady)
    }

    func testPrereleaseChannelPolicyMatchesNativeUpdates() {
        XCTAssertTrue(SparkleConfiguration.allowsPrerelease(for: "0.3.0"))
        XCTAssertTrue(SparkleConfiguration.allowsPrerelease(for: "1.2.0-beta.1"))
        XCTAssertFalse(SparkleConfiguration.allowsPrerelease(for: "1.0.0"))
        XCTAssertFalse(SparkleConfiguration.allowsPrerelease(for: "1.0.0+build-arm64"))
        XCTAssertFalse(SparkleConfiguration.allowsPrerelease(for: "2.3.4"))
    }

    // MARK: - AppUpdater fallback state transitions

    @MainActor
    func testFallbackTransitionsCheckingToUpToDate() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let entered = expectation(description: "fallback loader started")
        var pending: CheckedContinuation<(Data, URLResponse), Error>?
        let updater = AppUpdater(
            bundle: .main,
            defaults: defaults,
            fallbackLoader: { _ in
                entered.fulfill()
                return try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                }
            },
            allowSparkle: false
        )

        XCTAssertFalse(updater.usesSparkle)
        XCTAssertEqual(updater.phase, .idle)

        let checkTask = Task { await updater.performFallbackCheck() }
        await fulfillment(of: [entered], timeout: 2.0)
        XCTAssertEqual(updater.phase, .checking)

        let url = URL(string: "https://api.github.com/repos/xwsjjctz/LyricsAdapter/releases?per_page=30")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        pending?.resume(returning: (Data("[]".utf8), response))
        await checkTask.value

        XCTAssertEqual(updater.phase, .upToDate)
    }

    @MainActor
    func testFallbackTransitionsCheckingToAvailable() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let arch = NativeUpdates.Architecture.current.rawValue
        let data = try releaseData(version: "99.0.0", arch: arch)
        let updater = AppUpdater(
            bundle: .main,
            defaults: defaults,
            fallbackLoader: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (data, response)
            },
            allowSparkle: false
        )

        await updater.performFallbackCheck()
        XCTAssertEqual(
            updater.phase,
            .available(
                version: "99.0.0",
                url: URL(string: "https://github.com/xwsjjctz/LyricsAdapter/releases/tag/v99.0.0#assets")
            )
        )
    }

    @MainActor
    func testFallbackTransitionsCheckingToError() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let offlineUpdater = AppUpdater(
            bundle: .main,
            defaults: defaults,
            fallbackLoader: { _ in throw URLError(.notConnectedToInternet) },
            allowSparkle: false
        )
        await offlineUpdater.performFallbackCheck()
        guard case .error(let offlineMessage) = offlineUpdater.phase else {
            return XCTFail("Expected .error phase, got \(offlineUpdater.phase)")
        }
        XCTAssertFalse(offlineMessage.isEmpty)

        let serverErrorUpdater = AppUpdater(
            bundle: .main,
            defaults: defaults,
            fallbackLoader: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (Data("[]".utf8), response)
            },
            allowSparkle: false
        )
        await serverErrorUpdater.performFallbackCheck()
        guard case .error = serverErrorUpdater.phase else {
            return XCTFail("Expected .error phase on HTTP 500, got \(serverErrorUpdater.phase)")
        }
    }

    @MainActor
    func testFallbackPersistsAutoCheckPreferenceAndSkipsBackgroundCheck() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var called = false
        let updater = AppUpdater(
            bundle: .main,
            defaults: defaults,
            fallbackLoader: { _ in
                called = true
                throw URLError(.badURL)
            },
            allowSparkle: false
        )

        updater.automaticallyChecksForUpdates = false
        XCTAssertFalse(defaults.bool(forKey: "appUpdater.automaticallyChecksForUpdates"))
        updater.checkInBackgroundIfNeeded()
        XCTAssertFalse(called)
        XCTAssertEqual(updater.phase, .idle)
    }

    @MainActor
    func testSettingsSectionRendersOffline() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let updater = AppUpdater(bundle: .main, defaults: defaults, allowSparkle: false)
        let view = AppUpdaterSettingsSection(updater: updater)
            .font(.system(size: 13))
            .toggleStyle(.switch)
            .padding(22)
            .frame(width: 640)
            .background(.background)
        let renderer = ImageRenderer(content: view)
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 640)
        XCTAssertGreaterThan(image.height, 44)
    }
}
