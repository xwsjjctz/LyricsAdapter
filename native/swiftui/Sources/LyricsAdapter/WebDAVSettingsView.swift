// SPDX-License-Identifier: GPL-3.0-only
// Form and connect-before-save flow: src/components/settings/{native/nativeSettingsModel.ts,hooks/useWebdavSettings.ts}.
import SwiftUI

@MainActor @Observable
final class WebDAVSettings {
    enum Action { case connect, reconnect, clear }

    var server = ""
    var username = ""
    var password = ""
    private var savedServer = ""
    private var savedUsername = ""
    var hasDraft: Bool { server != savedServer || username != savedUsername || !password.isEmpty }
    private(set) var message = ""
    private(set) var scanning = false
    private(set) var operation: Task<Void, Never>?
    private let store: any WebDAVCredentialStore
    private let client: WebDAVClient

    init(store: any WebDAVCredentialStore = WebDAVKeychain(), client: WebDAVClient = WebDAVClient()) {
        self.store = store
        self.client = client
    }

    func start(_ action: Action, onConnect: @escaping ([WebDAVSong]) -> Void) {
        guard operation == nil else { return }
        message = ""
        operation = Task {
            defer { scanning = false; operation = nil }
            do {
                try Task.checkCancellation()
                if action == .clear {
                    try await store.clear()
                    try Task.checkCancellation()
                    server = ""; username = ""; password = ""
                    savedServer = ""; savedUsername = ""
                    message = "已清除 WebDAV 连接。"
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
                message = "已连接，找到 \(songs.count) 首歌曲。"
                onConnect(songs)
            } catch {
                if !Task.isCancelled { message = ((error as? WebDAVError) ?? .network).localizedDescription }
            }
        }
    }
}

struct WebDAVSettingsView: View {
    let settings: WebDAVSettings
    let onConnect: ([WebDAVSong]) -> Void
    @State private var confirmClear = false

    var body: some View {
        @Bindable var form = settings
        VStack(alignment: .leading, spacing: 10) {
            SettingsCard {
                HStack {
                    Text("云端来源")
                    Spacer()
                    Text("WebDAV").foregroundStyle(.secondary)
                }
                field("服务器地址") {
                    TextField("服务器地址", text: $form.server, prompt: Text(verbatim: "https://webdav.123pan.cn/webdav"))
                }
                field("账号") { TextField("账号", text: $form.username) }
                field("应用密码") { SecureField("应用密码", text: $form.password) }
                HStack(spacing: 8) {
                    if let operation = settings.operation {
                        ProgressView().controlSize(.small)
                        if settings.scanning {
                            Text("正在扫描…")
                            Button("取消") { operation.cancel() }
                        } else { Text("正在访问钥匙串…") }
                    } else {
                        Button("清除连接", role: .destructive) { confirmClear = true }
                        Spacer(minLength: 0)
                        Button("使用已存连接") { settings.start(.reconnect, onConnect: onConnect) }
                        Button("测试并保存") { settings.start(.connect, onConnect: onConnect) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.small)
            }
            Text(settings.message.isEmpty ? "只读扫描 MP3 和 FLAC。连接信息仅保存在本机钥匙串。" : settings.message)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .confirmationDialog("清除 WebDAV 连接？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除连接", role: .destructive) { settings.start(.clear, onConnect: onConnect) }
        } message: { Text("将从本机钥匙串移除已保存的连接，不会删除云端文件。") }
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
