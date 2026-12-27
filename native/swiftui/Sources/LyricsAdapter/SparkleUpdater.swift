// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation
import SwiftUI
#if canImport(Combine) && canImport(Sparkle)
import Combine
import Sparkle
#endif

/// Validated Sparkle 2 configuration read from an app bundle's `Info.plist`.
///
/// Sparkle is only started when the app is running from a `.app` bundle with a
/// valid HTTPS `SUFeedURL` and a valid, non-zero 32-byte base64 Ed25519
/// `SUPublicEDKey`. Unpackaged runs (`xcrun swift run`) and unconfigured local
/// ad-hoc builds stay in fallback mode and never trigger Sparkle error alerts.
struct SparkleConfiguration: Equatable, Sendable {
    static let feedURLKey = "SUFeedURL"
    static let publicEDKeyKey = "SUPublicEDKey"
    static let enableAutomaticChecksKey = "SUEnableAutomaticChecks"

    let isAppBundle: Bool
    let feedURL: URL?
    let publicEDKey: String?
    let hasValidPublicEDKey: Bool
    let automaticChecksDefault: Bool

    var isReady: Bool {
        isAppBundle && feedURL != nil && hasValidPublicEDKey
    }

    init(bundle: Bundle = .main) {
        self.init(bundleURL: bundle.bundleURL, infoDictionary: bundle.infoDictionary)
    }

    init(bundleURL: URL, infoDictionary: [String: Any]?) {
        isAppBundle = bundleURL.pathExtension == "app"

        if let rawFeed = (infoDictionary?[Self.feedURLKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawFeed.isEmpty,
           let components = URLComponents(string: rawFeed),
           components.scheme?.lowercased() == "https",
           let host = components.host,
           !host.isEmpty,
           let url = components.url {
            feedURL = url
        } else {
            feedURL = nil
        }

        if let rawKey = (infoDictionary?[Self.publicEDKeyKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawKey.isEmpty {
            publicEDKey = rawKey
            if let decoded = Data(base64Encoded: rawKey),
               decoded.count == 32,
               decoded.contains(where: { $0 != 0 }) {
                hasValidPublicEDKey = true
            } else {
                hasValidPublicEDKey = false
            }
        } else {
            publicEDKey = nil
            hasValidPublicEDKey = false
        }

        if let flag = infoDictionary?[Self.enableAutomaticChecksKey] as? Bool {
            automaticChecksDefault = flag
        } else if let number = infoDictionary?[Self.enableAutomaticChecksKey] as? NSNumber {
            automaticChecksDefault = number.boolValue
        } else {
            automaticChecksDefault = true
        }
    }

    /// Both update paths follow previews for 0.x and SemVer prereleases.
    static func allowsPrerelease(for version: String) -> Bool {
        version.hasPrefix("0.") || NativeUpdateVersion(version)?.isPrerelease == true
    }
}

@MainActor
@Observable
final class AppUpdater {
    enum UpdatePhase: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, url: URL?)
        case error(String)
    }

    typealias ReleaseLoader = (URLRequest) async throws -> (Data, URLResponse)

    private static let automaticChecksDefaultsKey = "appUpdater.automaticallyChecksForUpdates"
    private static let automaticDownloadsDefaultsKey = "appUpdater.automaticallyDownloadsUpdates"
    private static let fallbackVersion = "0.7.4"

    static let shared = AppUpdater()

    private(set) var phase: UpdatePhase = .idle
    private(set) var usesSparkle: Bool = false
    private(set) var canCheckForUpdates: Bool = false
    let currentVersion: String
    let configuration: SparkleConfiguration

    private var storedAutomaticallyChecksForUpdates: Bool
    private var storedAutomaticallyDownloadsUpdates: Bool

    var automaticallyChecksForUpdates: Bool {
        get { storedAutomaticallyChecksForUpdates }
        set {
            storedAutomaticallyChecksForUpdates = newValue
            defaults.set(newValue, forKey: Self.automaticChecksDefaultsKey)
            #if canImport(Combine) && canImport(Sparkle)
            sparkleController?.updater.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { storedAutomaticallyDownloadsUpdates }
        set {
            storedAutomaticallyDownloadsUpdates = newValue
            defaults.set(newValue, forKey: Self.automaticDownloadsDefaultsKey)
            #if canImport(Combine) && canImport(Sparkle)
            sparkleController?.updater.automaticallyDownloadsUpdates = newValue
            #endif
        }
    }

    private let defaults: UserDefaults
    private let fallbackLoader: ReleaseLoader?
    private var pendingFallbackTask: Task<Void, Never>?

    #if canImport(Combine) && canImport(Sparkle)
    private var sparkleController: SPUStandardUpdaterController?
    private var sparkleDelegate: SparkleUpdaterDelegate?
    private var canCheckCancellable: AnyCancellable?
    #endif

    init(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard,
        fallbackLoader: ReleaseLoader? = nil,
        allowSparkle: Bool = true
    ) {
        self.defaults = defaults
        self.fallbackLoader = fallbackLoader
        self.configuration = SparkleConfiguration(bundle: bundle)

        let rawVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawVersion, NativeUpdateVersion(rawVersion) != nil {
            self.currentVersion = rawVersion
        } else {
            self.currentVersion = Self.fallbackVersion
        }

        if defaults.object(forKey: Self.automaticChecksDefaultsKey) != nil {
            self.storedAutomaticallyChecksForUpdates = defaults.bool(forKey: Self.automaticChecksDefaultsKey)
        } else {
            self.storedAutomaticallyChecksForUpdates = configuration.automaticChecksDefault
        }

        if defaults.object(forKey: Self.automaticDownloadsDefaultsKey) != nil {
            self.storedAutomaticallyDownloadsUpdates = defaults.bool(forKey: Self.automaticDownloadsDefaultsKey)
        } else {
            self.storedAutomaticallyDownloadsUpdates = false
        }

        #if canImport(Combine) && canImport(Sparkle)
        if allowSparkle && configuration.isReady {
            let delegate = SparkleUpdaterDelegate(
                allowPrerelease: SparkleConfiguration.allowsPrerelease(for: currentVersion),
                onEvent: { [weak self] event in
                    self?.handleSparkleEvent(event)
                }
            )
            let controller = SPUStandardUpdaterController(
                startingUpdater: configuration.isReady,
                updaterDelegate: delegate,
                userDriverDelegate: nil
            )
            self.sparkleDelegate = delegate
            self.sparkleController = controller
            self.usesSparkle = true
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.storedAutomaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
            self.storedAutomaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates
            self.canCheckCancellable = controller.updater.publisher(for: \.canCheckForUpdates)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] allowed in
                    self?.canCheckForUpdates = allowed
                }
            return
        }
        #endif

        self.usesSparkle = false
        self.canCheckForUpdates = NativeUpdates(currentVersion: currentVersion) != nil
    }

    func checkForUpdates() {
        #if canImport(Combine) && canImport(Sparkle)
        if usesSparkle {
            guard let controller = sparkleController, controller.updater.canCheckForUpdates else { return }
            phase = .checking
            controller.checkForUpdates(nil)
            return
        }
        #endif

        guard phase != .checking else { return }
        pendingFallbackTask?.cancel()
        pendingFallbackTask = Task { [weak self] in
            guard let self else { return }
            await self.performFallbackCheck()
            self.pendingFallbackTask = nil
        }
    }

    func checkInBackgroundIfNeeded() {
        #if canImport(Combine) && canImport(Sparkle)
        guard usesSparkle, automaticallyChecksForUpdates else { return }
        sparkleController?.updater.checkForUpdatesInBackground()
        #endif
    }

    func performFallbackCheck() async {
        guard let updates = NativeUpdates(currentVersion: currentVersion) else {
            phase = .error("当前版本号无效，无法检查更新。")
            return
        }
        phase = .checking
        do {
            let update: NativeUpdates.Update?
            if let fallbackLoader {
                update = try await updates.check(load: fallbackLoader)
            } else {
                update = try await updates.check()
            }
            guard !Task.isCancelled else { return }
            if let update {
                phase = .available(version: update.version, url: update.releaseURL)
            } else {
                phase = .upToDate
            }
        } catch {
            guard !Task.isCancelled else { return }
            phase = .error("无法获取 GitHub 发布信息，请检查网络或稍后重试。")
        }
    }

    #if canImport(Combine) && canImport(Sparkle)
    fileprivate enum SparkleEvent: Sendable {
        case found(version: String, url: URL?)
        case upToDate
        case canceled
        case failed(String)
        case cycleFinished(errorMessage: String?, isNoUpdate: Bool, isCanceled: Bool)
    }

    private func handleSparkleEvent(_ event: SparkleEvent) {
        switch event {
        case .found(let version, let url):
            phase = .available(version: version, url: url)
        case .upToDate:
            phase = .upToDate
        case .canceled:
            phase = .idle
        case .failed(let message):
            phase = .error(message)
        case .cycleFinished(let errorMessage, let isNoUpdate, let isCanceled):
            guard phase == .checking else { return }
            if isNoUpdate {
                phase = .upToDate
            } else if isCanceled {
                phase = .idle
            } else if let errorMessage {
                phase = .error(errorMessage)
            } else {
                phase = .idle
            }
        }
    }
    #endif
}

#if canImport(Combine) && canImport(Sparkle)
private final class SparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    private let allowPrerelease: Bool
    private let onEvent: @MainActor (AppUpdater.SparkleEvent) -> Void

    init(
        allowPrerelease: Bool,
        onEvent: @escaping @MainActor (AppUpdater.SparkleEvent) -> Void
    ) {
        self.allowPrerelease = allowPrerelease
        self.onEvent = onEvent
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        allowPrerelease ? ["beta", "prerelease"] : []
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        let url = item.infoURL ?? item.fileURL
        let emit = onEvent
        Task { @MainActor in
            emit(.found(version: version, url: url))
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        let emit = onEvent
        Task { @MainActor in
            emit(.upToDate)
        }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError
        let isSparkle = nsError.domain == SUSparkleErrorDomain
        let event: AppUpdater.SparkleEvent
        if isSparkle && nsError.code == Int(SUError.noUpdateError.rawValue) {
            event = .upToDate
        } else if isSparkle && nsError.code == Int(SUError.installationCanceledError.rawValue) {
            event = .canceled
        } else {
            event = .failed(nsError.localizedDescription)
        }
        let emit = onEvent
        Task { @MainActor in
            emit(event)
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        let nsError = error as NSError?
        let isSparkle = nsError?.domain == SUSparkleErrorDomain
        let isNoUpdate = isSparkle && nsError?.code == Int(SUError.noUpdateError.rawValue)
        let isCanceled = isSparkle && nsError?.code == Int(SUError.installationCanceledError.rawValue)
        let message = (isNoUpdate || isCanceled) ? nil : nsError?.localizedDescription
        let emit = onEvent
        Task { @MainActor in
            emit(.cycleFinished(errorMessage: message, isNoUpdate: isNoUpdate, isCanceled: isCanceled))
        }
    }
}
#endif

struct AppUpdaterSettingsSection: View {
    let updater: AppUpdater
    var language: AppLanguage = .system

    @MainActor
    init(updater: AppUpdater? = nil, language: AppLanguage = .system) {
        self.updater = updater ?? .shared
        self.language = language
    }

    var body: some View {
        @Bindable var updater = updater
        SettingsCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("settings.updates", language: language))
                    Text(L10n.format("settings.updates.currentVersion", language: language, updater.currentVersion))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(L10n.string(
                    updater.usesSparkle ? "settings.updates.engine.sparkle" : "settings.updates.engine.github",
                    language: language
                ))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: .capsule)
            }

            if updater.usesSparkle {
                let autoCheckTitle = L10n.string("settings.updates.auto", language: language)
                HStack(spacing: 12) {
                    Text(autoCheckTitle)
                    Spacer(minLength: 0)
                    Toggle(autoCheckTitle, isOn: $updater.automaticallyChecksForUpdates)
                        .labelsHidden()
                        .controlSize(.small)
                        .accessibilityLabel(autoCheckTitle)
                }

                let autoDownloadTitle = L10n.string("settings.updates.autoDownload", language: language)
                HStack(spacing: 12) {
                    Text(autoDownloadTitle)
                    Spacer(minLength: 0)
                    Toggle(autoDownloadTitle, isOn: $updater.automaticallyDownloadsUpdates)
                        .labelsHidden()
                        .controlSize(.small)
                        .disabled(!updater.automaticallyChecksForUpdates)
                        .accessibilityLabel(autoDownloadTitle)
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    statusView
                }
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if updater.phase == .checking {
                    ProgressView().controlSize(.small)
                }
                if !updater.usesSparkle,
                   case .available(_, let url?) = updater.phase {
                    Link(L10n.string("settings.updates.download", language: language), destination: url)
                        .font(.system(size: 12, weight: .medium))
                }
                Button(L10n.string("settings.updates.check", language: language)) {
                    updater.checkForUpdates()
                }
                .controlSize(.small)
                .disabled(!updater.canCheckForUpdates || updater.phase == .checking)
            }
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch updater.phase {
        case .idle:
            Text(L10n.string(
                updater.usesSparkle ? "settings.updates.idle.sparkle" : "settings.updates.idle.manual",
                language: language
            ))
                .font(.system(size: 12))
        case .checking:
            Text(L10n.string("settings.updates.checking", language: language))
                .font(.system(size: 12))
        case .upToDate:
            Text(L10n.string("settings.updates.upToDate", language: language))
                .font(.system(size: 12))
        case .available(let version, _):
            Text(L10n.format("settings.updates.available", language: language, version))
                .font(.system(size: 12))
                .foregroundStyle(.primary)
        case .error(let message):
            Text(L10n.string("settings.updates.failed", language: language))
                .font(.system(size: 12))
            Text(message)
                .font(.system(size: 11))
        }
    }
}
