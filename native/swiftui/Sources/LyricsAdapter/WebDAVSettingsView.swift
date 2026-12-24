// SPDX-License-Identifier: GPL-3.0-only
// Form and connect-before-save flow: src/components/settings/{native/nativeSettingsModel.ts,hooks/useWebdavSettings.ts}.
import SwiftUI

@MainActor @Observable
final class WebDAVSettings {
    enum Action { case connect, reconnect, clear }

    var server = ""
    var username = ""
    var password = ""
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
                message = "已连接，找到 \(songs.count) 首歌曲。"
                onConnect(songs)
            } catch {
                if !Task.isCancelled { message = ((error as? WebDAVError) ?? .network).localizedDescription }
            }
        }
    }
}

struct WebDAVSettingsView: View {
    let onConnect: ([WebDAVSong]) -> Void
    @State private var settings = WebDAVSettings()

    var body: some View {
        @Bindable var form = settings
        VStack(alignment: .leading, spacing: 10) {
            Label("WebDAV", systemImage: "cloud").font(.headline)
            Text("只读扫描 MP3 和 FLAC。连接信息仅保存在本机钥匙串。")
                .font(.caption).foregroundStyle(.secondary)
            Group {
                TextField("服务器地址", text: $form.server, prompt: Text(verbatim: "服务器地址（https://webdav.123pan.cn/webdav）"))
                TextField("用户名", text: $form.username)
                SecureField("密码", text: $form.password)
            }
            .disabled(settings.operation != nil)
            HStack {
                if let operation = settings.operation {
                    ProgressView().controlSize(.small)
                    if settings.scanning {
                        Text("正在扫描…")
                        Button("取消") { operation.cancel() }
                    } else { Text("正在访问钥匙串…") }
                } else {
                    Button("连接并保存") { settings.start(.connect, onConnect: onConnect) }
                        .buttonStyle(.borderedProminent)
                    Button("使用已存连接") { settings.start(.reconnect, onConnect: onConnect) }
                    Button("清除连接", role: .destructive) { settings.start(.clear, onConnect: onConnect) }
                }
            }
            if !settings.message.isEmpty { Text(settings.message).font(.callout) }
        }
        .onDisappear {
            settings.operation?.cancel()
            settings.password = ""
        }
    }
}
