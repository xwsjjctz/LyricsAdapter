// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings section for the native player. Installing and enabling never execute a plugin.
public struct PluginSettingsView: View {
    private static let qrPollInterval: Duration = .seconds(2)

    private let service = PluginService.shared
    private let catalog = OfficialPluginCatalog.shared
    private let explicitLanguage: AppLanguage?
    @State private var installed: [PluginInfo] = []
    @State private var catalogEntries: [OfficialPluginEntry] = []
    @State private var catalogQuery = ""
    @State private var catalogLoading = false
    @State private var catalogError: String?
    @State private var installingID: String?
    @State private var busy = false
    @State private var message: String?

    // Music source login (QR + Cookie) state
    @State private var editingLoginFor: String?
    @State private var cookieDraft = ""
    @State private var cookieStatus: String?
    @State private var cookieStatusIsError = false
    @State private var cookieSaving = false
    @State private var qrState: String = "idle"
    @State private var qrImage: NSImage?
    @State private var qrMessage: String?
    @State private var qrSessionKey: String?
    @State private var qrSessionID: UUID?
    @State private var qrPollTask: Task<Void, Never>?

    // Platform plugin dynamic configuration state
    @State private var editingConfigFor: String?
    @State private var configValues: [String: String] = [:]
    @State private var configSecretDrafts: [String: String] = [:]
    @State private var configSavedSecrets: Set<String> = []
    @State private var configClearedSecrets: Set<String> = []
    @State private var configStatus: String?
    @State private var configStatusIsError = false
    @State private var configSaving = false

    public init() {
        self.explicitLanguage = nil
    }

    init(language: AppLanguage) {
        self.explicitLanguage = language
    }

    private var activeLanguage: AppLanguage {
        L10n.resolvedLanguage(for: explicitLanguage)
    }

    private func tr(_ key: String, zh: String, en: String) -> String {
        let localized = L10n.string(key, language: explicitLanguage)
        if localized != key { return localized }
        return activeLanguage == .en ? en : zh
    }

    private var filteredCatalogEntries: [OfficialPluginEntry] {
        let base = catalogEntries.isEmpty ? OfficialPluginCatalog.builtInEntries : catalogEntries
        return base.filter { $0.matches(catalogQuery) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            installedSection
            catalogSection
        }
        .disabled(busy)
        .task {
            async let loadInstalled: Void = refresh()
            async let loadCatalog: Void = refreshCatalog()
            _ = await (loadInstalled, loadCatalog)
        }
        .onDisappear {
            stopQRPolling()
        }
    }

    private var catalogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(tr("plugins.catalog.title", zh: "官方插件源", en: "Official Plugin Catalog"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if catalogLoading {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button {
                    Task { await refreshCatalog() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(catalogLoading)
                .accessibilityLabel(tr("plugins.catalog.refresh", zh: "刷新官方插件源", en: "Refresh Official Plugin Catalog"))
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(
                    tr("plugins.catalog.searchPlaceholder", zh: "搜索官方插件", en: "Search official plugins"),
                    text: $catalogQuery
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                if !catalogQuery.isEmpty {
                    Button {
                        catalogQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("plugins.catalog.clearSearch", zh: "清空搜索", en: "Clear Search"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            if let catalogError {
                HStack(spacing: 8) {
                    Text(catalogError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button(tr("plugins.catalog.retry", zh: "重试", en: "Retry")) {
                        Task { await refreshCatalog() }
                    }
                    .controlSize(.small)
                    .disabled(catalogLoading)
                }
            }
            let entries = filteredCatalogEntries
            if entries.isEmpty && !catalogLoading {
                Text(tr("plugins.catalog.emptySearch", zh: "未找到匹配的官方插件。", en: "No matching official plugins found."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                SettingsCard {
                    ForEach(entries) { entry in
                        catalogRow(entry)
                    }
                }
            }
        }
    }

    private func catalogRow(_ entry: OfficialPluginEntry) -> some View {
        let installedPlugin = installed.first { $0.id == entry.id }
        let updateAvailable = installedPlugin.map { isUpdateAvailable(for: entry, installed: $0) } ?? false
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.name).lineLimit(1)
                    if let version = entry.version {
                        Text(verbatim: "v\(version)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(tr("plugins.catalog.unreleased", zh: "尚未发布", en: "Unreleased"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                    Text(kindLabel(entry.kind))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                if let description = entry.description {
                    Text(verbatim: description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if installingID == entry.id {
                ProgressView().controlSize(.small)
            } else if installedPlugin != nil && updateAvailable {
                Button(tr("plugins.catalog.update", zh: "更新", en: "Update")) {
                    installFromCatalog(entry)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            } else if installedPlugin != nil {
                Text(tr("plugins.catalog.installed", zh: "已安装", en: "Installed"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            } else if entry.isAvailable {
                Button(tr("plugins.catalog.install", zh: "安装", en: "Install")) {
                    installFromCatalog(entry)
                }
                .controlSize(.small)
            } else {
                Text(tr("plugins.catalog.unreleased", zh: "尚未发布", en: "Unreleased"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(tr("plugins.installed.title", zh: "已安装插件", en: "Installed Plugins"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                #if DEBUG
                if installed.contains(where: \.canLoadPlaylists) {
                    Button(tr("plugins.installed.loadPlaylists", zh: "加载在线歌单", en: "Load playlists")) {
                        NotificationCenter.default.post(name: PluginService.playlistsChanged, object: service)
                    }
                    .controlSize(.small)
                }
                #endif
                Button(tr("plugins.installed.installLocal", zh: "安装本地插件", en: "Install Local Plugin"), action: choosePackage)
                    .controlSize(.small)
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled)
            } else if installed.isEmpty && !busy {
                Text(tr(
                    "plugins.installed.empty",
                    zh: "暂无已安装插件。内置 JavaScriptCore 引擎，无需额外安装 Node.js 即可运行 .laplugin 音乐源插件。",
                    en: "No plugins installed. The built-in JavaScriptCore engine runs .laplugin music source plugins without Node.js."
                ))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(installed) { plugin in
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        installedHeaderRow(plugin)
                        if editingLoginFor == plugin.id && plugin.isMusicSource && plugin.enabled {
                            Divider()
                            loginPanel(plugin)
                        }
                        if editingConfigFor == plugin.id && !plugin.configurationFields.isEmpty && plugin.enabled {
                            Divider()
                            configurationPanel(plugin)
                        }
                    }
                }
            }
        }
    }

    private func installedHeaderRow(_ plugin: PluginInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(plugin.name) · \(plugin.version)").lineLimit(2)
                if let reason = plugin.unavailableReason {
                    Text(reason).font(.system(size: 11)).foregroundStyle(.secondary)
                } else if !plugin.enabled {
                    Text(tr("plugins.installed.disabled", zh: "已禁用", en: "Disabled"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if plugin.isMusicSource && plugin.hasCookie {
                    Text(tr("plugins.installed.cookieConfigured", zh: "已配置登录 Cookie（钥匙串）", en: "Login cookie configured (Keychain)"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if plugin.requiresCookie {
                    Text(tr("plugins.installed.cookieRequired", zh: "需要配置登录 Cookie", en: "Login cookie required"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if plugin.isPlatform && !plugin.configurationFields.isEmpty {
                    Text(tr("plugins.installed.configurable", zh: "支持参数配置", en: "Configurable"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if plugin.isMusicSource && plugin.enabled {
                Button(editingLoginFor == plugin.id
                       ? tr("plugins.installed.hideLogin", zh: "收起", en: "Hide")
                       : tr("plugins.installed.loginButton", zh: "登录 / Cookie", en: "Sign In / Cookie")) {
                    toggleLoginPanel(for: plugin)
                }.controlSize(.small)
            }
            if !plugin.configurationFields.isEmpty && plugin.enabled {
                Button(editingConfigFor == plugin.id
                       ? tr("plugins.installed.hideConfig", zh: "收起", en: "Hide")
                       : tr("plugins.installed.configButton", zh: "配置", en: "Configure")) {
                    toggleConfigPanel(for: plugin)
                }.controlSize(.small)
            }
            Button(tr("plugins.installed.uninstall", zh: "卸载", en: "Uninstall"), role: .destructive) {
                if Self.confirm(
                    tr("plugins.installed.uninstallTitle", zh: "卸载插件？", en: "Uninstall plugin?"),
                    detail: "\(plugin.name)（\(plugin.id)）",
                    cancel: tr("common.cancel", zh: "取消", en: "Cancel"),
                    action: tr("plugins.installed.uninstall", zh: "卸载", en: "Uninstall")
                ) {
                    if editingLoginFor == plugin.id { closeLoginPanel() }
                    if editingConfigFor == plugin.id { closeConfigPanel() }
                    perform { try await service.uninstall(plugin.id) }
                }
            }.controlSize(.small)
            Toggle(
                activeLanguage == .en ? "Enable \(plugin.name)" : "启用 \(plugin.name)",
                isOn: Binding(get: { plugin.enabled }, set: { enabled in
                    if !enabled {
                        if editingLoginFor == plugin.id { closeLoginPanel() }
                        if editingConfigFor == plugin.id { closeConfigPanel() }
                    }
                    perform { try await service.setEnabled(enabled, for: plugin.id) }
                })
            )
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(!plugin.enabled && plugin.unavailableReason != nil)
        }
    }

    // MARK: - Music source login (QR + Cookie)

    private func toggleLoginPanel(for plugin: PluginInfo) {
        if editingLoginFor == plugin.id {
            closeLoginPanel()
            return
        }
        stopQRPolling()
        editingLoginFor = plugin.id
        cookieDraft = ""
        cookieStatus = nil
        cookieStatusIsError = false
        qrState = "idle"
        qrImage = nil
        qrMessage = nil
        qrSessionKey = nil
        if plugin.supportsQRLogin && !plugin.hasCookie {
            startQRLogin(for: plugin)
        }
    }

    private func closeLoginPanel() {
        stopQRPolling()
        editingLoginFor = nil
        cookieDraft = ""
        cookieStatus = nil
        cookieStatusIsError = false
        qrState = "idle"
        qrImage = nil
        qrMessage = nil
        qrSessionKey = nil
    }

    private func stopQRPolling() {
        qrPollTask?.cancel()
        qrPollTask = nil
        qrSessionID = nil
        qrSessionKey = nil
    }

    private var isQRScanning: Bool {
        qrState == "loading" || qrState == "waiting" || qrState == "confirming"
    }

    private func qrSignedIn(for plugin: PluginInfo) -> Bool {
        plugin.hasCookie && !isQRScanning
    }

    private func qrStatusText(for plugin: PluginInfo) -> String {
        if qrSignedIn(for: plugin) {
            return tr("plugins.qr.loggedIn", zh: "已登录", en: "Signed in")
        }
        switch qrState {
        case "loading":
            return tr("plugins.qr.loading", zh: "正在获取二维码…", en: "Loading QR code…")
        case "confirming":
            return qrMessage ?? tr("plugins.qr.confirming", zh: "请在手机上确认登录", en: "Confirm sign-in on your phone")
        case "waiting":
            return qrMessage ?? tr("plugins.qr.waiting", zh: "请使用手机 App 扫码登录", en: "Scan the QR code with the mobile app")
        case "expired":
            return qrMessage ?? tr("plugins.qr.expired", zh: "二维码已过期，请刷新重试", en: "QR code expired, refresh to try again")
        case "error":
            return qrMessage ?? tr("plugins.qr.error", zh: "扫码登录出错，请重试", en: "QR sign-in failed, please retry")
        default:
            return tr("plugins.qr.idle", zh: "点击扫码登录", en: "Click to sign in with QR code")
        }
    }

    @ViewBuilder
    private func loginPanel(_ plugin: PluginInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if plugin.supportsQRLogin {
                let signedIn = qrSignedIn(for: plugin)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tr("plugins.qr.title", zh: "扫码登录", en: "QR Code Sign In"))
                                .font(.system(size: 12, weight: .medium))
                            HStack(spacing: 5) {
                                if signedIn {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.green)
                                } else if qrState == "loading" {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(qrStatusText(for: plugin))
                                    .font(.system(size: 11))
                                    .foregroundStyle(qrState == "confirming" ? Color.accentColor : Color.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if signedIn {
                            Button(tr("plugins.qr.logout", zh: "退出登录", en: "Sign Out")) {
                                logoutQR(for: plugin)
                            }
                            .controlSize(.small)
                            Button(tr("plugins.qr.reLogin", zh: "重新扫码", en: "Rescan QR")) {
                                startQRLogin(for: plugin)
                            }
                            .controlSize(.small)
                        } else if qrState != "loading" {
                            Button(qrImage == nil
                                   ? tr("plugins.qr.start", zh: "扫码登录", en: "QR Sign In")
                                   : tr("plugins.qr.refresh", zh: "刷新二维码", en: "Refresh QR")) {
                                startQRLogin(for: plugin)
                            }
                            .controlSize(.small)
                        }
                    }
                    if !signedIn, let qrImage {
                        HStack {
                            Spacer()
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 120, height: 120)
                                .padding(6)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel(tr("plugins.qr.title", zh: "扫码登录二维码", en: "Sign-in QR code"))
                            Spacer()
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(plugin.id == "netease"
                     ? tr("plugins.installed.neteaseCookieLabel", zh: "Cookie（可选，用于登录态）", en: "Cookie (optional, for signed-in access)")
                     : tr("plugins.installed.cookieLabel", zh: "Cookie", en: "Cookie"))
                    .font(.system(size: 12, weight: .medium))
                if !plugin.supportsQRLogin {
                    Text(plugin.requiresCookie
                         ? tr("plugins.installed.cookieLoginHint", zh: "粘贴登录 Cookie 并验证后保存于本机钥匙串。", en: "Paste a login cookie to verify and store in local Keychain.")
                         : tr("plugins.installed.cookieOptionalHint", zh: "如需登录态，可粘贴 Cookie 并验证后保存于本机钥匙串。", en: "Optionally paste a cookie to verify and store in local Keychain."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                SecureField(
                    tr("plugins.installed.cookiePlaceholder", zh: "粘贴 Cookie（保存于本机钥匙串）", en: "Paste cookie (stored in local Keychain)"),
                    text: $cookieDraft
                )
                .textFieldStyle(.roundedBorder)
                .disabled(cookieSaving)
                HStack(spacing: 8) {
                    Button(cookieSaving
                           ? tr("plugins.installed.saving", zh: "保存中…", en: "Saving…")
                           : tr("plugins.installed.verifyAndSave", zh: "验证并保存", en: "Verify & Save")) {
                        saveCookie(for: plugin)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(cookieSaving || cookieDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if plugin.hasCookie {
                        Button(tr("plugins.installed.clearCookie", zh: "清除 Cookie", en: "Clear Cookie"), role: .destructive) {
                            clearCookie(for: plugin)
                        }
                        .controlSize(.small)
                        .disabled(cookieSaving)
                    }
                }
                if let cookieStatus {
                    Text(cookieStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(cookieStatusIsError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func startQRLogin(for plugin: PluginInfo) {
        stopQRPolling()
        let sessionID = UUID()
        qrSessionID = sessionID
        qrState = "loading"
        qrImage = nil
        qrMessage = nil
        let pluginID = plugin.id

        qrPollTask = Task { @MainActor in
            do {
                let started = try await service.startQRLogin(pluginID: pluginID)
                guard !Task.isCancelled, qrSessionID == sessionID, editingLoginFor == pluginID else { return }
                qrSessionKey = started.sessionKey
                qrImage = Self.decodeDataURLImage(started.qrcodeDataURL)
                qrState = "waiting"
                qrMessage = tr("plugins.qr.waiting", zh: "请使用手机 App 扫码登录", en: "Scan the QR code with the mobile app")

                while !Task.isCancelled && qrSessionID == sessionID && editingLoginFor == pluginID {
                    try await Task.sleep(for: Self.qrPollInterval)
                    guard !Task.isCancelled, qrSessionID == sessionID, editingLoginFor == pluginID else { break }
                    do {
                        let poll = try await service.pollQRLogin(pluginID: pluginID, sessionKey: started.sessionKey)
                        guard !Task.isCancelled, qrSessionID == sessionID, editingLoginFor == pluginID else { break }
                        qrState = poll.status
                        switch poll.status {
                        case "confirming":
                            qrMessage = tr("plugins.qr.confirming", zh: "请在手机上确认登录", en: "Confirm sign-in on your phone")
                        case "waiting":
                            qrMessage = poll.message ?? tr("plugins.qr.waiting", zh: "请使用手机 App 扫码登录", en: "Scan the QR code with the mobile app")
                        case "done":
                            qrImage = nil
                            qrSessionKey = nil
                            qrSessionID = nil
                            qrMessage = tr("plugins.qr.loggedIn", zh: "已登录", en: "Signed in")
                            cookieStatus = tr("plugins.qr.loggedIn", zh: "已登录", en: "Signed in")
                            cookieStatusIsError = false
                            await refresh()
                            return
                        case "expired":
                            qrImage = nil
                            qrSessionKey = nil
                            qrSessionID = nil
                            qrMessage = poll.message ?? tr("plugins.qr.expired", zh: "二维码已过期，请刷新重试", en: "QR code expired, refresh to try again")
                            return
                        default:
                            // Soft error: display message and keep polling.
                            qrMessage = poll.message ?? tr("plugins.qr.error", zh: "扫码登录出错，请重试", en: "QR sign-in failed, please retry")
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled, qrSessionID == sessionID, editingLoginFor == pluginID else { return }
                        qrState = "error"
                        qrMessage = error.localizedDescription
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, qrSessionID == sessionID, editingLoginFor == pluginID else { return }
                qrState = "error"
                qrImage = nil
                qrSessionKey = nil
                qrSessionID = nil
                qrMessage = error.localizedDescription
            }
        }
    }

    private func logoutQR(for plugin: PluginInfo) {
        let pluginID = plugin.id
        stopQRPolling()
        cookieStatus = nil
        cookieStatusIsError = false
        Task { @MainActor in
            await service.saveCookie(pluginID: pluginID, cookie: "")
            await refresh()
            if editingLoginFor == pluginID, let updated = installed.first(where: { $0.id == pluginID }) {
                startQRLogin(for: updated)
            }
        }
    }

    private func saveCookie(for plugin: PluginInfo) {
        let id = plugin.id
        let value = cookieDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        cookieSaving = true
        cookieStatus = nil
        cookieStatusIsError = false
        Task { @MainActor in
            defer { cookieSaving = false }
            do {
                let result = try await service.validateCookie(pluginID: id, cookie: value)
                guard result.valid else {
                    cookieStatus = result.message ?? tr("plugins.installed.cookieInvalid", zh: "Cookie 验证未通过", en: "Cookie validation failed")
                    cookieStatusIsError = true
                    return
                }
                await service.saveCookie(pluginID: id, cookie: value)
                stopQRPolling()
                qrState = "idle"
                qrImage = nil
                qrMessage = nil
                cookieDraft = ""
                cookieStatus = result.message ?? tr("plugins.installed.cookieSaved", zh: "Cookie 已验证并保存", en: "Cookie verified and saved")
                cookieStatusIsError = false
                await refresh()
            } catch {
                cookieStatus = error.localizedDescription
                cookieStatusIsError = true
            }
        }
    }

    private func clearCookie(for plugin: PluginInfo) {
        let id = plugin.id
        cookieSaving = true
        cookieStatus = nil
        cookieStatusIsError = false
        Task { @MainActor in
            defer { cookieSaving = false }
            await service.saveCookie(pluginID: id, cookie: "")
            cookieDraft = ""
            cookieStatus = tr("plugins.installed.cookieCleared", zh: "已清除 Cookie", en: "Cookie cleared")
            cookieStatusIsError = false
            await refresh()
        }
    }

    private static func decodeDataURLImage(_ dataURL: String) -> NSImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let header = dataURL[..<comma].lowercased()
        guard header.hasPrefix("data:image/"), header.contains(";base64") else { return nil }
        let payload = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }

    // MARK: - Platform plugin configuration

    private func toggleConfigPanel(for plugin: PluginInfo) {
        if editingConfigFor == plugin.id {
            closeConfigPanel()
            return
        }
        editingConfigFor = plugin.id
        configValues = [:]
        configSecretDrafts = [:]
        configSavedSecrets = []
        configClearedSecrets = []
        configStatus = nil
        configStatusIsError = false
        let pluginID = plugin.id
        let fields = plugin.configurationFields
        Task { @MainActor in
            let values = await service.configurationValues(pluginID: pluginID)
            var savedSecrets: Set<String> = []
            for field in fields where field.format == "secret" {
                if await service.hasSecretConfiguration(pluginID: pluginID, key: field.key) {
                    savedSecrets.insert(field.key)
                }
            }
            guard editingConfigFor == pluginID else { return }
            configValues = values
            configSavedSecrets = savedSecrets
        }
    }

    private func closeConfigPanel() {
        editingConfigFor = nil
        configValues = [:]
        configSecretDrafts = [:]
        configSavedSecrets = []
        configClearedSecrets = []
        configStatus = nil
        configStatusIsError = false
    }

    @ViewBuilder
    private func configurationPanel(_ plugin: PluginInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(plugin.configurationFields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    if field.type == "boolean" && field.format != "secret" {
                        Toggle(isOn: Binding(
                            get: { (configValues[field.key] ?? (field.defaultBool == true ? "true" : "false")) == "true" },
                            set: { configValues[field.key] = $0 ? "true" : "false" }
                        )) {
                            Text(verbatim: field.title)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .toggleStyle(.switch).controlSize(.small)
                        .disabled(configSaving)
                    } else {
                        HStack(spacing: 6) {
                            Text(verbatim: field.title)
                                .font(.system(size: 12, weight: .medium))
                            if field.format == "secret", configSavedSecrets.contains(field.key), !configClearedSecrets.contains(field.key) {
                                Text(tr("plugins.config.secretSavedBadge", zh: "已保存", en: "Saved"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                Spacer(minLength: 0)
                                Button(tr("plugins.config.clearSecret", zh: "清除", en: "Clear"), role: .destructive) {
                                    configSecretDrafts[field.key] = ""
                                    configClearedSecrets.insert(field.key)
                                }
                                .controlSize(.mini)
                                .disabled(configSaving)
                            }
                        }
                        configControl(for: field)
                    }
                    if let description = field.description, !description.isEmpty {
                        Text(verbatim: description)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 8) {
                Button(configSaving
                       ? tr("plugins.installed.saving", zh: "保存中…", en: "Saving…")
                       : tr("plugins.config.save", zh: "保存配置", en: "Save Configuration")) {
                    saveConfiguration(for: plugin)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(configSaving)
                if let configStatus {
                    Text(configStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(configStatusIsError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func configControl(for field: PluginConfigField) -> some View {
        if field.format == "secret" {
            let isSaved = configSavedSecrets.contains(field.key) && !configClearedSecrets.contains(field.key)
            SecureField(
                isSaved
                    ? tr("plugins.config.secretKeepPlaceholder", zh: "已保存在钥匙串中（留空保持不变）", en: "Saved in Keychain (leave blank to keep)")
                    : tr("plugins.config.secretPlaceholder", zh: "输入密钥（保存于本机钥匙串）", en: "Enter secret (stored in local Keychain)"),
                text: Binding(
                    get: { configSecretDrafts[field.key] ?? "" },
                    set: {
                        configSecretDrafts[field.key] = $0
                        if !$0.isEmpty { configClearedSecrets.remove(field.key) }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .disabled(configSaving)
        } else if let options = field.enumStrings, !options.isEmpty {
            Picker(field.title, selection: Binding(
                get: { configValues[field.key] ?? field.defaultString ?? options[0] },
                set: { configValues[field.key] = $0 }
            )) {
                ForEach(options, id: \.self) { option in
                    Text(verbatim: option).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .disabled(configSaving)
        } else if let options = field.enumNumbers, !options.isEmpty {
            let formattedOptions = options.map(Self.formatConfigNumber)
            let defaultText = field.defaultNumber.map(Self.formatConfigNumber) ?? formattedOptions[0]
            Picker(field.title, selection: Binding(
                get: { configValues[field.key] ?? defaultText },
                set: { configValues[field.key] = $0 }
            )) {
                ForEach(formattedOptions, id: \.self) { option in
                    Text(verbatim: option).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .disabled(configSaving)
        } else {
            let fallback: String = {
                if field.type == "number", let num = field.defaultNumber {
                    return Self.formatConfigNumber(num)
                }
                return field.defaultString ?? ""
            }()
            TextField(
                field.format == "endpoint" ? "https://api.example.com/v1" : field.title,
                text: Binding(
                    get: { configValues[field.key] ?? fallback },
                    set: { configValues[field.key] = $0 }
                )
            )
            .textFieldStyle(.roundedBorder)
            .disabled(configSaving)
        }
    }

    private func saveConfiguration(for plugin: PluginInfo) {
        let pluginID = plugin.id
        var plainValues: [String: String] = [:]
        var secretUpdates: [String: String] = [:]
        for field in plugin.configurationFields {
            if field.format == "secret" {
                if let draft = configSecretDrafts[field.key]?.trimmingCharacters(in: .whitespacesAndNewlines), !draft.isEmpty {
                    secretUpdates[field.key] = draft
                } else if configClearedSecrets.contains(field.key) {
                    secretUpdates[field.key] = ""
                }
            } else if let value = configValues[field.key] {
                plainValues[field.key] = value
            }
        }
        configSaving = true
        configStatus = nil
        configStatusIsError = false
        Task { @MainActor in
            defer { configSaving = false }
            do {
                try await service.saveConfiguration(pluginID: pluginID, values: plainValues, secrets: secretUpdates)
                var savedSecrets: Set<String> = []
                for field in plugin.configurationFields where field.format == "secret" {
                    if await service.hasSecretConfiguration(pluginID: pluginID, key: field.key) {
                        savedSecrets.insert(field.key)
                    }
                }
                configSecretDrafts = [:]
                configClearedSecrets = []
                configSavedSecrets = savedSecrets
                configStatus = tr("plugins.config.saved", zh: "配置已保存", en: "Configuration saved")
                configStatusIsError = false
            } catch {
                configStatus = error.localizedDescription
                configStatusIsError = true
            }
        }
    }

    private static func formatConfigNumber(_ value: Double) -> String {
        if value.isFinite, value.truncatingRemainder(dividingBy: 1) == 0, abs(value) <= 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        return String(value)
    }

    // MARK: - Catalog & installation helpers

    private func kindLabel(_ kind: OfficialPluginKind) -> String {
        switch kind {
        case .musicSource:
            return tr("plugins.kind.musicSource", zh: "音乐源", en: "Music Source")
        case .lyricsTranslation:
            return tr("plugins.kind.lyricsTranslation", zh: "歌词翻译", en: "Lyrics Translation")
        }
    }

    private func isUpdateAvailable(for entry: OfficialPluginEntry, installed plugin: PluginInfo) -> Bool {
        guard entry.isAvailable,
              let remoteVersion = entry.version,
              let remote = NativeUpdateVersion(remoteVersion),
              let local = NativeUpdateVersion(plugin.version) else {
            return false
        }
        return remote > local
    }

    private func installFromCatalog(_ entry: OfficialPluginEntry) {
        guard entry.isAvailable else { return }
        installingID = entry.id
        message = nil
        perform {
            defer { installingID = nil }
            let tempURL = try await catalog.downloadPackage(entry)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try await service.install(from: tempURL) { preview in
                confirmInstall(preview, verifiedCatalogSHA256: entry.sha256)
            }
        }
    }

    private func choosePackage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "laplugin") ?? .data]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.prompt = tr("plugins.installed.choosePrompt", zh: "选择插件", en: "Choose Plugin")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        perform {
            try await service.install(from: url) { preview in
                confirmInstall(preview, verifiedCatalogSHA256: nil)
            }
        }
    }

    private func confirmInstall(_ preview: PluginPreview, verifiedCatalogSHA256: String?) -> Bool {
        let manifest = preview.manifest
        let english = activeLanguage == .en
        let replaceNote = preview.replacing
            ? (english ? "This will replace the installed plugin with the same ID. " : "将替换同 ID 的已安装插件。")
            : ""
        let startNote = english ? "Plugins start disabled after installation." : "安装后默认停用。"
        let blockedNote = manifest.blocked.map { $0.localizedDescription + "\n" } ?? ""
        let runtimeNote = english
            ? "Plugins run in the built-in JavaScriptCore engine and can make HTTPS requests and access isolated plugin settings and Keychain secrets. Only install plugins from trusted sources."
            : "插件在内置 JavaScriptCore 引擎中运行，可发起 HTTPS 网络请求并存取本插件独立配置与钥匙串密钥。请只安装可信来源的插件。"
        let digestHeader = verifiedCatalogSHA256 != nil
            ? (english ? "File SHA-256 (verified against official catalog):" : "文件 SHA-256（已通过官方目录校验）：")
            : (english ? "File SHA-256 (for verification only; does not prove authorship):" : "文件 SHA-256（仅供核对，不能证明作者身份）：")
        let detail = """
        \(manifest.name)（\(manifest.id)） \(manifest.version)
        \(replaceNote)\(startNote)
        \(blockedNote)
        \(runtimeNote)

        \(digestHeader)
        \(preview.packageDigest)
        """
        return Self.confirm(
            tr("plugins.install.confirmTitle", zh: "信任并安装此插件？", en: "Trust and install this plugin?"),
            detail: detail,
            cancel: tr("common.cancel", zh: "取消", en: "Cancel"),
            action: tr("plugins.install.confirmAction", zh: "信任并安装", en: "Trust & Install")
        )
    }

    // As in pluginTrustDialog.ts, pressing Return must not grant trust.
    private static func confirm(_ title: String, detail: String, cancel: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: cancel)
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
            await refresh()
        }
    }

    private func refresh() async {
        do { installed = try await service.list() }
        catch { installed = []; message = error.localizedDescription }
    }

    private func refreshCatalog() async {
        catalogLoading = true
        catalogError = nil
        defer { catalogLoading = false }
        do {
            catalogEntries = try await catalog.list()
        } catch {
            catalogError = error.localizedDescription
        }
    }
}
