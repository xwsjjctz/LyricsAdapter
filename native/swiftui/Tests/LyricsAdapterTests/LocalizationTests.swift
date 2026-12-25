// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import LyricsAdapter

final class LocalizationTests: XCTestCase {
    private func loadTableFromSourceTree(locale: String) throws -> [String: String] {
        let testFile = URL(fileURLWithPath: #filePath)
        let stringsURL = testFile
            .deletingLastPathComponent() // LyricsAdapterTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // native/swiftui
            .appendingPathComponent("Sources/LyricsAdapter/Resources/\(locale).lproj/Localizable.strings")
        let dictionary = try XCTUnwrap(NSDictionary(contentsOf: stringsURL) as? [String: String],
                                       "Failed to load \(locale).lproj/Localizable.strings")
        return dictionary
    }

    func testStringTablesLoadAndShareIdenticalNonEmptyKeys() throws {
        let zhTable = try L10n.stringTable(for: .zhHans) ?? loadTableFromSourceTree(locale: "zh-Hans")
        let enTable = try L10n.stringTable(for: .en) ?? loadTableFromSourceTree(locale: "en")

        XCTAssertFalse(zhTable.isEmpty, "zh-Hans Localizable.strings must not be empty")
        XCTAssertFalse(enTable.isEmpty, "en Localizable.strings must not be empty")

        let zhKeys = Set(zhTable.keys)
        let enKeys = Set(enTable.keys)

        let missingInEn = zhKeys.subtracting(enKeys).sorted()
        let missingInZh = enKeys.subtracting(zhKeys).sorted()

        XCTAssertTrue(missingInEn.isEmpty, "Keys missing in en.lproj: \(missingInEn)")
        XCTAssertTrue(missingInZh.isEmpty, "Keys missing in zh-Hans.lproj: \(missingInZh)")

        for key in zhKeys {
            let zhValue = zhTable[key] ?? ""
            let enValue = enTable[key] ?? ""
            XCTAssertFalse(zhValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "Empty zh-Hans value for key: \(key)")
            XCTAssertFalse(enValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "Empty en value for key: \(key)")
        }
    }

    func testDistinctLocalizedStringsForMenuAndSettingsKeys() throws {
        let keys = [
            "menu.file",
            "menu.edit",
            "menu.view",
            "menu.window",
            "menu.help",
            "menu.settings",
            "menu.checkUpdates",
            "menu.importFiles",
            "menu.importFolder",
            "menu.searchMusic",
            "menu.onlineSearch",
            "menu.commandPalette",
            "menu.playback",
            "menu.play",
            "menu.pause",
            "menu.previous",
            "menu.next",
            "menu.enterFocus",
            "menu.exitFocus",
            "menu.locateCurrent",
            "menu.switchWall",
            "menu.switchList",
            "menu.playMode",
            "menu.credits",
            "menu.portrait",
            "menu.landscape",
            "settings.general",
            "settings.shortcuts",
            "settings.plugins",
            "settings.cloud",
            "settings.experimental",
            "settings.language",
            "settings.language.system",
            "settings.language.restartHint",
            "settings.updates",
            "settings.updates.check",
            "settings.updates.auto"
        ]

        // Only assert against L10n.string when the resource bundle is present in this test build;
        // otherwise verify via the source-tree tables so the check stays valid pre-wiring.
        let bundleAvailable = L10n.stringTable(for: .en) != nil && L10n.stringTable(for: .zhHans) != nil
        let zhTable = try L10n.stringTable(for: .zhHans) ?? loadTableFromSourceTree(locale: "zh-Hans")
        let enTable = try L10n.stringTable(for: .en) ?? loadTableFromSourceTree(locale: "en")

        for key in keys {
            let zh = bundleAvailable ? L10n.string(key, language: .zhHans) : (zhTable[key] ?? key)
            let en = bundleAvailable ? L10n.string(key, language: .en) : (enTable[key] ?? key)
            XCTAssertNotEqual(zh, key, "zh-Hans lookup fell back to key: \(key)")
            XCTAssertNotEqual(en, key, "en lookup fell back to key: \(key)")
            XCTAssertNotEqual(zh, en, "Expected distinct zh-Hans and en strings for key: \(key)")
        }
    }

    func testLanguageResolutionAndDisplayNames() {
        XCTAssertEqual(L10n.resolvedLanguage(for: .zhHans, preferredLanguages: ["en-US"]), .zhHans)
        XCTAssertEqual(L10n.resolvedLanguage(for: .en, preferredLanguages: ["zh-Hans-CN"]), .en)
        XCTAssertEqual(L10n.resolvedLanguage(for: .system, preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(L10n.resolvedLanguage(for: .system, preferredLanguages: ["zh-Hant-TW"]), .zhHans)
        XCTAssertEqual(L10n.resolvedLanguage(for: .system, preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(L10n.resolvedLanguage(for: .system, preferredLanguages: ["ja-JP"]), .en)

        XCTAssertNil(AppLanguage.system.localeIdentifier)
        XCTAssertEqual(AppLanguage.zhHans.localeIdentifier, "zh-Hans")
        XCTAssertEqual(AppLanguage.en.localeIdentifier, "en")

        XCTAssertEqual(AppLanguage.system.displayName(for: .zhHans), "跟随系统")
        XCTAssertEqual(AppLanguage.system.displayName(for: .en), "Follow System")
        XCTAssertEqual(AppLanguage.zhHans.displayName(for: .en), "简体中文")
        XCTAssertEqual(AppLanguage.en.displayName(for: .zhHans), "English")
    }
}
