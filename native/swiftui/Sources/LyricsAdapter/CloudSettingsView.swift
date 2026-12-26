// SPDX-License-Identifier: GPL-3.0-only
// Unified cloud provider settings (123Pan / WebDAV + Google Drive), mirroring
// src/components/settings/{cloudSourceSelection.ts,sections/CloudSection.tsx,sections/GDriveSection.tsx}.
import Observation
import SwiftUI

enum CloudProviderChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case pan123
    case gdrive

    var id: String { rawValue }

    var icon: NSImage {
        let name = self == .pan123 ? "source-123pan" : "source-gdrive"
        return Artwork.bundled(name, ext: "png").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) ?? NSImage()
    }

    @MainActor @ViewBuilder var settingsIcon: some View {
        let image = icon
        let edge: CGFloat = 16
        let content = Image(nsImage: image).resizable().scaledToFit().frame(width: edge, height: edge)
        if image.isTemplate { content }
        else { content.clipShape(RoundedRectangle.artworkIcon(edge: edge)) }
    }

    var symbolName: String {
        switch self {
        case .pan123: return "externaldrive.badge.icloud"
        case .gdrive: return "cloud"
        }
    }

    func displayName(for language: AppLanguage) -> String {
        switch self {
        case .pan123:
            return cloudLocalized("settings.cloud.provider.pan123", zh: "123网盘", en: "123Pan", language: language)
        case .gdrive:
            return cloudLocalized("settings.cloud.provider.gdrive", zh: "Google Drive", en: "Google Drive", language: language)
        }
    }

    func subtitle(for language: AppLanguage) -> String {
        switch self {
        case .pan123:
            return "WebDAV"
        case .gdrive:
            return "OAuth 2.0"
        }
    }
}

@MainActor @Observable
final class CloudSettingsState {
    static let pan123PresetURL = "https://dav.123pan.cn/webdav"

    let webdav = WebDAVSettings()
    var provider: CloudProviderChoice = .pan123

    // Google Drive draft & state
    var clientId = ""
    var clientSecret = ""
    var folderId = ""
    var folderName = ""
    var savedClientId = ""
    var savedFolderId = ""
    var hasStoredSecret = false
    var authorized = false
    var accountEmail = ""
    var folders: [GDriveFolder] = []
    var busy = false
    var scanning = false
    var scannedCount = 0
    var statusMessage = ""
    var errorMessage = ""

    @ObservationIgnored private var didLoadInitial = false
    @ObservationIgnored private var userPickedProvider = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    var gdriveDirty: Bool {
        clientId.trimmingCharacters(in: .whitespacesAndNewlines) != savedClientId.trimmingCharacters(in: .whitespacesAndNewlines)
            || !clientSecret.isEmpty
            || folderId.trimmingCharacters(in: .whitespacesAndNewlines) != savedFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasDraft: Bool { webdav.hasDraft || gdriveDirty }

    var isPan123Ready: Bool {
        !webdav.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !webdav.hasDraft
    }

    var isGDriveReady: Bool {
        authorized && !savedFolderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSyncGDrive: Bool {
        authorized && !effectiveFolderId.isEmpty && !busy && !scanning
    }

    var effectiveFolderId: String {
        folderId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasUnsavedFolderId: Bool {
        effectiveFolderId != savedFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func remotePlaylist(from songs: [WebDAVSong]) -> RemotePlaylist {
        let entries = songs.compactMap { song in
            RemoteSong(library: .cloud, key: song.id, title: song.title) { _ in
                StreamRequest(url: song.url, headers: song.headers)
            }
        }
        return RemotePlaylist(entries)
    }

    func selectProvider(_ next: CloudProviderChoice) {
        userPickedProvider = true
        provider = next
    }

    func fill123PanPreset() {
        webdav.server = Self.pan123PresetURL
    }

    func loadInitial(force: Bool = false) async {
        guard force || !didLoadInitial else { return }
        didLoadInitial = true
        await refreshGDriveState(preserveDraft: !force && gdriveDirty)

        // Mirror Electron's cloudSourceSelection.ts: default to Google Drive only
        // when it is ready and WebDAV has not been filled in yet.
        if !userPickedProvider {
            let webdavEmpty = webdav.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isGDriveReady && webdavEmpty {
                provider = .gdrive
            }
        }
    }

    func refreshGDriveState(preserveDraft: Bool = false) async {
        let status = await GDriveAuth.shared.status()
        let config = await GDriveAuth.shared.config()
        applyGDrive(status: status, config: config, preserveDraft: preserveDraft)
    }

    func saveGDriveConfig(language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard !busy && !scanning else { return }
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            errorMessage = cloudLocalized(
                "settings.gdrive.error.fillClientId",
                zh: "请先填写 OAuth Client ID。",
                en: "Please enter an OAuth Client ID first.",
                language: language
            )
            statusMessage = ""
            return
        }

        busy = true
        errorMessage = ""
        statusMessage = ""
        defer { busy = false }

        let secretToSave: String? = clientSecret.isEmpty ? nil : clientSecret
        let trimmedFolderId = effectiveFolderId
        let trimmedFolderName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await GDriveAuth.shared.saveConfig(
                clientId: trimmedClientId,
                clientSecret: secretToSave,
                folderId: trimmedFolderId.isEmpty ? nil : trimmedFolderId,
                folderName: trimmedFolderId.isEmpty || trimmedFolderName.isEmpty ? nil : trimmedFolderName
            )
            clientSecret = ""
            await refreshGDriveState(preserveDraft: false)
            statusMessage = cloudLocalized(
                "settings.gdrive.configSaved",
                zh: "Google Drive 配置已保存至钥匙串。",
                en: "Google Drive configuration saved to Keychain.",
                language: language
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func authorizeGDrive(language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard !busy && !scanning else { return }
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            errorMessage = cloudLocalized(
                "settings.gdrive.error.fillClientId",
                zh: "请先填写 OAuth Client ID。",
                en: "Please enter an OAuth Client ID first.",
                language: language
            )
            statusMessage = ""
            return
        }

        busy = true
        errorMessage = ""
        statusMessage = cloudLocalized(
            "settings.gdrive.authorizing",
            zh: "等待浏览器完成授权…",
            en: "Waiting for browser authorization…",
            language: language
        )
        defer { busy = false }

        do {
            // Persist draft OAuth credentials first so authorize() uses the latest edits.
            if gdriveDirty {
                let secretToSave: String? = clientSecret.isEmpty ? nil : clientSecret
                let trimmedFolderId = effectiveFolderId
                let trimmedFolderName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                try await GDriveAuth.shared.saveConfig(
                    clientId: trimmedClientId,
                    clientSecret: secretToSave,
                    folderId: trimmedFolderId.isEmpty ? nil : trimmedFolderId,
                    folderName: trimmedFolderId.isEmpty || trimmedFolderName.isEmpty ? nil : trimmedFolderName
                )
                clientSecret = ""
                await refreshGDriveState(preserveDraft: false)
            }
            let status = try await GDriveAuth.shared.authorize()
            let config = await GDriveAuth.shared.config()
            applyGDrive(status: status, config: config, preserveDraft: false)
            statusMessage = cloudLocalized(
                "settings.gdrive.authorized",
                zh: "Google Drive 已连接。",
                en: "Connected to Google Drive.",
                language: language
            )
        } catch {
            statusMessage = ""
            errorMessage = error.localizedDescription
        }
    }

    func disconnectGDrive(clearConfig: Bool = false, language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard !busy else { return }
        cancelScan()
        busy = true
        errorMessage = ""
        statusMessage = ""
        defer { busy = false }

        await GDriveAuth.shared.disconnect(clearConfig: clearConfig)
        folders = []
        clientSecret = ""
        await refreshGDriveState(preserveDraft: false)
        statusMessage = cloudLocalized(
            "settings.gdrive.disconnected",
            zh: "已断开 Google Drive 连接。",
            en: "Disconnected from Google Drive.",
            language: language
        )
    }

    func loadFolders(parentId: String = "root", language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard authorized, !busy && !scanning else { return }
        busy = true
        errorMessage = ""
        statusMessage = ""
        defer { busy = false }

        do {
            let client = GDriveClient()
            let fetched = try await client.listFolders(parentId: parentId)
            folders = fetched
            if fetched.isEmpty {
                statusMessage = cloudLocalized(
                    "settings.gdrive.foldersEmpty",
                    zh: "根目录暂无子文件夹，可手动输入文件夹 ID。",
                    en: "No subfolders found in root. You can enter a folder ID manually.",
                    language: language
                )
            } else {
                statusMessage = cloudLocalizedFormat(
                    "settings.gdrive.foldersLoaded",
                    zh: "已加载 %d 个文件夹。",
                    en: "Loaded %d folders.",
                    language: language,
                    fetched.count
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectFolder(_ folder: GDriveFolder, language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard authorized, !busy && !scanning else { return }
        busy = true
        errorMessage = ""
        statusMessage = ""
        defer { busy = false }

        do {
            try await GDriveAuth.shared.setFolder(id: folder.id, name: folder.name)
            folderId = folder.id
            folderName = folder.name
            savedFolderId = folder.id
            statusMessage = cloudLocalizedFormat(
                "settings.gdrive.folderSelected",
                zh: "已选择音乐文件夹：%@",
                en: "Selected music folder: %@",
                language: language,
                folder.name
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyManualFolderId(language: AppLanguage = L10n.currentLanguageSnapshot()) async {
        guard authorized, !busy && !scanning else { return }
        let trimmedId = effectiveFolderId
        guard !trimmedId.isEmpty else {
            errorMessage = cloudLocalized(
                "settings.gdrive.error.noFolder",
                zh: "请先选择或填写音乐文件夹 ID。",
                en: "Please select or enter a music folder ID first.",
                language: language
            )
            statusMessage = ""
            return
        }

        busy = true
        errorMessage = ""
        statusMessage = ""
        defer { busy = false }

        let resolvedName = folders.first(where: { $0.id == trimmedId })?.name ?? trimmedId
        do {
            try await GDriveAuth.shared.setFolder(id: trimmedId, name: resolvedName)
            folderId = trimmedId
            folderName = resolvedName
            savedFolderId = trimmedId
            statusMessage = cloudLocalizedFormat(
                "settings.gdrive.folderSelected",
                zh: "已选择音乐文件夹：%@",
                en: "Selected music folder: %@",
                language: language,
                resolvedName
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scanAndSync(
        language: AppLanguage = L10n.currentLanguageSnapshot(),
        onConnectCloud: @escaping (RemotePlaylist) -> Void
    ) {
        guard canSyncGDrive else { return }
        let targetId = effectiveFolderId
        let targetName = folders.first(where: { $0.id == targetId })?.name
            ?? (folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? targetId : folderName.trimmingCharacters(in: .whitespacesAndNewlines))

        scanTask?.cancel()
        scanning = true
        scannedCount = 0
        errorMessage = ""
        statusMessage = ""

        scanTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.scanning = false
                self.scanTask = nil
            }
            do {
                try Task.checkCancellation()
                if self.hasUnsavedFolderId {
                    try await GDriveAuth.shared.setFolder(id: targetId, name: targetName)
                    self.savedFolderId = targetId
                    self.folderName = targetName
                }
                let client = GDriveClient()
                let files = try await client.scanAudioFiles(folderId: targetId) { [weak self] count in
                    Task { @MainActor in
                        guard let self, self.scanning else { return }
                        self.scannedCount = count
                    }
                }
                try Task.checkCancellation()
                self.scannedCount = files.count
                let playlist = client.remotePlaylist(from: files)
                onConnectCloud(playlist)
                self.statusMessage = cloudLocalizedFormat(
                    "settings.gdrive.syncDone",
                    zh: "已同步 %d 首 Google Drive 音频文件。",
                    en: "Synced %d audio files from Google Drive.",
                    language: language,
                    files.count
                )
            } catch is CancellationError {
                self.statusMessage = cloudLocalized(
                    "settings.gdrive.syncCancelled",
                    zh: "已取消扫描。",
                    en: "Scan cancelled.",
                    language: language
                )
            } catch {
                if !Task.isCancelled {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
    }

    private func applyGDrive(status: GDriveStatus, config: GDriveConfig, preserveDraft: Bool) {
        authorized = status.authorized
        hasStoredSecret = status.hasClientSecret
        accountEmail = status.accountEmail ?? config.accountEmail ?? ""
        savedClientId = config.clientId
        savedFolderId = status.folderId ?? config.folderId ?? ""

        if !preserveDraft {
            clientId = config.clientId
            folderId = status.folderId ?? config.folderId ?? ""
            folderName = status.folderName ?? config.folderName ?? ""
        }
    }
}

struct CloudSettingsView: View {
    let state: CloudSettingsState
    let language: AppLanguage
    let onConnectCloud: (RemotePlaylist, CloudProviderChoice) -> Void

    @State private var confirmDisconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            providerSelectorCard

            switch state.provider {
            case .pan123:
                pan123Section
            case .gdrive:
                gdriveSection
            }
        }
        .task {
            await state.loadInitial()
        }
        .confirmationDialog(
            cloudLocalized(
                "settings.gdrive.disconnectTitle",
                zh: "断开 Google Drive 连接？",
                en: "Disconnect Google Drive?",
                language: language
            ),
            isPresented: $confirmDisconnect,
            titleVisibility: .visible
        ) {
            Button(
                cloudLocalized(
                    "settings.gdrive.disconnect",
                    zh: "断开连接",
                    en: "Disconnect",
                    language: language
                ),
                role: .destructive
            ) {
                Task {
                    await state.disconnectGDrive(clearConfig: false, language: language)
                    onConnectCloud(RemotePlaylist(), .gdrive)
                }
            }
            Button(
                cloudLocalized(
                    "settings.gdrive.disconnectClearConfig",
                    zh: "断开并清除配置",
                    en: "Disconnect & Clear Config",
                    language: language
                ),
                role: .destructive
            ) {
                Task {
                    await state.disconnectGDrive(clearConfig: true, language: language)
                    onConnectCloud(RemotePlaylist(), .gdrive)
                }
            }
        } message: {
            Text(
                cloudLocalized(
                    "settings.gdrive.disconnectMessage",
                    zh: "将撤销本机保存的授权令牌，不会删除 Google Drive 中的音乐文件。",
                    en: "Removes the saved authorization token on this Mac. Files in Google Drive will not be deleted.",
                    language: language
                )
            )
        }
    }

    // MARK: - Provider Selector

    private var providerSelectorCard: some View {
        SettingsCard {
            HStack(spacing: 12) {
                Text(
                    cloudLocalized(
                        "cloud.provider",
                        zh: "云端来源",
                        en: "Cloud Source",
                        language: language
                    )
                )
                .font(.system(size: 13, weight: .medium))

                Spacer(minLength: 8)

                IconMenu {
                    CloudProviderChoice.allCases.map { option in
                        let isReady = option == .pan123 ? state.isPan123Ready : state.isGDriveReady
                        return IconMenuEntry(
                            title: "\(option.displayName(for: language)) · \(option.subtitle(for: language))\(isReady ? " ✓" : "")",
                            image: option.icon, selected: option == state.provider
                        ) { state.selectProvider(option) }
                    }
                } label: {
                    providerMenuTrigger
                }
                .fixedSize()
                .accessibilityLabel(
                    cloudLocalized(
                        "cloud.provider",
                        zh: "云端来源",
                        en: "Cloud Source",
                        language: language
                    )
                )
            }
        }
    }

    private var providerMenuTrigger: some View {
        let selected = state.provider
        let isReady = selected == .pan123 ? state.isPan123Ready : state.isGDriveReady
        let name = selected.displayName(for: language)

        return HStack(spacing: 7) {
            selected.settingsIcon

            Text(name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if isReady {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }

            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 123Pan (WebDAV)

    private var pan123Section: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.webdav.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SettingsCard {
                    HStack(spacing: 8) {
                        CloudProviderChoice.pan123.settingsIcon
                        Text(verbatim: CloudSettingsState.pan123PresetURL)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(
                            cloudLocalized(
                                "settings.cloud.pan123.fillPreset",
                                zh: "填入默认地址",
                                en: "Fill Preset URL",
                                language: language
                            )
                        ) {
                            state.fill123PanPreset()
                        }
                        .controlSize(.small)
                        .accessibilityLabel(
                            cloudLocalizedFormat(
                                "settings.cloud.pan123.fillPresetA11y",
                                zh: "填入 123网盘 WebDAV 地址 %@",
                                en: "Fill 123Pan WebDAV URL %@",
                                language: language,
                                CloudSettingsState.pan123PresetURL
                            )
                        )
                    }
                }
            }

            WebDAVSettingsView(settings: state.webdav, language: language) { songs in
                onConnectCloud(CloudSettingsState.remotePlaylist(from: songs), .pan123)
            }
        }
    }

    // MARK: - Google Drive

    private var gdriveSection: some View {
        @Bindable var form = state
        return VStack(alignment: .leading, spacing: 10) {
            SettingsCard {
                HStack(spacing: 8) {
                    Text(
                        cloudLocalized(
                            "settings.gdrive.oauthTitle",
                            zh: "OAuth 配置",
                            en: "OAuth Configuration",
                            language: language
                        )
                    )
                    .font(.system(size: 13, weight: .semibold))

                    Spacer(minLength: 8)

                    gdriveStatusBadge
                }

                labeledField(
                    cloudLocalized(
                        "settings.gdrive.clientId",
                        zh: "OAuth Client ID",
                        en: "OAuth Client ID",
                        language: language
                    )
                ) {
                    TextField(
                        cloudLocalized(
                            "settings.gdrive.clientId",
                            zh: "OAuth Client ID",
                            en: "OAuth Client ID",
                            language: language
                        ),
                        text: $form.clientId,
                        prompt: Text(verbatim: "1234567890-abc123.apps.googleusercontent.com")
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .disabled(state.busy || state.scanning)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(
                            cloudLocalized(
                                "settings.gdrive.clientSecret",
                                zh: "OAuth Client Secret（可选）",
                                en: "OAuth Client Secret (Optional)",
                                language: language
                            )
                        )
                        if state.hasStoredSecret {
                            Spacer(minLength: 6)
                            Text(
                                cloudLocalized(
                                    "settings.gdrive.secretStoredBadge",
                                    zh: "已保存于钥匙串",
                                    en: "Saved in Keychain",
                                    language: language
                                )
                            )
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        }
                    }
                    SecureField(
                        cloudLocalized(
                            "settings.gdrive.clientSecret",
                            zh: "OAuth Client Secret",
                            en: "OAuth Client Secret",
                            language: language
                        ),
                        text: $form.clientSecret,
                        prompt: Text(
                            state.hasStoredSecret
                                ? cloudLocalized(
                                    "settings.gdrive.secretStoredHint",
                                    zh: "已保存于钥匙串，留空则保留",
                                    en: "Saved in Keychain — leave blank to keep",
                                    language: language
                                )
                                : cloudLocalized(
                                    "settings.gdrive.secretPlaceholder",
                                    zh: "仅在 Google 签发时填写",
                                    en: "Only needed if issued by Google",
                                    language: language
                                )
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .disabled(state.busy || state.scanning)
                }

                HStack(spacing: 8) {
                    if state.busy && !state.scanning {
                        ProgressView().controlSize(.small)
                        Text(
                            cloudLocalized(
                                "settings.gdrive.working",
                                zh: "正在处理…",
                                en: "Working…",
                                language: language
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    } else {
                        if state.authorized {
                            Button(
                                cloudLocalized(
                                    "settings.gdrive.disconnect",
                                    zh: "断开连接",
                                    en: "Disconnect",
                                    language: language
                                ),
                                role: .destructive
                            ) {
                                confirmDisconnect = true
                            }
                            .disabled(state.scanning)
                        }

                        Spacer(minLength: 0)

                        if state.gdriveDirty {
                            Text(
                                cloudLocalized(
                                    "settings.unsavedChanges",
                                    zh: "有未保存的更改",
                                    en: "Unsaved changes",
                                    language: language
                                )
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }

                        Button(
                            cloudLocalized(
                                "settings.gdrive.saveConfig",
                                zh: "保存配置",
                                en: "Save Config",
                                language: language
                            )
                        ) {
                            Task { await state.saveGDriveConfig(language: language) }
                        }
                        .disabled(state.scanning || state.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if state.authorized {
                            Button(
                                cloudLocalized(
                                    "settings.gdrive.reauthorize",
                                    zh: "重新授权",
                                    en: "Reauthorize",
                                    language: language
                                )
                            ) {
                                Task { await state.authorizeGDrive(language: language) }
                            }
                            .disabled(state.scanning)
                        } else {
                            Button(
                                cloudLocalized(
                                    "settings.gdrive.authorize",
                                    zh: "授权登录 Google Drive",
                                    en: "Authorize Google Drive",
                                    language: language
                                )
                            ) {
                                Task { await state.authorizeGDrive(language: language) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.scanning || state.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .controlSize(.small)
            }

            if state.authorized {
                gdriveFolderCard
            }

            gdriveMessageFooter
        }
    }

    private var gdriveStatusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(state.authorized ? Color.green : Color.primary.opacity(0.22))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            if state.authorized {
                let email = state.accountEmail.isEmpty
                    ? cloudLocalized(
                        "settings.gdrive.accountUnknown",
                        zh: "已连接 Google 账号",
                        en: "Google Account Connected",
                        language: language
                    )
                    : state.accountEmail
                Text(email)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(
                    cloudLocalized(
                        "settings.gdrive.notConnected",
                        zh: "尚未连接",
                        en: "Not connected",
                        language: language
                    )
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    private var gdriveFolderCard: some View {
        @Bindable var form = state
        let selectedLabel: String = {
            if !state.folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return state.folderName
            }
            if !state.savedFolderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return state.savedFolderId
            }
            return cloudLocalized(
                "settings.gdrive.noFolder",
                zh: "未选择文件夹",
                en: "No folder selected",
                language: language
            )
        }()

        return SettingsCard {
            HStack(spacing: 8) {
                Text(
                    cloudLocalized(
                        "settings.gdrive.folderTitle",
                        zh: "音乐文件夹",
                        en: "Music Folder",
                        language: language
                    )
                )
                .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(selectedLabel)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await state.loadFolders(language: language) }
                } label: {
                    Label(
                        cloudLocalized(
                            "settings.gdrive.loadFolders",
                            zh: "加载文件夹",
                            en: "Load Folders",
                            language: language
                        ),
                        systemImage: "arrow.clockwise"
                    )
                }
                .disabled(state.busy || state.scanning)

                if !state.folders.isEmpty {
                    Menu {
                        ForEach(state.folders, id: \.id) { folder in
                            Button {
                                Task { await state.selectFolder(folder, language: language) }
                            } label: {
                                HStack {
                                    Text(folder.name)
                                    if folder.id == state.savedFolderId {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(
                            cloudLocalized(
                                "settings.gdrive.chooseFolder",
                                zh: "选择文件夹",
                                en: "Choose Folder",
                                language: language
                            ),
                            systemImage: "folder"
                        )
                    }
                    .disabled(state.busy || state.scanning)
                }

                Spacer(minLength: 0)
            }
            .controlSize(.small)

            labeledField(
                cloudLocalized(
                    "settings.gdrive.manualFolderId",
                    zh: "文件夹 ID（手动填写备用）",
                    en: "Folder ID (Manual Fallback)",
                    language: language
                )
            ) {
                HStack(spacing: 8) {
                    TextField(
                        cloudLocalized(
                            "settings.gdrive.manualFolderId",
                            zh: "文件夹 ID",
                            en: "Folder ID",
                            language: language
                        ),
                        text: $form.folderId,
                        prompt: Text(
                            cloudLocalized(
                                "settings.gdrive.folderIdPlaceholder",
                                zh: "粘贴 Google Drive 文件夹 ID",
                                en: "Paste a Google Drive folder ID",
                                language: language
                            )
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .disabled(state.busy || state.scanning)

                    Button(
                        cloudLocalized(
                            "settings.gdrive.applyFolderId",
                            zh: "使用此 ID",
                            en: "Use ID",
                            language: language
                        )
                    ) {
                        Task { await state.applyManualFolderId(language: language) }
                    }
                    .controlSize(.small)
                    .disabled(state.busy || state.scanning || state.effectiveFolderId.isEmpty || !state.hasUnsavedFolderId)
                }
            }

            HStack(spacing: 8) {
                if state.scanning {
                    ProgressView().controlSize(.small)
                    Text(
                        cloudLocalizedFormat(
                            "settings.gdrive.scanningProgress",
                            zh: "正在扫描… 已发现 %d 个文件",
                            en: "Scanning… %d files found",
                            language: language,
                            state.scannedCount
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                    Spacer(minLength: 0)

                    Button(
                        cloudLocalized(
                            "settings.gdrive.cancelScan",
                            zh: "取消",
                            en: "Cancel",
                            language: language
                        )
                    ) {
                        state.cancelScan()
                    }
                } else {
                    if state.effectiveFolderId.isEmpty {
                        Text(
                            cloudLocalized(
                                "settings.gdrive.syncNeedsFolder",
                                zh: "同步前请先选择或填写音乐文件夹。",
                                en: "Choose or enter a music folder before syncing.",
                                language: language
                            )
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(
                        cloudLocalized(
                            "settings.gdrive.scanAndSync",
                            zh: "扫描并同步曲库",
                            en: "Scan & Sync Library",
                            language: language
                        )
                    ) {
                        state.scanAndSync(language: language) { onConnectCloud($0, .gdrive) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.canSyncGDrive)
                }
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var gdriveMessageFooter: some View {
        if !state.errorMessage.isEmpty {
            Text(state.errorMessage)
                .font(.system(size: 11))
                .foregroundStyle(.red)
        } else if !state.statusMessage.isEmpty {
            Text(state.statusMessage)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else {
            Text(
                cloudLocalized(
                    "settings.gdrive.footerHint",
                    zh: "只读扫描音乐文件夹。OAuth 凭据与令牌仅保存在本机钥匙串。",
                    en: "Read-only scan of your music folder. OAuth credentials and tokens stay in this Mac's Keychain.",
                    language: language
                )
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    private func labeledField(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            content()
        }
    }
}

// MARK: - Localization Helpers (uses L10n keys with clean zh/en fallbacks)

private func cloudLocalized(_ key: String, zh: String, en: String, language: AppLanguage) -> String {
    let value = L10n.string(key, language: language)
    if value != key { return value }
    return L10n.resolvedLanguage(for: language) == .en ? en : zh
}

private func cloudLocalizedFormat(
    _ key: String,
    zh: String,
    en: String,
    language: AppLanguage,
    _ args: CVarArg...
) -> String {
    let pattern = cloudLocalized(key, zh: zh, en: en, language: language)
    let resolved = L10n.resolvedLanguage(for: language)
    let locale = resolved.localeIdentifier.map(Locale.init(identifier:)) ?? .current
    return String(format: pattern, locale: locale, arguments: args)
}
