// SPDX-License-Identifier: GPL-3.0-only
// Native subset of src/shared/musicPlugin.ts and src/shared/onlineMusic.ts.
import Foundation

// The two original sources shipped before the playlists capability was declared.
private func supportsPlaylists(id: String, capabilities: [String]) -> Bool {
    id == "qq" || id == "netease" || capabilities.contains("playlists")
}

public struct PluginInfo: Identifiable, Sendable {
    public let id, name, version: String
    public let enabled: Bool
    public let requiresCookie: Bool
    public let hasCookie: Bool
    public let capabilities: [String]
    public let unavailableReason: String?
    public let isPlatform: Bool
    public let isMusicSource: Bool
    public let supportsQRLogin: Bool
    public let configurationFields: [PluginConfigField]
    var canLoadPlaylists: Bool {
        enabled && isMusicSource && hasCookie && unavailableReason == nil &&
            supportsPlaylists(id: id, capabilities: capabilities)
    }
    public var canSearch: Bool { enabled && unavailableReason == nil && capabilities.contains("search") }
    public var canStream: Bool { enabled && unavailableReason == nil && capabilities.contains("stream") }
    public var canFetchLyrics: Bool { enabled && unavailableReason == nil && capabilities.contains("lyrics") }
}

public struct PluginQRStartResult: Sendable {
    public let qrcodeDataURL: String
    public let sessionKey: String
}

public struct PluginQRPollResult: Sendable {
    public let status: String
    public let message: String?
    public let cookie: String?
    public let credentialJSON: String?
}

private struct PluginActionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

public enum PluginQuality: String, Codable, Sendable {
    case k128 = "128", k320 = "320", flac, m4a
}

public struct PluginSong: Decodable, Sendable {
    public struct Singer: Decodable, Sendable {
        public let name: String
        public let mid: String?
    }

    public let songmid, songname: String
    public let singer: [Singer]
    public let albumname, albummid, mediaMid: String?
    public let interval: TimeInterval?
    private let coverUrl, coverUrlFullSize: String?

    public var coverURL: URL? {
        [coverUrlFullSize, coverUrl].compactMap { $0 }.compactMap(URL.init(string:)).first(where: validPluginURL)
    }
}

private func validPluginURL(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
}

/// Metadata only. The caller owns playback, range requests and cancellation; no URL is fetched here.
public struct PluginStream: Decodable, Sendable {
    public let url: URL
    public let bitrate: String
    public let quality: PluginQuality
    public let headers: [String: String]

    fileprivate func isValid(allowCookie: Bool) -> Bool {
        var allowed = ["referer", "user-agent", "origin", "accept", "accept-language"]
        if allowCookie { allowed.append("cookie") }
        return validPluginURL(url) && !bitrate.isEmpty &&
            Set(headers.keys.map { $0.lowercased() }).count == headers.count &&
            headers.allSatisfy { key, value in
                allowed.contains(key.lowercased()) && value.utf8.count <= 4096 &&
                value.utf8.allSatisfy { (32...126).contains($0) }
            }
    }
}

/// Raw CaptionFile fields. A provider returning null has no lyrics for this song.
public struct PluginLyrics: Sendable {
    public let fields: [String: String]
}

public struct PluginCookieValidation: Decodable, Sendable {
    public let valid: Bool
    public let message: String?
}

private struct OnlineLyricsResult: Decodable {
    let lyrics: String
    let wordLyrics, wordLyricsFormat: String?
}

struct PluginPreview: Sendable {
    let manifest: PluginManifest
    let packageDigest: String
    let replacing: Bool
}

struct PluginPlaylist: Decodable, Sendable {
    let id: String
    let name: String
    let songCount: Int
    private let coverUrl: String?

    var coverURL: URL? {
        guard let url = coverUrl.flatMap({ URL(string: $0) }), validPluginURL(url) else { return nil }
        return url
    }
}

public actor PluginService {
    static let playlistsChanged = Notification.Name("LyricsAdapter.pluginPlaylistsChanged")

    private func notifyPlaylistsChanged() {
        NotificationCenter.default.post(name: Self.playlistsChanged, object: self)
    }

    public static let shared = PluginService()
    private let store: PluginStore
    private let secretStorage: any PluginSecretStorage
    private let settingsStorage: PluginSettingsStorage
    private let runtime: PluginJSCRuntime
    private let timeout: TimeInterval
    private var activeCalls = 0

    init(directory: URL = .applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUI/Plugins"),
         secretStorage: any PluginSecretStorage = KeychainPluginSecrets(),
         urlSession: URLSession = PluginJSCRuntime.makeDefaultSession(),
         timeout: TimeInterval = 30) {
        store = PluginStore(directory: directory)
        self.secretStorage = secretStorage
        settingsStorage = PluginSettingsStorage(pluginsDirectory: directory)
        runtime = PluginJSCRuntime(
            pluginsDirectory: directory,
            secretStorage: secretStorage,
            urlSession: urlSession
        )
        self.timeout = timeout
    }

    public func list() throws -> [PluginInfo] {
        try store.approvals().map { id, approval in
            do {
                let manifest = try store.load(id, approved: approval).manifest
                let blocked = manifest.blocked
                let hasCookie = !secretStorage.readSecret(pluginID: id, name: "cookie").isEmpty
                let isMusicSource = !manifest.isPlatform || manifest.providerTypes.contains("music.source")
                return PluginInfo(id: id, name: manifest.name, version: manifest.version, enabled: approval.enabled,
                                  requiresCookie: manifest.requiresCookie, hasCookie: hasCookie,
                                  capabilities: manifest.capabilities, unavailableReason: blocked?.localizedDescription,
                                  isPlatform: manifest.isPlatform, isMusicSource: isMusicSource,
                                  supportsQRLogin: id == "qq" || id == "netease",
                                  configurationFields: manifest.configurationFields)
            } catch {
                // Never fall back to unknown code; keep damaged installations removable.
                return PluginInfo(id: id, name: id, version: "", enabled: false,
                                  requiresCookie: false, hasCookie: false, capabilities: [],
                                  unavailableReason: error.localizedDescription,
                                  isPlatform: false, isMusicSource: false,
                                  supportsQRLogin: false, configurationFields: [])
            }
        }.sorted { $0.id < $1.id }
    }

    func importedLibraries() throws -> [String: ElectronQueues] {
        try store.importedLibraries()
    }

    func importIfAbsent(_ item: ElectronAccounts.Plugin, enablePrevious: Bool) throws -> Bool {
        let package = try PluginPackage(importing: item)
        let id = package.manifest.id
        guard try store.approvals()[id] == nil else { return false }
        let prefix = "plugin:\(id):"
        let secretFields = package.manifest.configurationFields.filter { $0.format == "secret" }
        var settings: [String: String] = [:]
        for (key, value) in item.settings {
            guard key.hasPrefix(prefix) else { throw PluginError.invalidRequest }
            let local = String(key.dropFirst(prefix.count))
            guard local.hasPrefix("configuration:") || local.hasPrefix("storage:"),
                  !secretFields.contains(where: { local == "configuration:" + $0.key }) else {
                throw PluginError.invalidRequest
            }
            settings[local] = value
        }
        let secrets = item.secrets.filter { !$0.value.isEmpty }
        guard secrets.keys.allSatisfy(PluginManifest.validID),
              !package.manifest.isPlatform || package.manifest.allowsSecrets || secrets.isEmpty else {
            throw PluginError.invalidRequest
        }
        guard try secretStorage.importIfAbsent(pluginID: id, entries: secrets) else { return false }
        do {
            try store.install(package, replacing: nil, importedSettings: settings,
                              enableImported: enablePrevious && item.wasEnabled, library: item.library)
        } catch {
            secretStorage.writeSecrets(pluginID: id, entries: secrets.mapValues { _ in "" })
            throw error
        }
        notifyPlaylistsChanged()
        return true
    }

    func install(from url: URL, confirm: @MainActor @Sendable (PluginPreview) -> Bool) async throws {
        let package = try PluginPackage(url: url)
        let id = package.manifest.id
        let previous = try store.approvals()[id]
        let preview = PluginPreview(manifest: package.manifest, packageDigest: package.packageDigest,
                                    replacing: previous != nil)
        guard await confirm(preview) else { return }
        try Task.checkCancellation()
        try store.install(package, replacing: previous)
        await runtime.invalidate(pluginID: id)
        notifyPlaylistsChanged()
    }

    func setEnabled(_ enabled: Bool, for id: String) async throws {
        if !enabled { await runtime.invalidate(pluginID: id) }
        try store.setEnabled(enabled, for: id)
        notifyPlaylistsChanged()
    }

    func uninstall(_ id: String) async throws {
        await runtime.invalidate(pluginID: id)
        secretStorage.writeSecrets(pluginID: id, entries: ["cookie": ""])
        try store.uninstall(id)
        notifyPlaylistsChanged()
    }

    public func readCookie(pluginID: String) -> String {
        secretStorage.readSecret(pluginID: pluginID, name: "cookie")
    }

    public func validateCookie(pluginID: String, cookie: String) async throws -> PluginCookieValidation {
        try await call(pluginID, method: "validateCookie", args: [cookie], requiresCapability: false)
    }

    public func saveCookie(pluginID: String, cookie: String) async {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries = ["cookie": trimmed]
        if pluginID == "qq" && trimmed != secretStorage.readSecret(pluginID: pluginID, name: "cookie") {
            entries["credential"] = ""
        }
        secretStorage.writeSecrets(pluginID: pluginID, entries: entries)
        await runtime.invalidate(pluginID: pluginID)
        notifyPlaylistsChanged()
    }

    public func invoke(pluginID: String, action: String, args: [Any] = []) async throws -> [String: Any] {
        guard let approval = try store.approvals()[pluginID] else { throw PluginError.unavailable }
        guard approval.enabled else { throw PluginError.disabled }
        guard activeCalls < 4 else { throw PluginError.busy }
        let (manifest, code) = try store.load(pluginID, approved: approval)
        if let blocked = manifest.blocked { throw blocked }
        try Task.checkCancellation()
        activeCalls += 1
        defer { activeCalls -= 1 }
        let data = try await runtime.call(
            pluginID: pluginID,
            main: manifest.main,
            code: code,
            codeDigest: approval.codeDigest,
            method: "invoke",
            args: [action, args],
            timeout: timeout,
            manifest: manifest
        )
        try Task.checkCancellation()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PluginError.invalidResult
        }
        return object
    }

    public func startQRLogin(pluginID: String) async throws -> PluginQRStartResult {
        switch pluginID {
        case "qq":
            let result = try await invoke(pluginID: pluginID, action: "qq-login-qr-start")
            guard result["success"] as? Bool == true,
                  let token = result["token"] as? String, !token.isEmpty,
                  let qrcode = result["qrcode"] as? String, !qrcode.isEmpty else {
                let message = (result["error"] as? String) ?? "获取 QQ 二维码失败"
                throw PluginActionError(message: message)
            }
            return PluginQRStartResult(qrcodeDataURL: qrcode, sessionKey: token)

        case "netease":
            let keyResult = try await invoke(pluginID: pluginID, action: "netease-qr-key")
            guard keyResult["success"] as? Bool == true,
                  let unikey = keyResult["unikey"] as? String, !unikey.isEmpty else {
                let message = (keyResult["error"] as? String) ?? "获取网易云二维码失败"
                throw PluginActionError(message: message)
            }
            let qrResult = try await invoke(pluginID: pluginID, action: "netease-qr-create", args: [unikey])
            guard qrResult["success"] as? Bool == true,
                  let qrcode = qrResult["qrcode"] as? String, !qrcode.isEmpty else {
                let message = (qrResult["error"] as? String) ?? "渲染网易云二维码失败"
                throw PluginActionError(message: message)
            }
            return PluginQRStartResult(qrcodeDataURL: qrcode, sessionKey: unikey)

        default:
            throw PluginError.unsupported
        }
    }

    public func pollQRLogin(pluginID: String, sessionKey: String) async throws -> PluginQRPollResult {
        switch pluginID {
        case "qq":
            let result = try await invoke(pluginID: pluginID, action: "qq-login-qr-poll", args: [sessionKey])
            guard result["success"] as? Bool == true,
                  let rawStatus = result["status"] as? String else {
                let message = (result["error"] as? String) ?? (result["msg"] as? String)
                return PluginQRPollResult(status: "error", message: message, cookie: nil, credentialJSON: nil)
            }
            let msg = result["msg"] as? String
            var status: String
            switch rawStatus {
            case "waiting", "confirming", "done", "expired":
                status = rawStatus
            case "error":
                if let msg, msg.range(of: #"invalid|token"#, options: [.regularExpression, .caseInsensitive]) != nil {
                    status = "expired"
                } else {
                    status = "error"
                }
            default:
                status = "error"
            }
            let rawCookie = (result["cookie"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cookie = (rawCookie?.isEmpty == false) ? rawCookie : nil
            let credentialJSON: String? = {
                guard let credential = result["credential"] else { return nil }
                if let string = credential as? String {
                    return string.isEmpty ? nil : string
                }
                guard JSONSerialization.isValidJSONObject(credential),
                      let data = try? JSONSerialization.data(withJSONObject: credential) else {
                    return nil
                }
                return String(data: data, encoding: .utf8)
            }()
            if status == "done", let cookie {
                var entries = ["cookie": cookie]
                entries["credential"] = credentialJSON ?? ""
                secretStorage.writeSecrets(pluginID: pluginID, entries: entries)
                await runtime.invalidate(pluginID: pluginID)
                notifyPlaylistsChanged()
            }
            return PluginQRPollResult(status: status, message: msg, cookie: cookie, credentialJSON: credentialJSON)

        case "netease":
            let result = try await invoke(pluginID: pluginID, action: "netease-qr-check", args: [sessionKey])
            guard result["success"] as? Bool == true else {
                let message = (result["error"] as? String) ?? (result["message"] as? String)
                return PluginQRPollResult(status: "error", message: message, cookie: nil, credentialJSON: nil)
            }
            let code = (result["code"] as? Int) ?? (result["code"] as? NSNumber)?.intValue
            let message = (result["message"] as? String) ?? (result["error"] as? String)
            let rawCookie = (result["cookie"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cookie = (rawCookie?.isEmpty == false) ? rawCookie : nil
            switch code {
            case 800:
                return PluginQRPollResult(status: "expired", message: message, cookie: nil, credentialJSON: nil)
            case 801:
                return PluginQRPollResult(status: "waiting", message: message, cookie: nil, credentialJSON: nil)
            case 802:
                return PluginQRPollResult(status: "confirming", message: message, cookie: nil, credentialJSON: nil)
            case 803:
                if let cookie {
                    secretStorage.writeSecrets(pluginID: pluginID, entries: ["cookie": cookie])
                    await runtime.invalidate(pluginID: pluginID)
                    notifyPlaylistsChanged()
                }
                return PluginQRPollResult(status: "done", message: message, cookie: cookie, credentialJSON: nil)
            default:
                return PluginQRPollResult(status: "error", message: message, cookie: nil, credentialJSON: nil)
            }

        default:
            throw PluginError.unsupported
        }
    }

    public func configurationValues(pluginID: String) -> [String: String] {
        guard let approval = try? store.approvals()[pluginID],
              let (manifest, _) = try? store.load(pluginID, approved: approval) else {
            return [:]
        }
        var result: [String: String] = [:]
        for field in manifest.configurationFields where field.format != "secret" {
            let stored = settingsStorage.readSetting(pluginID: pluginID, key: "configuration:\(field.key)")
            if let stored, let decoded = Self.decodeConfigJSON(stored, field: field) {
                result[field.key] = decoded
            } else if let defaultValue = Self.defaultConfigString(for: field) {
                result[field.key] = defaultValue
            }
        }
        return result
    }

    public func hasSecretConfiguration(pluginID: String, key: String) -> Bool {
        !secretStorage.readSecret(pluginID: pluginID, name: key).isEmpty
    }

    public func saveConfiguration(pluginID: String, values: [String: String], secrets: [String: String]) async throws {
        guard let approval = try store.approvals()[pluginID] else { throw PluginError.unavailable }
        let (manifest, _) = try store.load(pluginID, approved: approval)
        let fieldMap = Dictionary(uniqueKeysWithValues: manifest.configurationFields.map { ($0.key, $0) })

        var encodedSettings: [(String, String)] = []
        for (key, rawValue) in values {
            guard let field = fieldMap[key], field.format != "secret" else { continue }
            let json = try Self.encodeConfigJSON(rawValue, field: field)
            encodedSettings.append(("configuration:\(key)", json))
        }

        var secretEntries: [String: String] = [:]
        for (key, value) in secrets {
            guard let field = fieldMap[key], field.format == "secret" else { continue }
            guard value.utf16.count <= 65_536 else { throw PluginError.invalidRequest }
            secretEntries[key] = value
        }

        for (settingKey, json) in encodedSettings {
            settingsStorage.writeSetting(pluginID: pluginID, key: settingKey, value: json)
        }
        if !secretEntries.isEmpty {
            secretStorage.writeSecrets(pluginID: pluginID, entries: secretEntries)
        }
        await runtime.invalidate(pluginID: pluginID)
    }

    private static func defaultConfigString(for field: PluginConfigField) -> String? {
        switch field.type {
        case "boolean":
            return (field.defaultBool ?? false) ? "true" : "false"
        case "number":
            return field.defaultNumber.map(formatConfigNumber)
        default:
            return field.defaultString ?? ""
        }
    }

    private static func decodeConfigJSON(_ rawJSON: String, field: PluginConfigField) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        switch field.type {
        case "string":
            guard let value = object as? String else { return nil }
            if let options = field.enumStrings, !options.contains(value) { return nil }
            return value
        case "boolean":
            guard let number = object as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue ? "true" : "false"
        case "number":
            guard let number = object as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite else { return nil }
            if let options = field.enumNumbers, !options.contains(doubleValue) { return nil }
            return formatConfigNumber(doubleValue)
        default:
            return nil
        }
    }

    private static func encodeConfigJSON(_ rawValue: String, field: PluginConfigField) throws -> String {
        switch field.type {
        case "string":
            guard rawValue.utf16.count <= 16_384 else { throw PluginError.invalidRequest }
            if let options = field.enumStrings, !options.contains(rawValue) {
                throw PluginError.invalidRequest
            }
            if field.format == "endpoint", !rawValue.isEmpty {
                guard Self.isValidEndpointURL(rawValue) else {
                    throw PluginActionError(message: "端点地址无效，请使用 HTTPS 地址或本机 localhost HTTP 地址。")
                }
            }
            let data = try JSONEncoder().encode(rawValue)
            guard let json = String(data: data, encoding: .utf8) else { throw PluginError.invalidRequest }
            return json
        case "boolean":
            switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return "true"
            case "false": return "false"
            default: throw PluginError.invalidRequest
            }
        case "number":
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let doubleValue = Double(trimmed), doubleValue.isFinite else {
                throw PluginActionError(message: "「\(field.title)」需要输入有效的数字。")
            }
            if let options = field.enumNumbers, !options.contains(doubleValue) {
                throw PluginError.invalidRequest
            }
            if doubleValue.truncatingRemainder(dividingBy: 1) == 0, abs(doubleValue) <= 9_007_199_254_740_992 {
                return String(Int64(doubleValue))
            }
            let data = try JSONEncoder().encode(doubleValue)
            guard let json = String(data: data, encoding: .utf8) else { throw PluginError.invalidRequest }
            return json
        default:
            throw PluginError.invalidRequest
        }
    }

    private static func isValidEndpointURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]")
    }

    private static func formatConfigNumber(_ value: Double) -> String {
        if value.isFinite, value.truncatingRemainder(dividingBy: 1) == 0, abs(value) <= 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        return String(value)
    }

    public func search(pluginID: String, query: String, limit: Int = 20) async throws -> [PluginSong] {
        guard (1...100).contains(limit), !query.isEmpty, query.utf8.count <= 4096 else { throw PluginError.invalidRequest }
        let songs: [PluginSong] = try await call(pluginID, method: "search", args: [query, limit])
        return try checkedSongs(songs, limit: limit)
    }

    func playlists(pluginID: String) async throws -> [PluginPlaylist] {
        let lists: [PluginPlaylist] = try await call(pluginID, method: "getPlaylists", args: [])
        var seen = Set<String>()
        return lists.filter {
            !$0.id.isEmpty && $0.id.utf8.count <= 4096 && !$0.name.isEmpty &&
                $0.songCount >= 0 && seen.insert($0.id).inserted
        }
    }

    func playlistSongs(_ id: ProviderPlaylistID, count: Int) async throws -> [PluginSong] {
        let limit = 30
        var songs = [PluginSong]()
        var seen = Set<String>()
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let page: [PluginSong] = try await call(id.pluginID, method: "getPlaylistSongs",
                                                    args: [id.playlistID, offset, limit])
            let added = try checkedSongs(page, limit: limit).filter { seen.insert($0.songmid).inserted }
            guard !added.isEmpty else { break }
            songs += added
            offset += page.count
            if page.count < limit { break }
        } while offset < count
        return songs
    }

    private func checkedSongs(_ songs: [PluginSong], limit: Int) throws -> [PluginSong] {
        guard songs.count <= limit, songs.allSatisfy({
            !$0.songmid.isEmpty && $0.songmid.utf8.count <= 4096 && !$0.songname.isEmpty &&
            (0...Double(Int32.max)).contains($0.interval ?? 0)
        }) else { throw PluginError.invalidResult }
        return songs
    }

    public func resolveStream(pluginID: String, songmid: String, quality: PluginQuality = .k320,
                              mediaMid: String? = nil) async throws -> PluginStream {
        guard !songmid.isEmpty, songmid.utf8.count <= 4096, (mediaMid?.utf8.count ?? 0) <= 4096 else {
            throw PluginError.invalidRequest
        }
        var args = [songmid, quality.rawValue]
        if let mediaMid { args.append(mediaMid) }
        let (manifest, stream): (PluginManifest, PluginStream) = try await callWithManifest(pluginID, method: "stream", args: args)
        let hasCookie = !secretStorage.readSecret(pluginID: pluginID, name: "cookie").isEmpty
        guard stream.isValid(allowCookie: manifest.requiresCookie || hasCookie) else { throw PluginError.invalidResult }
        return stream
    }

    public func lyrics(pluginID: String, songmid: String) async throws -> PluginLyrics {
        guard !songmid.isEmpty, songmid.utf8.count <= 4096 else { throw PluginError.invalidRequest }
        let result: OnlineLyricsResult? = try await call(pluginID, method: "lyrics", args: [songmid])
        var fields: [String: String] = [:]
        if let text = result?.lyrics, !text.isEmpty { fields["LYRICS"] = text }
        // As in lrcParser.ts, keep the fallback even for an unrecognised word timing format.
        if let text = result?.wordLyrics, !text.isEmpty, let format = result?.wordLyricsFormat,
           format == "qrc" || format == "yrc" || (format == "ttml" && text.contains("<tt")) {
            fields[format.uppercased()] = text
        }
        return PluginLyrics(fields: fields)
    }

    private func call<T: Decodable>(_ id: String, method: String, args: [Any],
                                    requiresCapability: Bool = true) async throws -> T {
        let (_, value): (PluginManifest, T) = try await callWithManifest(id, method: method, args: args,
                                                                         requiresCapability: requiresCapability)
        return value
    }

    private func callWithManifest<T: Decodable>(_ id: String, method: String, args: [Any],
                                                requiresCapability: Bool = true) async throws -> (PluginManifest, T) {
        guard let approval = try store.approvals()[id] else { throw PluginError.unavailable }
        guard approval.enabled else { throw PluginError.disabled }
        guard activeCalls < 4 else { throw PluginError.busy }
        let (manifest, code) = try store.load(id, approved: approval)
        if let blocked = manifest.blocked { throw blocked }
        if requiresCapability {
            if method == "getPlaylists" || method == "getPlaylistSongs" {
                guard supportsPlaylists(id: id, capabilities: manifest.capabilities) else { throw PluginError.unsupported }
                guard !readCookie(pluginID: id).isEmpty else { throw PluginError.unavailable }
            } else if !manifest.capabilities.contains(method) {
                throw PluginError.unsupported
            }
        }
        try Task.checkCancellation()
        activeCalls += 1
        defer { activeCalls -= 1 }
        let data = try await runtime.call(
            pluginID: id,
            main: manifest.main,
            code: code,
            codeDigest: approval.codeDigest,
            method: method,
            args: args,
            timeout: timeout,
            manifest: manifest
        )
        try Task.checkCancellation()
        guard let result = try? JSONDecoder().decode(T.self, from: data) else { throw PluginError.invalidResult }
        return (manifest, result)
    }
}
