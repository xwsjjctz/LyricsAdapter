// SPDX-License-Identifier: GPL-3.0-only
// Legacy package contract: musicPluginRegistry.ts, pluginManifest.ts and src/shared/pluginUpdate.ts.
import CryptoKit
import Darwin
import Foundation

enum PluginError: LocalizedError, Equatable {
    case invalidPackage, invalidManifest, incompatible, invalidEntry, oversized, checksum, unsafePath
    case unavailable, disabled, login, unsupported, noNode, busy, timeout, failed, invalidRequest, invalidResult

    var errorDescription: String? {
        switch self {
        case .invalidPackage: "请选择有效的 UTF-8 JSON 格式 .laplugin 文件。"
        case .invalidManifest: "音乐源清单无效，请检查 ID、名称、版本和能力声明。"
        case .incompatible: "只支持使用 createPlugin 的音乐源 API v1，不支持 activate 或其他 API。"
        case .invalidEntry: "插件入口必须是同一目录中的单个 .cjs 文件。"
        case .oversized: "安装包不能超过 24 MiB，代码不能超过 20 MiB，清单不能超过 64 KiB。"
        case .checksum: "插件内容与摘要不符，请从可信来源重新安装。"
        case .unsafePath: "插件路径不安全或已被占用。请检查文件及符号链接。"
        case .unavailable: "插件未安装或安装记录已变更。"
        case .disabled: "插件未启用。"
        case .login: "此音乐源需要登录，原生版暂不支持。"
        case .unsupported: "此音乐源未声明所需能力。"
        case .noNode: "未找到兼容的 Node.js。请在 /opt/homebrew/bin 或 /usr/local/bin 安装支持 --permission 的版本（建议 24）并重启。"
        case .busy: "插件正在处理其他请求，请稍后重试。"
        case .timeout: "插件请求超时，已结束子进程。"
        case .failed: "插件运行失败，请检查 Node.js 版本和插件兼容性。"
        case .invalidRequest: "搜索或音频解析参数无效。"
        case .invalidResult: "音乐源返回了无效或不支持的数据。"
        }
    }
}

struct PluginManifest: Decodable, Sendable {
    let id, name, version, main: String
    let apiVersion: Int
    let requiresCookie: Bool
    let capabilities: [String]

    var blocked: PluginError? {
        if requiresCookie { return .login }
        return capabilities.contains("search") || capabilities.contains("stream") ? nil : .unsupported
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z][a-z0-9-]{0,63}\z"#, options: .regularExpression) != nil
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

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= PluginPackage.manifestLimit else { throw PluginError.oversized }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PluginError.invalidManifest
        }
        guard fields["manifestVersion"] == nil, fields["platform"] == nil else { throw PluginError.incompatible }
        guard let manifest = try? JSONDecoder().decode(Self.self, from: data),
              validID(manifest.id), NativeUpdateVersion(manifest.version) != nil,
              !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.name.utf8.count <= 512, manifest.name.rangeOfCharacter(from: .controlCharacters) == nil,
              fields["homepage"] == nil || (fields["homepage"] as? String)?.hasPrefix("https://") == true,
              validUpdate(fields["update"], id: manifest.id) else { throw PluginError.invalidManifest }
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
