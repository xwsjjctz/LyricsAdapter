// SPDX-License-Identifier: GPL-3.0-only
// Native port of electron/services/plugins/musicPluginCatalog.ts.
import Foundation

enum OfficialPluginKind: String, Codable, Sendable {
    case musicSource = "music.source"
    case lyricsTranslation = "lyrics.translation"
}

struct OfficialPluginEntry: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let kind: OfficialPluginKind
    let version: String?
    let description: String?
    let downloadURL: URL?
    let sha256: String?

    var isAvailable: Bool { downloadURL != nil }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.lowercased()
        return id.lowercased().contains(needle)
            || name.lowercased().contains(needle)
            || (description?.lowercased().contains(needle) ?? false)
            || kind.rawValue.lowercased().contains(needle)
    }
}

enum PluginCatalogError: LocalizedError, Equatable {
    case invalidCatalog
    case invalidEntry
    case downloadFailed
    case oversized
    case checksumMismatch
    case unreleased
    case unknownPlugin

    var errorDescription: String? {
        let english = L10n.resolvedLanguage() == .en
        switch self {
        case .invalidCatalog:
            return english ? "Official plugin catalog format is invalid." : "官方插件目录格式无效。"
        case .invalidEntry:
            return english ? "Official plugin catalog contains an invalid entry." : "官方插件目录包含无效条目。"
        case .downloadFailed:
            return english ? "Failed to download the plugin package." : "插件安装包下载失败。"
        case .oversized:
            return english ? "Plugin catalog or package exceeds the size limit." : "插件目录或安装包超过大小限制。"
        case .checksumMismatch:
            return english ? "Downloaded plugin checksum does not match the catalog." : "下载的插件校验和与官方目录不符。"
        case .unreleased:
            return english
                ? "This plugin has not been released yet. Please try again later or install a local package."
                : "该插件尚未发布安装包，请稍后重试或安装本地插件。"
        case .unknownPlugin:
            return english ? "Unknown official plugin." : "未知的官方插件。"
        }
    }
}

private struct OfficialPluginDownload: Sendable {
    let id: String
    let version: String
    let url: URL
    let sha256: String?
    let name: String?
    let kind: OfficialPluginKind?
    let description: String?
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case digest
        }
    }

    let assets: [Asset]
    let tagName: String?

    enum CodingKeys: String, CodingKey {
        case assets
        case tagName = "tag_name"
    }
}

/// Only the official catalog can supply downloadable executable packages, each pinned by its SHA-256.
actor OfficialPluginCatalog {
    typealias Fetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let shared = OfficialPluginCatalog()
    static let owner = "xwsjjctz"
    static let repository = "\(owner)/LyricsAdapter-Music-Plugins"
    static let packageDirectory = "https://raw.githubusercontent.com/\(repository)/main/packages/"
    static let catalogLimit = 512 * 1024
    static let packageLimit = 24 * 1024 * 1024
    static let catalogTimeout: TimeInterval = 30
    static let packageTimeout: TimeInterval = 60
    static let maxAttempts = 3

    static let builtInSources: [(id: String, name: String, kind: OfficialPluginKind)] = [
        ("qq", "QQ 音乐", .musicSource),
        ("netease", "网易云音乐", .musicSource)
    ]

    static var builtInEntries: [OfficialPluginEntry] {
        builtInSources.map {
            OfficialPluginEntry(
                id: $0.id,
                name: $0.name,
                kind: $0.kind,
                version: nil,
                description: nil,
                downloadURL: nil,
                sha256: nil
            )
        }
    }

    private static let versionPattern = #"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?\z"#
    private static let sha256Pattern = #"^[a-f0-9]{64}\z"#
    private static let segmentPattern = #"^[A-Za-z0-9_.-]+\z"#
    private static let maxCatalogPlugins = 100
    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    private static let catalogV2URL = URL(string: "\(packageDirectory)catalog.v2.json")!
    private static let catalogV1URL = URL(string: "\(packageDirectory)catalog.json")!

    private static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = catalogTimeout
        config.timeoutIntervalForResource = packageTimeout
        return URLSession(configuration: config)
    }()

    static let defaultFetch: Fetcher = { request in
        try await defaultSession.data(for: request)
    }

    private let fetcher: Fetcher
    private let retryDelay: TimeInterval

    init(fetcher: @escaping Fetcher = OfficialPluginCatalog.defaultFetch, retryDelay: TimeInterval = 1.0) {
        self.fetcher = fetcher
        self.retryDelay = retryDelay
    }

    /// QQ and NetEase first (marked unreleased when absent), then additional v2 catalog entries in catalog order.
    func list() async throws -> [OfficialPluginEntry] {
        let downloads = try await fetchDownloads()
        let builtIn = Self.builtInSources.map { source in
            let download = downloads.first { $0.id == source.id }
            return OfficialPluginEntry(
                id: source.id,
                name: source.name,
                kind: source.kind,
                version: download?.version,
                description: download?.description,
                downloadURL: download?.url,
                sha256: download?.sha256
            )
        }
        let builtInIDs = Set(Self.builtInSources.map(\.id))
        let others = downloads.compactMap { download -> OfficialPluginEntry? in
            guard let name = download.name,
                  let kind = download.kind,
                  !builtInIDs.contains(download.id) else {
                return nil
            }
            return OfficialPluginEntry(
                id: download.id,
                name: name,
                kind: kind,
                version: download.version,
                description: download.description,
                downloadURL: download.url,
                sha256: download.sha256
            )
        }
        return builtIn + others
    }

    /// Downloads the verified package into a unique temporary `.laplugin` file. The caller owns cleanup.
    func downloadPackage(_ entry: OfficialPluginEntry) async throws -> URL {
        guard PluginManifest.validID(entry.id) else { throw PluginCatalogError.unknownPlugin }
        guard let url = entry.downloadURL else { throw PluginCatalogError.unreleased }
        guard let bytes = try await read(url, limit: Self.packageLimit, timeout: Self.packageTimeout) else {
            throw PluginCatalogError.downloadFailed
        }
        if let expectedSHA256 = entry.sha256 {
            let actualSHA256 = PluginPackage.digest(bytes)
            guard expectedSHA256 == actualSHA256 else {
                throw PluginCatalogError.checksumMismatch
            }
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "\(entry.id)-\(UUID().uuidString).laplugin")
        guard FileManager.default.createFile(
            atPath: tempURL.path,
            contents: bytes,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw PluginCatalogError.downloadFailed
        }
        return tempURL
    }

    private func fetchDownloads() async throws -> [OfficialPluginDownload] {
        // Only a missing (HTTP 404) v2 catalog falls back; an invalid one is an error, never a silent downgrade.
        if let v2 = try await read(Self.catalogV2URL, limit: Self.catalogLimit, timeout: Self.catalogTimeout) {
            return try Self.parseCatalogV2(v2)
        }
        if let v1 = try await read(Self.catalogV1URL, limit: Self.catalogLimit, timeout: Self.catalogTimeout) {
            return try Self.parseCatalogV1(v1)
        }
        guard let release = try await fetchLatestRelease() else {
            return []
        }
        return try Self.parseReleaseDownloads(release)
    }

    private func fetchLatestRelease() async throws -> GitHubRelease? {
        guard let bytes = try await read(
            Self.latestReleaseURL,
            limit: Self.catalogLimit,
            timeout: Self.catalogTimeout,
            headers: ["Accept": "application/vnd.github+json"]
        ) else {
            return nil
        }
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: bytes) else {
            throw PluginCatalogError.invalidCatalog
        }
        return release
    }

    private func read(
        _ url: URL,
        limit: Int,
        timeout: TimeInterval,
        headers: [String: String] = [:]
    ) async throws -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await fetcher(request)
                guard let http = response as? HTTPURLResponse else {
                    throw PluginCatalogError.downloadFailed
                }
                if http.statusCode == 404 {
                    return nil
                }
                guard (200...299).contains(http.statusCode) else {
                    throw PluginCatalogError.downloadFailed
                }
                if let contentLength = http.value(forHTTPHeaderField: "Content-Length")
                    .flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }),
                   contentLength > Int64(limit) {
                    throw PluginCatalogError.oversized
                }
                if http.expectedContentLength > Int64(limit) {
                    throw PluginCatalogError.oversized
                }
                guard data.count <= limit else {
                    throw PluginCatalogError.oversized
                }
                guard !data.isEmpty else {
                    throw PluginCatalogError.downloadFailed
                }
                return data
            } catch let error as PluginCatalogError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard attempt < Self.maxAttempts, Self.isTransient(error) else {
                    throw error
                }
                let delay = retryDelay * Double(attempt)
                attempt += 1
                if delay > 0 {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .networkConnectionLost,
             .dnsLookupFailed,
             .notConnectedToInternet,
             .secureConnectionFailed,
             .cannotLoadFromNetwork,
             .resourceUnavailable:
            return true
        default:
            return false
        }
    }

    private static func parseCatalogV2(_ bytes: Data) throws -> [OfficialPluginDownload] {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              isExactInt(root["apiVersion"], equals: 2),
              let plugins = root["plugins"] as? [Any],
              plugins.count <= maxCatalogPlugins else {
            throw PluginCatalogError.invalidCatalog
        }
        var seen = Set<String>()
        return try plugins.map { raw in
            guard let item = raw as? [String: Any],
                  let id = item["id"] as? String,
                  PluginManifest.validID(id),
                  seen.insert(id).inserted,
                  let name = validText(item["name"], limit: 100),
                  let kindRaw = item["kind"] as? String,
                  let kind = OfficialPluginKind(rawValue: kindRaw),
                  let version = item["version"] as? String,
                  matchesRegex(version, pattern: versionPattern),
                  let sha256 = item["sha256"] as? String,
                  matchesRegex(sha256, pattern: sha256Pattern) else {
                throw PluginCatalogError.invalidEntry
            }
            let description: String?
            if let rawDescription = item["description"] {
                guard let parsed = validText(rawDescription, limit: 500) else {
                    throw PluginCatalogError.invalidEntry
                }
                description = parsed
            } else {
                description = nil
            }
            let packageURL = try v2PackageURL(id: id, file: item["file"], url: item["url"])
            return OfficialPluginDownload(
                id: id,
                version: version,
                url: packageURL,
                sha256: sha256,
                name: name,
                kind: kind,
                description: description
            )
        }
    }

    private static func parseCatalogV1(_ bytes: Data) throws -> [OfficialPluginDownload] {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              isExactInt(root["apiVersion"], equals: 1),
              let plugins = root["plugins"] as? [Any] else {
            throw PluginCatalogError.invalidCatalog
        }
        let builtInIDs = Set(builtInSources.map(\.id))
        var seen = Set<String>()
        return try plugins.map { raw in
            guard let item = raw as? [String: Any],
                  let id = item["id"] as? String,
                  builtInIDs.contains(id),
                  seen.insert(id).inserted,
                  let version = item["version"] as? String,
                  matchesRegex(version, pattern: versionPattern),
                  let file = item["file"] as? String,
                  file == "\(id).laplugin",
                  let sha256 = item["sha256"] as? String,
                  matchesRegex(sha256, pattern: sha256Pattern),
                  let url = URL(string: "\(packageDirectory)\(file)") else {
                throw PluginCatalogError.invalidEntry
            }
            return OfficialPluginDownload(
                id: id,
                version: version,
                url: url,
                sha256: sha256,
                name: nil,
                kind: nil,
                description: nil
            )
        }
    }

    private static func parseReleaseDownloads(_ release: GitHubRelease) throws -> [OfficialPluginDownload] {
        let prefix = "/\(repository)/releases/download/"
        let version: String
        if let rawTag = release.tagName, !rawTag.isEmpty {
            let stripped = rawTag.hasPrefix("v") ? String(rawTag.dropFirst()) : rawTag
            version = stripped.isEmpty ? "latest" : stripped
        } else {
            version = "latest"
        }
        return try builtInSources.compactMap { source in
            guard let asset = release.assets.first(where: { $0.name == "\(source.id).laplugin" }) else {
                return nil
            }
            guard let components = URLComponents(string: asset.browserDownloadURL),
                  components.scheme == "https",
                  components.host == "github.com",
                  components.port == nil,
                  components.user == nil,
                  components.password == nil,
                  components.query == nil,
                  components.fragment == nil,
                  components.percentEncodedPath.hasPrefix(prefix),
                  let url = components.url else {
                throw PluginCatalogError.invalidEntry
            }
            let sha256: String?
            if let digest = asset.digest, !digest.isEmpty {
                sha256 = digest.hasPrefix("sha256:")
                    ? String(digest.dropFirst("sha256:".count))
                    : digest
            } else {
                sha256 = nil
            }
            return OfficialPluginDownload(
                id: source.id,
                version: version,
                url: url,
                sha256: sha256,
                name: nil,
                kind: nil,
                description: nil
            )
        }
    }

    /// A v2 package lives next to the catalog (`file`) or in a GitHub Release of a repository
    /// owned by the official account (`url`); either way the catalog pins its SHA-256.
    private static func v2PackageURL(id: String, file: Any?, url: Any?) throws -> URL {
        if let fileValue = file, url == nil {
            guard let filename = fileValue as? String,
                  filename == "\(id).laplugin",
                  let packageURL = URL(string: "\(packageDirectory)\(filename)") else {
                throw PluginCatalogError.invalidEntry
            }
            return packageURL
        }
        if file == nil, let rawURL = url as? String {
            guard let components = URLComponents(string: rawURL),
                  components.scheme == "https",
                  components.host == "github.com",
                  components.port == nil,
                  components.user == nil,
                  components.password == nil,
                  components.query == nil,
                  components.fragment == nil else {
                throw PluginCatalogError.invalidEntry
            }
            let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 7,
                  parts[0].isEmpty,
                  parts[1] == owner,
                  isValidSegment(String(parts[2])),
                  parts[3] == "releases",
                  parts[4] == "download",
                  isValidSegment(String(parts[5])),
                  parts[6] == "\(id).laplugin",
                  let validated = components.url else {
                throw PluginCatalogError.invalidEntry
            }
            return validated
        }
        throw PluginCatalogError.invalidEntry
    }

    private static func isValidSegment(_ segment: String) -> Bool {
        segment != "." && segment != ".." && matchesRegex(segment, pattern: segmentPattern)
    }

    private static func validText(_ value: Any?, limit: Int) -> String? {
        guard let string = value as? String,
              !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              string.utf16.count <= limit else {
            return nil
        }
        return string
    }

    private static func isExactInt(_ value: Any?, equals target: Int) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return false
        }
        return number.doubleValue == Double(target) && number.intValue == target
    }

    private static func matchesRegex(_ value: String, pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}
