// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Electron safeStorage is deliberately accessed only by Electron. The assistant
/// is a separate Apple-signed Release asset, pinned by the player's signed plist.
struct ElectronAssistant: Sendable {
    let url: URL
    let digest: String

    init?(version: String, digest: String) {
        guard NativeUpdateVersion(version) != nil,
              digest.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else { return nil }
        let tag = version.replacingOccurrences(of: "+", with: "%2B")
        let base = "https://github.com/xwsjjctz/LyricsAdapter/releases/download/v\(tag)/"
        guard let url = URL(string: base + "LyricsAdapter-Migration-\(tag)-mac-arm64.zip") else { return nil }
        self.url = url
        self.digest = digest
    }

    static var current: Self? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let hash = Bundle.main.object(forInfoDictionaryKey: "LAMigrationSHA256") as? String else { return nil }
        return Self(version: version, digest: hash)
    }

    func load() async throws -> ElectronAccounts {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try unpackAndRead(file)
    }

    func unpackAndRead(_ file: URL, verifyOnly: Bool = false) throws -> ElectronAccounts {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "LyricsAdapter-Migration-" + UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        let archive = root.appending(path: "assistant.zip")
        try manager.copyItem(at: file, to: archive)
        let bytes = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard PluginPackage.digest(bytes) == digest else { throw PluginError.checksum }
        let bundle = root.appending(path: "LyricsAdapter.app")
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, root.path])
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])
        try Task.checkCancellation()

        let pipe = Pipe()
        let process = Process()
        process.executableURL = bundle.appending(path: "Contents/MacOS/LyricsAdapter")
        process.arguments = ["--user-data-dir=" + root.appending(path: "profile").path,
                             verifyOnly ? "--verify-handoff" : "--import-accounts"]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": manager.homeDirectoryForCurrentUser.path,
                               "TMPDIR": root.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
        }
        var data = Data()
        defer { data.resetBytes(in: data.indices) }
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= 128 * 1024 * 1024 else { throw PluginError.oversized }
            data.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PluginError.unavailable }
        return try JSONDecoder().decode(ElectronAccounts.self, from: data)
    }

    private func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PluginError.invalidPackage }
    }
}
