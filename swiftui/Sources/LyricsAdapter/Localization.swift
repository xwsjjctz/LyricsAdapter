// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var displayName: String {
        displayName(for: L10n.currentLanguageSnapshot())
    }

    func displayName(for activeLanguage: AppLanguage) -> String {
        switch self {
        case .system:
            return L10n.resolvedLanguage(for: activeLanguage) == .en ? "Follow System" : "跟随系统"
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }

    var localeIdentifier: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        }
    }
}

enum L10n {
    private static let languageLock = NSLock()
    private nonisolated(unsafe) static var _currentLanguage: AppLanguage = .system
    private static let bundleLock = NSLock()
    private nonisolated(unsafe) static var cachedLprojBundles: [String: Bundle] = [:]
    private nonisolated(unsafe) static var searchedBundleMisses: Set<String> = []
    private static let resourceBundleName = "LyricsAdapter_LyricsAdapter.bundle"
    private static let missingSentinel = "\u{0000}__LYRICSADAPTER_MISSING__\u{0000}"

    @MainActor private static var menuObserverTokens: [NSObjectProtocol] = []
    @MainActor private static var isLocalizingMenu = false
    @MainActor private static var menuLocalizationScheduled = false

    private final class BundleFinder {}

    @MainActor static var currentLanguage: AppLanguage {
        get { currentLanguageSnapshot() }
        set {
            languageLock.lock()
            _currentLanguage = newValue
            languageLock.unlock()
            startMainMenuLocalizationObserver()
        }
    }

    static func currentLanguageSnapshot() -> AppLanguage {
        languageLock.lock()
        let value = _currentLanguage
        languageLock.unlock()
        return value
    }

    static func resolvedLanguage(
        for language: AppLanguage? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        let requested = language ?? currentLanguageSnapshot()
        switch requested {
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .system:
            let preferred = preferredLanguages.first?.lowercased() ?? ""
            return preferred.hasPrefix("zh") ? .zhHans : .en
        }
    }

    static func string(_ key: String, language: AppLanguage? = nil) -> String {
        let resolved = resolvedLanguage(for: language)
        if let code = resolved.localeIdentifier, let value = lookup(key, localeCode: code) {
            return value
        }
        if resolved != .zhHans, let fallback = lookup(key, localeCode: "zh-Hans") {
            return fallback
        }
        return key
    }

    static func format(_ key: String, language: AppLanguage? = nil, _ args: CVarArg...) -> String {
        let pattern = string(key, language: language)
        let resolved = resolvedLanguage(for: language)
        let locale = resolved.localeIdentifier.map(Locale.init(identifier:)) ?? .current
        return String(format: pattern, locale: locale, arguments: args)
    }

    static func applySystemMenuLocalization(for language: AppLanguage) {
        let defaults = UserDefaults.standard
        if let identifier = language.localeIdentifier {
            defaults.set([identifier], forKey: "AppleLanguages")
        } else {
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }

    @MainActor static func startMainMenuLocalizationObserver() {
        guard menuObserverTokens.isEmpty else { return }
        let center = NotificationCenter.default

        let asyncNames: [Notification.Name] = [
            NSApplication.didFinishLaunchingNotification,
            NSApplication.didBecomeActiveNotification,
            NSMenu.didAddItemNotification
        ]
        for name in asyncNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    scheduleMainMenuLocalization()
                }
            }
            menuObserverTokens.append(token)
        }

        let syncToken = center.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: nil
        ) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    localizeMainMenu(language: currentLanguage)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        localizeMainMenu(language: currentLanguage)
                    }
                }
            }
        }
        menuObserverTokens.append(syncToken)
    }

    @MainActor private static func scheduleMainMenuLocalization() {
        guard !isLocalizingMenu, !menuLocalizationScheduled else { return }
        menuLocalizationScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                menuLocalizationScheduled = false
                localizeMainMenu(language: currentLanguage)
            }
        }
    }

    @MainActor static func localizeMainMenu(language: AppLanguage) {
        startMainMenuLocalizationObserver()
        guard !isLocalizingMenu, let mainMenu = NSApp?.mainMenu else { return }
        isLocalizingMenu = true
        defer { isLocalizingMenu = false }
        let target = resolvedLanguage(for: language)

        for (index, topItem) in mainMenu.items.enumerated() {
            if topItem.isSeparatorItem { continue }
            guard let submenu = topItem.submenu else { continue }

            if index == 0 {
                localizeAppSubmenu(submenu, language: target)
                continue
            }

            if let role = classifyTopLevelMenu(item: topItem, submenu: submenu, index: index) {
                let localizedTitle = string(role.localizationKey, language: target)
                setTitleIfChanged(localizedTitle, on: topItem)
                setTitleIfChanged(localizedTitle, on: submenu)
                localizeStandardSubmenu(submenu, language: target)
            } else {
                localizeStandardSubmenu(submenu, language: target)
            }
        }
        mainMenu.update()
    }

    /// Loads the `.strings` dictionary for the specified language directly, returning `nil` if unavailable.
    static func stringTable(for language: AppLanguage) -> [String: String]? {
        let resolved = resolvedLanguage(for: language)
        guard let code = resolved.localeIdentifier,
              let bundle = lprojBundle(for: code),
              let url = bundle.url(forResource: "Localizable", withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String]
        else {
            return nil
        }
        return table
    }

    /// Resolves the `.lproj` bundle safely for both packaged `.app` bundles and SwiftPM CLI/test runs.
    static func lprojBundle(for localeCode: String) -> Bundle? {
        bundleLock.lock()
        if let cached = cachedLprojBundles[localeCode] {
            bundleLock.unlock()
            return cached
        }
        if searchedBundleMisses.contains(localeCode) {
            bundleLock.unlock()
            return nil
        }
        bundleLock.unlock()

        let found = findLprojBundle(for: localeCode)
        bundleLock.lock()
        if let found {
            cachedLprojBundles[localeCode] = found
        } else {
            searchedBundleMisses.insert(localeCode)
        }
        bundleLock.unlock()
        return found
    }

    private static func lookup(_ key: String, localeCode: String) -> String? {
        guard let bundle = lprojBundle(for: localeCode) else { return nil }
        let value = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
        return value == missingSentinel ? nil : value
    }

    private static func findLprojBundle(for localeCode: String) -> Bundle? {
        let candidateLocaleCodes: [String]
        if localeCode == "zh-Hans" {
            candidateLocaleCodes = ["zh-Hans", "zh-hans", "zh_CN", "zh-CN", "zh"]
        } else {
            candidateLocaleCodes = [localeCode]
        }

        for bundle in candidateResourceBundles() {
            for code in candidateLocaleCodes {
                if let path = bundle.path(forResource: code, ofType: "lproj"),
                   let localized = Bundle(path: path) {
                    return localized
                }
                if let path = bundle.path(forResource: code, ofType: "lproj", inDirectory: "Resources"),
                   let localized = Bundle(path: path) {
                    return localized
                }
            }
        }
        return nil
    }

    private static func candidateResourceBundles() -> [Bundle] {
        var urls: [URL] = []
        var bundles: [Bundle] = []
        var seenPaths = Set<String>()

        func appendBundle(_ bundle: Bundle?) {
            guard let bundle else { return }
            let path = bundle.bundleURL.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { return }
            bundles.append(bundle)
        }

        func appendBundleURL(_ url: URL?) {
            guard let url else { return }
            let standardized = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path) else { return }
            urls.append(standardized)
        }

        let mainBundle = Bundle.main
        let classBundle = Bundle(for: BundleFinder.self)

        // XCTest and the command-line executable can find the runner's own
        // localizations first. SwiftPM knows the target's exact resource path.
        // Build.command copies the tables directly into the packaged app.
        #if SWIFT_PACKAGE
        if mainBundle.bundleURL.pathExtension != "app" {
            appendBundle(.module)
        }
        #endif
        appendBundle(mainBundle)
        appendBundle(classBundle)

        // SwiftPM resource bundle locations for both packaged .app and CLI/test layouts.
        let searchRoots: [URL?] = [
            mainBundle.resourceURL,
            mainBundle.bundleURL,
            mainBundle.executableURL?.deletingLastPathComponent(),
            classBundle.resourceURL,
            classBundle.bundleURL.deletingLastPathComponent(),
            CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.deletingLastPathComponent() }
        ]
        for root in searchRoots {
            appendBundleURL(root?.appendingPathComponent(resourceBundleName))
        }

        for loaded in Bundle.allBundles {
            appendBundle(loaded)
            appendBundleURL(loaded.resourceURL?.appendingPathComponent(resourceBundleName))
            appendBundleURL(loaded.bundleURL.deletingLastPathComponent().appendingPathComponent(resourceBundleName))
        }

        for url in urls {
            appendBundle(Bundle(url: url))
        }

        return bundles
    }

    // MARK: - AppKit Main Menu Localization

    private enum TopLevelMenuRole {
        case file, edit, view, window, help, playback

        var localizationKey: String {
            switch self {
            case .file: return "menu.file"
            case .edit: return "menu.edit"
            case .view: return "menu.view"
            case .window: return "menu.window"
            case .help: return "menu.help"
            case .playback: return "menu.playback"
            }
        }
    }

    private static let fileTitles: Set<String> = ["File", "文件"]
    private static let editTitles: Set<String> = ["Edit", "编辑"]
    private static let viewTitles: Set<String> = ["View", "显示", "视图"]
    private static let windowTitles: Set<String> = ["Window", "窗口"]
    private static let helpTitles: Set<String> = ["Help", "帮助"]
    private static let playbackTitles: Set<String> = ["Playback", "播放"]

    private static let aboutTitles: Set<String> = ["About LyricsAdapter", "关于 LyricsAdapter", "关于LyricsAdapter"]
    private static let settingsTitles: Set<String> = [
        "Settings…", "Settings...", "Preferences…", "Preferences...",
        "设置…", "设置...", "偏好设置…", "偏好设置..."
    ]
    private static let servicesTitles: Set<String> = ["Services", "服务"]
    private static let hideTitles: Set<String> = ["Hide LyricsAdapter", "隐藏 LyricsAdapter", "隐藏LyricsAdapter"]
    private static let hideOthersTitles: Set<String> = ["Hide Others", "隐藏其他", "隐藏其他应用"]
    private static let showAllTitles: Set<String> = ["Show All", "全部显示", "显示全部"]
    private static let quitTitles: Set<String> = ["Quit LyricsAdapter", "退出 LyricsAdapter", "退出LyricsAdapter"]
    private static let closeTitles: Set<String> = ["Close", "Close Window", "关闭", "关闭窗口"]
    private static let undoTitles: Set<String> = ["Undo", "撤销"]
    private static let redoTitles: Set<String> = ["Redo", "重做"]
    private static let cutTitles: Set<String> = ["Cut", "剪切"]
    private static let copyTitles: Set<String> = ["Copy", "复制"]
    private static let pasteTitles: Set<String> = ["Paste", "粘贴"]
    private static let deleteTitles: Set<String> = ["Delete", "删除"]
    private static let selectAllTitles: Set<String> = ["Select All", "全选"]
    private static let minimizeTitles: Set<String> = ["Minimize", "最小化"]
    private static let zoomTitles: Set<String> = ["Zoom", "缩放"]
    private static let frontTitles: Set<String> = ["Bring All to Front", "前置全部窗口", "全部置于最前"]
    private static let enterFullScreenTitles: Set<String> = ["Enter Full Screen", "进入全屏幕", "进入全屏"]
    private static let exitFullScreenTitles: Set<String> = ["Exit Full Screen", "退出全屏幕", "退出全屏"]
    private static let toggleFullScreenTitles: Set<String> = ["Toggle Full Screen", "切换全屏"]

    @MainActor private static func classifyTopLevelMenu(
        item: NSMenuItem,
        submenu: NSMenu,
        index: Int
    ) -> TopLevelMenuRole? {
        if submenu === NSApp?.helpMenu || helpTitles.contains(item.title) || helpTitles.contains(submenu.title) {
            return .help
        }
        if fileTitles.contains(item.title) || fileTitles.contains(submenu.title) {
            return .file
        }
        if editTitles.contains(item.title) || editTitles.contains(submenu.title) {
            return .edit
        }
        if viewTitles.contains(item.title) || viewTitles.contains(submenu.title) {
            return .view
        }
        if windowTitles.contains(item.title) || windowTitles.contains(submenu.title) {
            return .window
        }
        if playbackTitles.contains(item.title) || playbackTitles.contains(submenu.title) {
            return .playback
        }

        // Fallback to action inspection when system menus use an unexpected locale title.
        let actions = Set(submenu.items.compactMap(\.action))
        if actions.contains(NSSelectorFromString("undo:"))
            || actions.contains(NSSelectorFromString("copy:"))
            || actions.contains(NSSelectorFromString("paste:")) {
            return .edit
        }
        if actions.contains(NSSelectorFromString("performMiniaturize:"))
            || actions.contains(NSSelectorFromString("arrangeInFront:")) {
            return .window
        }
        if actions.contains(NSSelectorFromString("toggleFullScreen:"))
            || actions.contains(NSSelectorFromString("toggleToolbarShown:")) {
            return .view
        }
        if actions.contains(NSSelectorFromString("performClose:"))
            || actions.contains(NSSelectorFromString("openDocument:")) {
            return .file
        }
        // CommandGroup(replacing: .newItem) replaces File menu items, so fall back by standard slot.
        if index == 1 {
            return .file
        }
        return nil
    }

    @MainActor private static func localizeAppSubmenu(_ menu: NSMenu, language: AppLanguage) {
        for item in menu.items where !item.isSeparatorItem {
            let selector = item.action
            if selector == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
                || aboutTitles.contains(item.title) {
                setTitleIfChanged(string("menu.about", language: language), on: item)
            } else if selector == NSSelectorFromString("showSettingsWindow:")
                || selector == NSSelectorFromString("showPreferencesWindow:")
                || settingsTitles.contains(item.title) {
                setTitleIfChanged(string("menu.settings", language: language), on: item)
            } else if item.submenu === NSApp?.servicesMenu || servicesTitles.contains(item.title) {
                let title = string("menu.services", language: language)
                setTitleIfChanged(title, on: item)
                if let submenu = item.submenu {
                    setTitleIfChanged(title, on: submenu)
                }
            } else if selector == #selector(NSApplication.hide(_:))
                || hideTitles.contains(item.title) {
                setTitleIfChanged(string("menu.hide", language: language), on: item)
            } else if selector == #selector(NSApplication.hideOtherApplications(_:))
                || hideOthersTitles.contains(item.title) {
                setTitleIfChanged(string("menu.hideOthers", language: language), on: item)
            } else if selector == #selector(NSApplication.unhideAllApplications(_:))
                || showAllTitles.contains(item.title) {
                setTitleIfChanged(string("menu.showAll", language: language), on: item)
            } else if selector == #selector(NSApplication.terminate(_:))
                || quitTitles.contains(item.title) {
                setTitleIfChanged(string("menu.quit", language: language), on: item)
            }
        }
    }

    @MainActor private static func localizeStandardSubmenu(
        _ menu: NSMenu,
        language: AppLanguage
    ) {
        for item in menu.items where !item.isSeparatorItem {
            if item.representedObject is NSWindow { continue }
            if item.action == #selector(NSWindow.makeKeyAndOrderFront(_:)) { continue }

            let selector = item.action
            if selector == #selector(NSWindow.performClose(_:)) || closeTitles.contains(item.title) {
                setTitleIfChanged(string("menu.close", language: language), on: item)
            } else if selector == NSSelectorFromString("undo:") || undoTitles.contains(item.title) {
                setTitleIfChanged(string("menu.undo", language: language), on: item)
            } else if selector == NSSelectorFromString("redo:") || redoTitles.contains(item.title) {
                setTitleIfChanged(string("menu.redo", language: language), on: item)
            } else if selector == NSSelectorFromString("cut:") || cutTitles.contains(item.title) {
                setTitleIfChanged(string("menu.cut", language: language), on: item)
            } else if selector == NSSelectorFromString("copy:") || copyTitles.contains(item.title) {
                setTitleIfChanged(string("menu.copy", language: language), on: item)
            } else if selector == NSSelectorFromString("paste:") || pasteTitles.contains(item.title) {
                setTitleIfChanged(string("menu.paste", language: language), on: item)
            } else if selector == NSSelectorFromString("delete:") || deleteTitles.contains(item.title) {
                setTitleIfChanged(string("menu.delete", language: language), on: item)
            } else if selector == NSSelectorFromString("selectAll:") || selectAllTitles.contains(item.title) {
                setTitleIfChanged(string("menu.selectAll", language: language), on: item)
            } else if selector == #selector(NSWindow.performMiniaturize(_:)) || minimizeTitles.contains(item.title) {
                setTitleIfChanged(string("menu.minimize", language: language), on: item)
            } else if selector == #selector(NSWindow.performZoom(_:)) || zoomTitles.contains(item.title) {
                setTitleIfChanged(string("menu.zoom", language: language), on: item)
            } else if selector == #selector(NSApplication.arrangeInFront(_:)) || frontTitles.contains(item.title) {
                setTitleIfChanged(string("menu.front", language: language), on: item)
            } else if selector == #selector(NSWindow.toggleFullScreen(_:))
                || enterFullScreenTitles.contains(item.title)
                || exitFullScreenTitles.contains(item.title)
                || toggleFullScreenTitles.contains(item.title) {
                let key: String
                if exitFullScreenTitles.contains(item.title) {
                    key = "menu.exitFullScreen"
                } else if enterFullScreenTitles.contains(item.title) {
                    key = "menu.enterFullScreen"
                } else {
                    key = "menu.fullscreen"
                }
                setTitleIfChanged(string(key, language: language), on: item)
            } else if settingsTitles.contains(item.title) {
                setTitleIfChanged(string("menu.settings", language: language), on: item)
            }

            if let submenu = item.submenu, submenu !== NSApp?.servicesMenu {
                localizeStandardSubmenu(submenu, language: language)
            }
        }
    }

    @MainActor private static func setTitleIfChanged(_ title: String, on item: NSMenuItem) {
        if item.title != title {
            item.title = title
        }
    }

    @MainActor private static func setTitleIfChanged(_ title: String, on menu: NSMenu) {
        if menu.title != title {
            menu.title = title
        }
    }
}
