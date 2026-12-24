// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI

// Same validation and precedence as src/shared/pluginUpdate.ts. Keep digits as
// strings: valid identifiers aren't limited to the range of a machine integer.
struct NativeUpdateVersion: Comparable {
    private let core: [Substring]
    private let prerelease: [Substring]
    var isPrerelease: Bool { !prerelease.isEmpty }

    init?(_ value: String) {
        guard value.utf8.count <= 128, value.utf8.allSatisfy({ $0 < 128 }),
              let match = value.wholeMatch(of: #/(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/#)
        else { return nil }
        core = [match.1, match.2, match.3]
        prerelease = match.4?.split(separator: ".") ?? []
        guard !prerelease.contains(where: { $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber) })
        else { return nil }
    }

    private static func precedes(_ a: Substring, _ b: Substring) -> Bool {
        let numeric = a.allSatisfy(\.isNumber)
        if numeric != b.allSatisfy(\.isNumber) { return numeric }
        if numeric && a.count != b.count { return a.count < b.count }
        return a < b
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.core != rhs.core { return lhs.core.lexicographicallyPrecedes(rhs.core, by: precedes) }
        if lhs.isPrerelease != rhs.isPrerelease { return lhs.isPrerelease }
        return lhs.prerelease.lexicographicallyPrecedes(rhs.prerelease, by: precedes)
    }
}

struct NativeUpdates {
    enum Architecture: String {
        case arm64, x64
        #if arch(arm64)
        static let current = Self.arm64
        #elseif arch(x86_64)
        static let current = Self.x64
        #endif
    }

    struct Update: Equatable {
        let version: String
        let assetName: String
        let releaseURL: URL
    }

    // Ignore malformed individual entries without losing other releases or assets.
    private struct Entry<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Entry<Asset>]
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
    }

    private static let repository = "xwsjjctz/LyricsAdapter"
    let currentVersion: String
    let architecture: Architecture
    private let current: NativeUpdateVersion

    init?(currentVersion: String, architecture: Architecture = .current) {
        guard let current = NativeUpdateVersion(currentVersion) else { return nil }
        self.currentVersion = currentVersion
        self.architecture = architecture
        self.current = current
    }

    func check(load: (URLRequest) async throws -> (Data, URLResponse) = fetchReleases) async throws -> Update? {
        let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases?per_page=30")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LyricsAdapter-SwiftUI", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse, http.url == url, (200..<300).contains(http.statusCode)
        else { throw URLError(.badServerResponse) }
        return try latest(in: data)
    }

    func latest(in data: Data) throws -> Update? {
        let releases = try JSONDecoder().decode([Entry<Release>].self, from: data)
        // Match electron/services/manualAppUpdate.ts, including the v0.* channel.
        let allowPrerelease = currentVersion.hasPrefix("0.") || currentVersion.contains("-")
        var best = current
        var result: Update?
        for entry in releases {
            guard let release = entry.value, !release.draft else { continue }
            let tag = release.tag_name
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard let candidate = NativeUpdateVersion(version), candidate > best,
                  allowPrerelease || (!release.prerelease && !candidate.isPrerelease) else { continue }

            let names = [architecture.rawValue, "universal"].map { "LyricsAdapter-SwiftUI-\(version)-mac-\($0).dmg" }
            guard let name = names.first(where: { name in
                release.assets.contains { $0.value?.state == "uploaded" && $0.value?.name.utf8.elementsEqual(name.utf8) == true }
            }) else { continue }

            // Validated SemVer leaves only '+' to escape. Never consume URLs from the feed.
            let escaped = tag.replacingOccurrences(of: "+", with: "%2B")
            guard let page = URL(string: "https://github.com/\(Self.repository)/releases/tag/\(escaped)#assets") else { continue }
            best = candidate
            result = Update(version: version, assetName: name, releaseURL: page)
        }
        return result
    }

    private static func fetchReleases(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: ReleaseDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    private final class ReleaseDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }
    }
}

struct NativeUpdatesView: View {
    private let updates: NativeUpdates?
    @State private var pending: Task<Void, Never>?
    @State private var result: Result<NativeUpdates.Update?, Error>?

    init(currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        updates = currentVersion.flatMap { NativeUpdates(currentVersion: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("软件更新", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                if let updates {
                    Text("SwiftUI \(updates.currentVersion) · \(updates.architecture.rawValue)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if pending != nil { ProgressView().controlSize(.small) }
                Button("检查更新", action: check).disabled(updates == nil || pending != nil)
            }
            if updates == nil {
                Text("无法读取版本号，请从应用包运行。").foregroundStyle(.secondary)
            } else if pending == nil {
                switch result {
                case .none:
                    Text("手动检查 GitHub 发布的原生版本，不会自动下载或安装。").foregroundStyle(.secondary)
                case .success(.none):
                    Text("未找到适用于此 Mac 的更高版本 SwiftUI 安装包。").foregroundStyle(.secondary)
                case .success(.some(let update)):
                    Text("发现 SwiftUI \(update.version)，请在发布页选择原生安装包：")
                    Text(update.assetName).font(.callout.monospaced()).textSelection(.enabled)
                    Link("在 GitHub 查看发布页", destination: update.releaseURL)
                case .failure:
                    Text("无法获取 GitHub 发布信息，请检查网络或稍后重试。").foregroundStyle(.secondary)
                }
            }
        }
        .onDisappear {
            pending?.cancel()
            pending = nil
        }
    }

    private func check() {
        guard let updates, pending == nil else { return }
        pending = Task {
            let outcome: Result<NativeUpdates.Update?, Error>
            do { outcome = .success(try await updates.check()) }
            catch { outcome = .failure(error) }
            guard !Task.isCancelled else { return }
            result = outcome
            pending = nil
        }
    }
}
