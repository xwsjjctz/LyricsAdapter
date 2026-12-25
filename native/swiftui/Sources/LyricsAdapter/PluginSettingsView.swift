// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings section for the native player. Installing and enabling never execute a plugin.
public struct PluginSettingsView: View {
    private let service = PluginService.shared
    @State private var installed: [PluginInfo] = []
    @State private var busy = false
    @State private var message: String?

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("已安装插件").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("安装本地插件", action: choosePackage).controlSize(.small)
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled)
            } else if installed.isEmpty && !busy {
                Text("暂无已安装插件。匿名搜索、歌词和音源解析需要本机 Node.js。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(installed) { plugin in
                SettingsCard {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "\(plugin.name) · \(plugin.version)").lineLimit(2)
                            if let reason = plugin.unavailableReason {
                                Text(reason).font(.system(size: 11)).foregroundStyle(.secondary)
                            } else if !plugin.enabled {
                                Text("已禁用").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("卸载", role: .destructive) {
                            if Self.confirm("卸载音乐源插件？", detail: "\(plugin.name)（\(plugin.id)）", action: "卸载") {
                                perform { try await service.uninstall(plugin.id) }
                            }
                        }.controlSize(.small)
                        Toggle("启用 \(plugin.name)", isOn: Binding(get: { plugin.enabled }, set: { enabled in
                            perform { try await service.setEnabled(enabled, for: plugin.id) }
                        }))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled(!plugin.enabled && plugin.unavailableReason != nil)
                    }
                }
            }
        }
        .disabled(busy)
        .task { await refresh() }
    }

    private func choosePackage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "laplugin") ?? .data]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.prompt = "选择插件"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        perform {
            try await service.install(from: url) { preview in
                let manifest = preview.manifest
                let detail = """
                \(manifest.name)（\(manifest.id)） \(manifest.version)
                \(preview.replacing ? "将替换同 ID 的已安装插件。" : "")安装后默认停用。
                \(manifest.blocked.map { $0.localizedDescription + "\n" } ?? "")
                插件是第三方 Node.js 代码。独立进程不是安全沙箱，插件可能访问网络和本机数据。请只安装可信来源的插件。

                文件 SHA-256（仅供核对，不能证明作者身份）：
                \(preview.packageDigest)
                """
                return Self.confirm("信任并安装此音乐源插件？", detail: detail, action: "信任并安装")
            }
        }
    }

    // As in pluginTrustDialog.ts, pressing Return must not grant trust.
    private static func confirm(_ title: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "取消")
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
}
