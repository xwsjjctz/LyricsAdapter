// SPDX-License-Identifier: GPL-3.0-only
// Form and connect-before-save flow: src/components/settings/{native/nativeSettingsModel.ts,hooks/useWebdavSettings.ts}.
import SwiftUI

@MainActor @Observable
final class WebDAVSettings {
    enum Action { case connect, reconnect, clear }

    private enum Status: Equatable {
        case none
        case cleared
        case connected(Int)
        case error(WebDAVError)
    }

    var server = ""
    var username = ""
    var password = ""
    private var savedServer = ""
    private var savedUsername = ""
    var hasDraft: Bool { server != savedServer || username != savedUsername || !password.isEmpty }
    private var status: Status = .none
    var message: String { statusMessage(for: L10n.currentLanguageSnapshot()) }
    private(set) var scanning = false
    private(set) var operation: Task<Void, Never>?
    private let store: any WebDAVCredentialStore
    private let client: WebDAVClient

    init(store: any WebDAVCredentialStore = WebDAVKeychain(), client: WebDAVClient = WebDAVClient()) {
        self.store = store
        self.client = client
    }

    func statusMessage(for language: AppLanguage) -> String {
        switch status {
        case .none: ""
        case .cleared: L10n.string("cloud.webdav.cleared", language: language)
        case .connected(let count): L10n.format("cloud.webdav.connectedCount", language: language, count)
        case .error(let error): Self.localizedError(error, language: language)
        }
    }

    private static func localizedError(_ error: WebDAVError, language: AppLanguage) -> String {
        switch error {
        case .address: L10n.string("cloud.webdav.error.address", language: language)
        case .insecure: L10n.string("cloud.webdav.error.insecure", language: language)
        case .credentials: L10n.string("cloud.webdav.error.credentials", language: language)
        case .redirect: L10n.string("cloud.webdav.error.redirect", language: language)
        case .invalidListing: L10n.string("cloud.webdav.error.invalidListing", language: language)
        case .limit: L10n.string("cloud.webdav.error.limit", language: language)
        case .network: L10n.string("cloud.webdav.error.network", language: language)
        case .timeout: L10n.string("cloud.webdav.error.timeout", language: language)
        case .keychain: L10n.string("cloud.webdav.error.keychain", language: language)
        case .notSaved: L10n.string("cloud.webdav.error.notSaved", language: language)
        case .http(401), .http(403): L10n.string("cloud.webdav.error.auth", language: language)
        case .http(404): L10n.string("cloud.webdav.error.notFound", language: language)
        case .http(let status): L10n.format("cloud.webdav.error.http", language: language, status)
        }
    }

    func start(_ action: Action, onConnect: @escaping ([WebDAVSong]) -> Void) {
        guard operation == nil else { return }
        status = .none
        operation = Task {
            defer { scanning = false; operation = nil }
            do {
                try Task.checkCancellation()
                if action == .clear {
                    try await store.clear()
                    try Task.checkCancellation()
                    server = ""; username = ""; password = ""
                    savedServer = ""; savedUsername = ""
                    status = .cleared
                    onConnect([])
                    return
                }
                // Reuse only the complete saved account, never its password with an edited URL.
                let account: WebDAVAccount
                if action == .reconnect { account = try await store.read() }
                else { account = try WebDAVAccount(server: server, username: username, password: password) }
                scanning = true
                let songs = try await client.scan(account)
                try Task.checkCancellation()
                scanning = false
                if action == .connect { try await store.save(account) }
                try Task.checkCancellation()
                server = account.root.absoluteString; username = account.username; password = ""
                savedServer = server; savedUsername = username
                status = .connected(songs.count)
                onConnect(songs)
            } catch {
                if !Task.isCancelled { status = .error((error as? WebDAVError) ?? .network) }
            }
        }
    }
}

struct WebDAVSettingsView: View {
    let settings: WebDAVSettings
    var language: AppLanguage = .system
    let onConnect: ([WebDAVSong]) -> Void
    @State private var confirmClear = false

    private var effectiveLanguage: AppLanguage {
        language == .system ? L10n.currentLanguageSnapshot() : language
    }

    private func tr(_ key: String) -> String {
        L10n.string(key, language: effectiveLanguage)
    }

    var body: some View {
        @Bindable var form = settings
        let statusMessage = settings.statusMessage(for: effectiveLanguage)
        VStack(alignment: .leading, spacing: 10) {
            SettingsCard {
                HStack {
                    Text(tr("cloud.sourceTitle"))
                    Spacer()
                    Text(verbatim: "WebDAV").foregroundStyle(.secondary)
                }
                field(tr("cloud.serverAddress")) {
                    TextField(
                        tr("cloud.serverAddress"),
                        text: $form.server,
                        prompt: Text(verbatim: "https://webdav.123pan.cn/webdav")
                    )
                }
                field(tr("cloud.username")) { TextField(tr("cloud.username"), text: $form.username) }
                field(tr("cloud.appPassword")) { SecureField(tr("cloud.appPassword"), text: $form.password) }
                HStack(spacing: 8) {
                    if let operation = settings.operation {
                        ProgressView().controlSize(.small)
                        if settings.scanning {
                            Text(tr("cloud.webdav.scanning"))
                            Button(tr("common.cancel")) { operation.cancel() }
                        } else { Text(tr("cloud.webdav.accessingKeychain")) }
                    } else {
                        Button(tr("cloud.clearConnection"), role: .destructive) { confirmClear = true }
                        Spacer(minLength: 0)
                        Button(tr("cloud.useSavedConnection")) { settings.start(.reconnect, onConnect: onConnect) }
                        Button(tr("cloud.testAndSave")) { settings.start(.connect, onConnect: onConnect) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.small)
            }
            Text(statusMessage.isEmpty ? tr("cloud.webdavFootnote") : statusMessage)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .confirmationDialog(
            tr("cloud.webdav.confirmClearTitle"),
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button(tr("cloud.clearConnection"), role: .destructive) { settings.start(.clear, onConnect: onConnect) }
        } message: { Text(tr("cloud.webdav.confirmClearMessage")) }
        .onDisappear {
            settings.operation?.cancel()
            settings.password = ""
        }
    }

    private func field(_ label: String, @ViewBuilder input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            input().textFieldStyle(.roundedBorder).labelsHidden().disabled(settings.operation != nil)
        }
    }
}
