// SPDX-License-Identifier: GPL-3.0-only
// Package contract: musicPluginRegistry.ts, pluginManifest.ts, src/shared/plugin.ts and src/shared/pluginUpdate.ts.
import CryptoKit
import Darwin
import Foundation

public struct PluginConfigField: Codable, Equatable, Sendable, Identifiable {
    public let key: String
    public let title: String
    public let type: String // "string" | "boolean" | "number"
    public let defaultString: String?
    public let defaultBool: Bool?
    public let defaultNumber: Double?
    public let enumStrings: [String]?
    public let enumNumbers: [Double]?
    public let description: String?
    public let format: String? // "secret" | "endpoint" | nil
    public var id: String { key }

    public init(
        key: String,
        title: String,
        type: String,
        defaultString: String? = nil,
        defaultBool: Bool? = nil,
        defaultNumber: Double? = nil,
        enumStrings: [String]? = nil,
        enumNumbers: [Double]? = nil,
        description: String? = nil,
        format: String? = nil
    ) {
        self.key = key
        self.title = title
        self.type = type
        self.defaultString = defaultString
        self.defaultBool = defaultBool
        self.defaultNumber = defaultNumber
        self.enumStrings = enumStrings
        self.enumNumbers = enumNumbers
        self.description = description
        self.format = format
    }
}

enum PluginError: LocalizedError, Equatable {
    case invalidPackage, invalidManifest, incompatible, invalidEntry, oversized, checksum, unsafePath
    case unavailable, disabled, login, unsupported, noNode, busy, timeout, failed, invalidRequest, invalidResult

    var errorDescription: String? {
        switch self {
        case .invalidPackage: "请选择有效的 UTF-8 JSON 格式 .laplugin 文件。"
        case .invalidManifest: "插件清单无效，请检查 ID、名称、版本、权限和能力声明。"
        case .incompatible: "不支持此插件 API 版本或清单格式。"
        case .invalidEntry: "插件入口必须是同一目录中的单个 .cjs 或 .js 文件。"
        case .oversized: "安装包不能超过 24 MiB，代码不能超过 20 MiB，清单不能超过 64 KiB。"
        case .checksum: "插件内容与摘要不符，请从可信来源重新安装。"
        case .unsafePath: "插件路径不安全或已被占用。请检查文件及符号链接。"
        case .unavailable: "插件未安装或安装记录已变更。"
        case .disabled: "插件未启用。"
        case .login: "此音乐源需要登录 Cookie，请在设置中配置并验证。"
        case .unsupported: "此插件未声明所需能力。"
        case .noNode: "未找到兼容的运行环境。"
        case .busy: "插件正在处理其他请求，请稍后重试。"
        case .timeout: "插件请求超时，已终止执行。"
        case .failed: "插件运行失败，请检查插件兼容性与网络状态。"
        case .invalidRequest: "插件请求参数无效。"
        case .invalidResult: "插件返回了无效或不支持的数据。"
        }
    }
}

struct PluginManifest: Decodable, Sendable {
    static let coreApiVersion = "1.1.0"
    static let extensionApiVersions: [String: String] = [
        "music.source": "1.0.0",
        "lyrics.translation": "1.3.0"
    ]
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
    private static let versionPattern = #"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z"#
    private static let rangePattern = #"^[~^]?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z"#
    private static let languageTagPattern = #"^[a-zA-Z]{2,8}(?:-[a-zA-Z0-9]{1,8})*\z"#
    private static let maxTranslationLanguages = 32
    private static let minTranslationTimeoutSeconds = 20
    private static let maxTranslationTimeoutSeconds = 600
    private static let maxConfigFields = 64
    private static let maxConfigStringLength = 16_384
    private static let maxConfigDescriptionLength = 1024

    let id, name, version, main: String
    let apiVersion: Int
    let requiresCookie: Bool
    let capabilities: [String]
    let isPlatform: Bool
    let providerTypes: [String]
    let configurationFields: [PluginConfigField]
    let networkOrigins: [String]
    let allowsSecrets: Bool
    let rawPlatformJSON: Data?

    private struct LegacyManifest: Decodable {
        let id, name, version, main: String
        let apiVersion: Int
        let requiresCookie: Bool
        let capabilities: [String]
    }

    init(
        id: String,
        name: String,
        version: String,
        main: String,
        apiVersion: Int,
        requiresCookie: Bool,
        capabilities: [String],
        isPlatform: Bool = false,
        providerTypes: [String] = ["music.source"],
        configurationFields: [PluginConfigField] = [],
        networkOrigins: [String] = [],
        allowsSecrets: Bool = true,
        rawPlatformJSON: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.main = main
        self.apiVersion = apiVersion
        self.requiresCookie = requiresCookie
        self.capabilities = capabilities
        self.isPlatform = isPlatform
        self.providerTypes = providerTypes
        self.configurationFields = configurationFields
        self.networkOrigins = networkOrigins
        self.allowsSecrets = allowsSecrets
        self.rawPlatformJSON = rawPlatformJSON
    }

    init(from decoder: Decoder) throws {
        let legacy = try LegacyManifest(from: decoder)
        self.init(
            id: legacy.id,
            name: legacy.name,
            version: legacy.version,
            main: legacy.main,
            apiVersion: legacy.apiVersion,
            requiresCookie: legacy.requiresCookie,
            capabilities: legacy.capabilities
        )
    }

    var blocked: PluginError? {
        if isPlatform {
            return providerTypes.isEmpty ? .unsupported : nil
        }
        return capabilities.contains("search") || capabilities.contains("stream") ? nil : .unsupported
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z][a-z0-9-]{0,63}\z"#, options: .regularExpression) != nil
    }

    /// Canonical origin a plugin may reach: HTTPS anywhere, plain HTTP only on loopback.
    static func networkOrigin(_ value: String) -> String? {
        guard let components = URLComponents(string: value),
              let rawScheme = components.scheme?.lowercased(),
              let rawHost = components.host, !rawHost.isEmpty,
              components.user == nil, components.password == nil else {
            return nil
        }
        let lowerHost = rawHost.lowercased()
        let isHTTPS = rawScheme == "https"
        let isLoopbackHTTP = rawScheme == "http" && loopbackHosts.contains(lowerHost)
        guard isHTTPS || isLoopbackHTTP else { return nil }
        let formattedHost = lowerHost.contains(":") && !lowerHost.hasPrefix("[") ? "[\(lowerHost)]" : lowerHost
        let portSuffix: String
        if let port = components.port {
            if (isHTTPS && port == 443) || (!isHTTPS && port == 80) {
                portSuffix = ""
            } else {
                portSuffix = ":\(port)"
            }
        } else {
            portSuffix = ""
        }
        return "\(rawScheme)://\(formattedHost)\(portSuffix)"
    }

    static func supportsApi(version: String, range: String) -> Bool {
        guard range.range(of: rangePattern, options: .regularExpression) != nil,
              version.range(of: versionPattern, options: .regularExpression) != nil else {
            return false
        }
        let first = range.first
        let stripped = (first == "^" || first == "~") ? String(range.dropFirst()) : range
        let wanted = stripped.split(separator: ".").compactMap { Int($0) }
        let actual = version.split(separator: ".").compactMap { Int($0) }
        guard wanted.count == 3, actual.count == 3 else { return false }
        if first != "^" && first != "~" {
            return version == range
        }
        let (major, minor, patch) = (wanted[0], wanted[1], wanted[2])
        let (a, b, c) = (actual[0], actual[1], actual[2])
        if a != major || b < minor || (b == minor && c < patch) {
            return false
        }
        if first == "~" {
            return b == minor
        }
        return major == 0 ? (b == minor && (minor != 0 || c == patch)) : true
    }

    static func negotiateExtensions(
        coreApi: String,
        extensionApis: [String: String],
        optionalExtensionApis: [String: String] = [:]
    ) throws -> [String: String] {
        guard supportsApi(version: coreApiVersion, range: coreApi) else {
            throw PluginError.incompatible
        }
        var versions: [String: String] = [:]
        for (type, range) in extensionApis {
            guard let hostVersion = extensionApiVersions[type], supportsApi(version: hostVersion, range: range) else {
                throw PluginError.incompatible
            }
            versions[type] = hostVersion
        }
        for (type, range) in optionalExtensionApis {
            if let hostVersion = extensionApiVersions[type], supportsApi(version: hostVersion, range: range) {
                versions[type] = hostVersion
            }
        }
        return versions
    }

    private static func isJSONBool(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func isJSONNumber(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) != CFBooleanGetTypeID() && num.doubleValue.isFinite
    }

    private static func isJSONInteger(_ value: Any) -> Bool {
        guard isJSONNumber(value), let num = value as? NSNumber else { return false }
        let doubleValue = num.doubleValue
        return doubleValue.rounded(.towardZero) == doubleValue
    }

    private static func validStringMap(_ value: Any) -> [String: String]? {
        guard let dict = value as? [String: Any] else { return nil }
        var result: [String: String] = [:]
        for (k, v) in dict {
            guard let str = v as? String else { return nil }
            result[k] = str
        }
        return result
    }

    private static func validTranslationOptions(_ item: [String: Any], type: String) -> Bool {
        let languages = item["languages"]
        let timeoutSeconds = item["timeoutSeconds"]
        let cacheControl = item["cacheControl"]
        if type != "lyrics.translation" {
            return languages == nil && timeoutSeconds == nil && cacheControl == nil
        }
        if let cacheControl, !isJSONBool(cacheControl) {
            return false
        }
        if let languages {
            guard let list = languages as? [Any], !list.isEmpty, list.count <= maxTranslationLanguages else {
                return false
            }
            var seen = Set<String>()
            for entry in list {
                guard let tag = entry as? String,
                      tag.utf16.count <= 64,
                      tag.range(of: languageTagPattern, options: .regularExpression) != nil else {
                    return false
                }
                let lower = tag.lowercased()
                if !seen.insert(lower).inserted { return false }
            }
        }
        if let timeoutSeconds {
            guard isJSONInteger(timeoutSeconds), let num = timeoutSeconds as? NSNumber else {
                return false
            }
            let seconds = num.intValue
            if seconds < minTranslationTimeoutSeconds || seconds > maxTranslationTimeoutSeconds {
                return false
            }
        }
        return true
    }

    private static func validMetadata(fields: [String: Any], id: String, name: String, version: String) -> Bool {
        validID(id) &&
            NativeUpdateVersion(version) != nil &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            name.utf8.count <= 512 &&
            name.rangeOfCharacter(from: .controlCharacters) == nil &&
            (fields["homepage"] == nil || (fields["homepage"] as? String)?.hasPrefix("https://") == true) &&
            validUpdate(fields["update"], id: id)
    }

    // Distribution metadata is checked for compatibility, never contacted or used to install code.
    private static func validUpdate(_ field: Any?, id: String) -> Bool {
        guard let field else { return true }
        guard let source = field as? [String: Any], let kind = source["kind"] as? String else { return false }
        if kind == "official" { return id == "qq" || id == "netease" }
        if let channel = source["channel"], !["stable", "prerelease"].contains(channel as? String ?? "") { return false }
        if kind == "github", let repository = source["repository"] as? String {
            return repository.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/[a-zA-Z0-9_.-]{1,100}\z"#,
                                    options: .regularExpression) != nil && !["/.", "/.."].contains(where: repository.hasSuffix)
        }
        guard kind == "manifest", let value = source["url"] as? String, value.utf16.count <= 2048,
              let url = URL(string: value) else { return false }
        return url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil && url.fragment == nil
    }

    private static func validatePlatformManifest(_ fields: [String: Any], rawData: Data) throws -> Self {
        guard let rawManifestVersion = fields["manifestVersion"],
              isJSONInteger(rawManifestVersion),
              (rawManifestVersion as? NSNumber)?.intValue == 1 else {
            throw PluginError.incompatible
        }
        guard let id = fields["id"] as? String,
              let name = fields["name"] as? String,
              let version = fields["version"] as? String,
              let main = fields["main"] as? String,
              validMetadata(fields: fields, id: id, name: name, version: version),
              let coreApi = fields["coreApi"] as? String,
              let rawExtensionApis = fields["extensionApis"],
              let extensionApis = validStringMap(rawExtensionApis),
              let contributes = fields["contributes"] as? [String: Any],
              let rawProviders = contributes["providers"] as? [Any] else {
            throw PluginError.invalidManifest
        }
        let optionalExtensionApis: [String: String]
        if let rawOptional = fields["optionalExtensionApis"] {
            guard let parsed = validStringMap(rawOptional) else { throw PluginError.invalidManifest }
            optionalExtensionApis = parsed
        } else {
            optionalExtensionApis = [:]
        }
        guard main.utf8.count <= 255,
              main.range(of: #"^[a-zA-Z0-9_.-]+\.(?:cjs|js)\z"#, options: .regularExpression) != nil else {
            throw PluginError.invalidEntry
        }

        let allRanges = [coreApi] + Array(extensionApis.values) + Array(optionalExtensionApis.values)
        for range in allRanges where range.range(of: rangePattern, options: .regularExpression) == nil {
            throw PluginError.invalidManifest
        }

        let negotiatedVersions = try negotiateExtensions(
            coreApi: coreApi,
            extensionApis: extensionApis,
            optionalExtensionApis: optionalExtensionApis
        )

        var declaredExtensionTypes = Set(extensionApis.keys)
        declaredExtensionTypes.formUnion(optionalExtensionApis.keys)

        var seenProviderKeys = Set<String>()
        var musicSourceCount = 0
        var negotiatedProviderTypes: [String] = []
        var seenNegotiatedTypes = Set<String>()

        for rawProvider in rawProviders {
            guard let item = rawProvider as? [String: Any],
                  let type = item["type"] as? String,
                  let providerID = item["id"] as? String, validID(providerID),
                  let providerName = item["name"] as? String,
                  !providerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  declaredExtensionTypes.contains(type),
                  validTranslationOptions(item, type: type) else {
                throw PluginError.invalidManifest
            }
            let compositeKey = "\(type):\(providerID)"
            guard seenProviderKeys.insert(compositeKey).inserted else {
                throw PluginError.invalidManifest
            }
            if type == "music.source" {
                musicSourceCount += 1
            }
            if negotiatedVersions[type] != nil && seenNegotiatedTypes.insert(type).inserted {
                negotiatedProviderTypes.append(type)
            }
        }
        guard musicSourceCount <= 1 else { throw PluginError.invalidManifest }

        var allowsSecrets = false
        var networkOrigins: [String] = []
        if let rawPermissions = fields["permissions"] {
            guard let permissions = rawPermissions as? [String: Any] else {
                throw PluginError.invalidManifest
            }
            if let rawSecrets = permissions["secrets"] {
                guard let secretsPerm = rawSecrets as? String, secretsPerm == "own" else {
                    throw PluginError.invalidManifest
                }
                allowsSecrets = true
            }
            if let rawNetwork = permissions["network"] {
                guard let list = rawNetwork as? [Any] else {
                    throw PluginError.invalidManifest
                }
                for entry in list {
                    guard let origin = entry as? String, networkOrigin(origin) == origin else {
                        throw PluginError.invalidManifest
                    }
                    networkOrigins.append(origin)
                }
            }
        }

        var configFields: [PluginConfigField] = []
        if let rawConfig = contributes["configuration"] {
            guard let configMap = rawConfig as? [String: Any], configMap.count <= maxConfigFields else {
                throw PluginError.invalidManifest
            }
            for key in configMap.keys.sorted() {
                guard validID(key),
                      let field = configMap[key] as? [String: Any],
                      let title = field["title"] as? String,
                      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let fieldType = field["type"] as? String,
                      let rawDefault = field["default"] else {
                    throw PluginError.invalidManifest
                }
                let description: String?
                if let rawDesc = field["description"] {
                    guard let desc = rawDesc as? String, desc.utf16.count <= maxConfigDescriptionLength else {
                        throw PluginError.invalidManifest
                    }
                    description = desc
                } else {
                    description = nil
                }
                let format: String?
                if let rawFormat = field["format"] {
                    guard let fmt = rawFormat as? String, (fmt == "secret" || fmt == "endpoint") else {
                        throw PluginError.invalidManifest
                    }
                    format = fmt
                } else {
                    format = nil
                }

                var defaultString: String?
                var defaultBool: Bool?
                var defaultNumber: Double?
                var enumStrings: [String]?
                var enumNumbers: [Double]?

                switch fieldType {
                case "string":
                    guard let str = rawDefault as? String, str.utf16.count <= maxConfigStringLength else {
                        throw PluginError.invalidManifest
                    }
                    defaultString = str
                    if let rawEnum = field["enum"] {
                        guard let list = rawEnum as? [Any], !list.isEmpty else {
                            throw PluginError.invalidManifest
                        }
                        var values: [String] = []
                        for entry in list {
                            guard let item = entry as? String, item.utf16.count <= maxConfigStringLength else {
                                throw PluginError.invalidManifest
                            }
                            values.append(item)
                        }
                        guard values.contains(str) else { throw PluginError.invalidManifest }
                        enumStrings = values
                    }
                case "boolean":
                    guard isJSONBool(rawDefault), let num = rawDefault as? NSNumber else {
                        throw PluginError.invalidManifest
                    }
                    let flag = num.boolValue
                    defaultBool = flag
                    if let rawEnum = field["enum"] {
                        guard let list = rawEnum as? [Any], !list.isEmpty else {
                            throw PluginError.invalidManifest
                        }
                        var matchesDefault = false
                        for entry in list {
                            guard isJSONBool(entry), let entryNum = entry as? NSNumber else {
                                throw PluginError.invalidManifest
                            }
                            if entryNum.boolValue == flag { matchesDefault = true }
                        }
                        guard matchesDefault else { throw PluginError.invalidManifest }
                    }
                case "number":
                    guard isJSONNumber(rawDefault), let num = rawDefault as? NSNumber else {
                        throw PluginError.invalidManifest
                    }
                    let value = num.doubleValue
                    defaultNumber = value
                    if let rawEnum = field["enum"] {
                        guard let list = rawEnum as? [Any], !list.isEmpty else {
                            throw PluginError.invalidManifest
                        }
                        var values: [Double] = []
                        for entry in list {
                            guard isJSONNumber(entry), let entryNum = entry as? NSNumber else {
                                throw PluginError.invalidManifest
                            }
                            values.append(entryNum.doubleValue)
                        }
                        guard values.contains(value) else { throw PluginError.invalidManifest }
                        enumNumbers = values
                    }
                default:
                    throw PluginError.invalidManifest
                }

                if let format {
                    guard fieldType == "string", enumStrings == nil, let strDefault = defaultString else {
                        throw PluginError.invalidManifest
                    }
                    if format == "secret" {
                        guard strDefault.isEmpty && allowsSecrets else { throw PluginError.invalidManifest }
                    } else if format == "endpoint" {
                        guard strDefault.isEmpty || networkOrigin(strDefault) != nil else {
                            throw PluginError.invalidManifest
                        }
                    }
                }

                configFields.append(PluginConfigField(
                    key: key,
                    title: title,
                    type: fieldType,
                    defaultString: defaultString,
                    defaultBool: defaultBool,
                    defaultNumber: defaultNumber,
                    enumStrings: enumStrings,
                    enumNumbers: enumNumbers,
                    description: description,
                    format: format
                ))
            }
        }

        let hasMusic = negotiatedProviderTypes.contains("music.source")
        let capabilities = hasMusic ? ["search", "stream", "lyrics", "playlists"] : []

        return Self(
            id: id,
            name: name,
            version: version,
            main: main,
            apiVersion: 1,
            requiresCookie: false,
            capabilities: capabilities,
            isPlatform: true,
            providerTypes: negotiatedProviderTypes,
            configurationFields: configFields,
            networkOrigins: networkOrigins,
            allowsSecrets: allowsSecrets,
            rawPlatformJSON: rawData
        )
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= PluginPackage.manifestLimit else { throw PluginError.oversized }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PluginError.invalidManifest
        }
        guard fields["platform"] == nil else { throw PluginError.incompatible }
        if fields["manifestVersion"] != nil {
            return try validatePlatformManifest(fields, rawData: data)
        }
        guard let manifest = try? JSONDecoder().decode(Self.self, from: data),
              validMetadata(fields: fields, id: manifest.id, name: manifest.name, version: manifest.version) else {
            throw PluginError.invalidManifest
        }
        guard manifest.apiVersion == 1 else { throw PluginError.incompatible }
        guard manifest.main.utf8.count <= 255,
              manifest.main.range(of: #"^[a-zA-Z0-9_.-]+\.cjs\z"#, options: .regularExpression) != nil else {
            throw PluginError.invalidEntry
        }
        return manifest
    }
}

/// A validated, immutable snapshot. Neither installation nor execution reopens the selected package.
struct PluginPackage: Sendable {
    static let manifestLimit = 64 * 1024
    static let codeLimit = 20 * 1024 * 1024
    static let packageLimit = 24 * 1024 * 1024
    let manifest: PluginManifest
    let manifestData, code: Data
    let packageDigest, codeDigest: String

    init(importing item: ElectronAccounts.Plugin) throws {
        manifestData = item.manifestData
        manifest = try PluginManifest.parse(manifestData)
        guard manifest.id == item.id, !["local", "webdav", "gdrive"].contains(item.id),
              manifest.blocked == nil, !item.source.isEmpty, item.source.count <= Self.codeLimit,
              !item.source.contains(0), String(data: item.source, encoding: .utf8) != nil else {
            throw PluginError.invalidPackage
        }
        code = item.source
        codeDigest = Self.digest(code)
        guard codeDigest == item.digest else { throw PluginError.checksum }
        packageDigest = Self.digest(manifestData + code)
    }

    init(url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "laplugin" else { throw PluginError.invalidPackage }
        let bytes = try Self.read(url, limit: Self.packageLimit)
        guard !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil,
              let package = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let fields = package["manifest"] as? [String: Any],
              let source = package["code"] as? String, !source.isEmpty,
              let checksum = package["sha256"] as? String else { throw PluginError.invalidPackage }
        guard source.utf8.count <= Self.codeLimit else { throw PluginError.oversized }
        manifestData = try JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes])
        manifest = try PluginManifest.parse(manifestData)
        code = Data(source.utf8)
        codeDigest = Self.digest(code)
        guard codeDigest == checksum else { throw PluginError.checksum }
        packageDigest = Self.digest(bytes)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Inspect and read the same descriptor. A symlink, directory or FIFO is not a package or entry.
    static func read(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PluginError.unsafePath }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PluginError.unsafePath }
        guard info.st_size <= limit else { throw PluginError.oversized }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw PluginError.unsafePath }
        return data
    }
}
