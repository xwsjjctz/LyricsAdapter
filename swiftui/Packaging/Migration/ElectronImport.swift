// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import GRDB

extension ElectronMigration {
    /// Decide whether to offer the optional download without opening any credentials.
    static func hasAccountData(at databaseURL: URL) -> Bool {
        let files = FileManager.default
        for name in ["plugin", "music-plugins"] {
            let folder = databaseURL.deletingLastPathComponent().appending(path: name)
            if let ids = try? files.contentsOfDirectory(atPath: folder.path),
               ids.contains(where: { PluginManifest.validID($0) &&
                   files.fileExists(atPath: folder.appending(path: $0).appending(path: "manifest.json").path) }) {
                return true
            }
        }
        var config = Configuration()
        config.readonly = true
        guard let queue = try? DatabaseQueue(path: databaseURL.path, configuration: config) else { return false }
        return (try? queue.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM settings
                  WHERE key IN ('webdav-config','gdrive-config') AND length(value) > 0)
                """)
        }) == true
    }
}

@MainActor
enum ElectronImport {
    private static var running = false
    private static let offered = "electron.accountImport.offered.v1"

    static func offer(to player: Player, manual: Bool = false) {
        guard !running, let assistant = ElectronAssistant.current else { return }
        let english = L10n.resolvedLanguage(for: player.language) == .en
        guard FileManager.default.fileExists(atPath: ElectronMigration.defaultDatabaseURL.path) else {
            if manual { player.message = english ? "No Electron library found." : "没有找到 Electron 曲库。" }
            return
        }
        guard manual || (!UserDefaults.standard.bool(forKey: offered) && player.message == nil &&
                         ElectronMigration.hasAccountData(at: ElectronMigration.defaultDatabaseURL)) else { return }
        running = true
        let alert = NSAlert()
        alert.messageText = english ? "Import accounts and plugins from Electron?" : "从 Electron 导入账户和插件？"
        alert.informativeText = english
            ? "Download the signed assistant (about 110 MB) from GitHub to import WebDAV, Google Drive, plugins, playlist edits and remote queues on this Mac. Existing accounts and plugins are kept. No library or credentials are uploaded. You can retry from the LyricsAdapter menu."
            : "将从 GitHub 下载签名迁移助手（约 110 MB），在本机导入 WebDAV、Google Drive、插件登录信息、歌单设置和远程队列。保留已有账户和同名插件，不上传曲库或凭据。稍后可在 LyricsAdapter 菜单重试。"
        alert.addButton(withTitle: english ? "Continue" : "继续")
        alert.addButton(withTitle: english ? "Later" : "稍后")
        UserDefaults.standard.set(true, forKey: offered)
        guard alert.runModal() == .alertFirstButtonReturn else { running = false; return }

        Task {
            defer { running = false; player.accountImportStatus = nil }
            player.accountImportStatus = english ? "Preparing migration assistant…" : "正在下载并校验迁移助手…"
            do {
                let accounts = try await assistant.load()
                player.accountImportStatus = nil
                if accounts.plugins.isEmpty && accounts.dav == nil && accounts.drive == nil {
                    player.message = accounts.skipped == 0
                        ? (english ? "No Electron accounts or plugins found." : "没有找到 Electron 账户或插件。")
                        : (english ? "Unable to import these items. Check Keychain access and installed plugins."
                                   : "这些项目暂时无法导入，请检查钥匙串权限和原插件目录。")
                    return
                }
                let names = accounts.plugins.map { $0.id }.sorted().joined(separator: ", ")
                let review = NSAlert()
                review.messageText = english ? "Review Electron import" : "确认导入内容"
                let sources = [accounts.dav == nil ? nil : "WebDAV", accounts.drive == nil ? nil : "Google Drive",
                               names.isEmpty ? nil : names].compactMap { $0 }
                review.informativeText = sources.joined(separator: " · ")
                if !accounts.plugins.isEmpty {
                    review.informativeText += "\n\n" + (english
                        ? "Only enable plugins you trust. Login data is imported even when plugins stay disabled."
                        : "请仅启用信任的插件。停用导入的插件也会保留其登录信息。")
                }
                review.addButton(withTitle: accounts.plugins.isEmpty
                    ? (english ? "Import" : "导入")
                    : (english ? "Import with plugins disabled" : "导入并停用插件"))
                review.addButton(withTitle: english ? "Cancel" : "取消")
                if accounts.plugins.contains(where: { $0.wasEnabled }) {
                    review.addButton(withTitle: english ? "Keep enabled plugins" : "保留原启用状态")
                }
                let choice = review.runModal()
                guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else { return }
                player.accountImportStatus = english ? "Importing accounts and plugins…" : "正在导入账户和插件…"
                let result = try await accounts.apply(webDAV: WebDAVKeychain(), google: .shared, service: .shared,
                                                      enablePrevious: choice == .alertThirdButtonReturn)
                let count = (result.driveImported ? 1 : 0) + (result.webdav != nil ? 1 : 0)
                let tracks = try await player.restoreElectronLibrary(result, automatic: !manual)
                player.message = english
                    ? "Imported \(count) cloud accounts, \(tracks) tracks and \(result.plugins) plugins. Skipped \(result.skipped), failed \(result.failed). Reconnect or sync in Cloud settings to refresh remote files."
                    : "已导入 \(count) 个云端账户、\(tracks) 首远程曲目和 \(result.plugins) 个插件。跳过 \(result.skipped) 项，失败 \(result.failed) 项。可在云端设置中重新连接或同步文件。"
            } catch {
                player.message = english
                    ? "Could not load the migration assistant or read Electron data. Check the network and Keychain access, then retry from the LyricsAdapter menu."
                    : "无法加载迁移助手或读取 Electron 数据。请检查网络和钥匙串权限，再从 LyricsAdapter 菜单重试。"
            }
        }
    }
}
