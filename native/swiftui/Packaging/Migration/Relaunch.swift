// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CryptoKit
import Security

/// Squirrel.Mac spawns the replacement bundle's ShipIt. The old app has
/// already been removed at this point. Never take a target path from argv.
@main @MainActor
struct Relaunch {
    static let files = FileManager.default

    static func main() async {
        guard geteuid() != 0, let mode = CommandLine.arguments.dropFirst().first,
              mode == "___launch___" || mode == "--recover" else { exit(1) }
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        var size = UInt32(path.count)
        guard _NSGetExecutablePath(&path, &size) == 0 else { exit(1) }
        let tool = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        let app = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard tool.path == app.appending(path: "Contents/Helpers/ShipIt").path,
              app.pathExtension == "app", let bundle = Bundle(url: app),
              let id = bundle.bundleIdentifier, id == "com.lyricsadapter.app",
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let digest = bundle.object(forInfoDictionaryKey: "LARecoverySHA256") as? String,
              let identity = try? files.attributesOfItem(atPath: app.path)[.systemFileNumber] as? NSNumber
        else { exit(1) }

        let token = UUID().uuidString
        let signal = files.temporaryDirectory.appending(path: "LyricsAdapter-Handoff-" + token)
        defer { try? files.removeItem(at: signal) }
        if mode == "___launch___" {
            let config = NSWorkspace.OpenConfiguration()
            config.environment = ["LA_HANDOFF_TOKEN": token, "TMPDIR": files.temporaryDirectory.path]
            if let launched = try? await NSWorkspace.shared.openApplication(at: app, configuration: config) {
                for _ in 0..<600 {
                    let status = try? String(contentsOf: signal, encoding: .utf8)
                    if status == "ready" { return }
                    if status == "failed" || launched.isTerminated { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        let english = Locale.preferredLanguages.first?.hasPrefix("zh") != true
        let alert = NSAlert()
        alert.messageText = english ? "Restore the Electron player?" : "恢复到 Electron 播放器？"
        alert.informativeText = english
            ? "Download the signed Electron recovery build from GitHub and replace this app. Both libraries will be kept. Changes in the native app are not copied back."
            : "将从 GitHub 下载签名的 Electron 恢复版并替换当前应用。两份曲库都会保留，原生版中的变更不会同步回旧版。"
        alert.addButton(withTitle: english ? "Restore" : "恢复")
        alert.addButton(withTitle: english ? "Cancel" : "取消")
        NSApplication.shared.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try await recover(app, id: id, identity: identity, version: version, digest: digest)
        } catch {
            let failure = NSAlert()
            failure.messageText = english ? "Could not restore Electron" : "未能恢复 Electron"
            failure.informativeText = english
                ? "Your libraries are unchanged. Check the network and folder permissions, quit the player and try again."
                : "两份曲库均已保留。请检查网络和应用目录的写入权限，退出播放器后重试。"
            failure.runModal()
        }
    }

    static func run(_ path: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func recover(_ app: URL, id: String, identity: NSNumber, version: String, digest: String) async throws {
        let tag = version.replacingOccurrences(of: "+", with: "%2B")
        let base = "https://github.com/xwsjjctz/LyricsAdapter/releases/download/v\(tag)/"
        guard let url = URL(string: base + "LyricsAdapter-Recovery-\(tag)-mac-arm64.zip") else {
            throw URLError(.badURL)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url)
        defer { try? files.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let stage = app.deletingLastPathComponent().appending(path: ".la-recovery-" + UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var retain = false
        defer { if !retain { try? files.removeItem(at: stage) } }
        let archive = stage.appending(path: "recovery.zip")
        try files.moveItem(at: file, to: archive)
        let bytes = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw CocoaError(.fileReadCorruptFile) }
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, stage.path])
        try files.removeItem(at: archive)
        let fallback = stage.appending(path: "LyricsAdapter.app")
        var code: SecCode?
        var staticCode: SecStaticCode?
        var signing: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
              let team = (signing as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let requirement = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "-R=" + requirement, fallback.path])
        guard let bundle = Bundle(url: fallback),
              bundle.object(forInfoDictionaryKey: "LAElectronRecovery") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              !files.fileExists(atPath: fallback.appending(path: "Contents/Resources/app-update.yml").path)
        else { throw CocoaError(.fileReadCorruptFile) }

        // Never replace a different copy, force-quit a busy player or delete
        // the last good bundle if Launch Services rejects the replacement.
        func running() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
                $0.processIdentifier != getpid() && $0.bundleURL?.resolvingSymlinksInPath().path == app.path && !$0.isTerminated
            }
        }
        for player in running() { player.terminate() }
        for _ in 0..<100 where !running().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        guard running().isEmpty,
              try files.attributesOfItem(atPath: app.path)[.systemFileNumber] as? NSNumber == identity,
              renamex_np(app.path, fallback.path, UInt32(RENAME_SWAP)) == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        do {
            let opened = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
            try? await Task.sleep(for: .seconds(2))
            guard !opened.isTerminated else { throw CocoaError(.executableLoad) }
            ElectronUpdateCache.clean(ElectronUpdateCache.directory, installed: version)
        } catch {
            retain = renamex_np(app.path, fallback.path, UInt32(RENAME_SWAP)) != 0
            throw error
        }
    }
}
