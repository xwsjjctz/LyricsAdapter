// SPDX-License-Identifier: GPL-3.0-only
// Zero-dependency macOS JavaScriptCore runtime for legacy createPlugin(host) .laplugin packages.
import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import JavaScriptCore
import Security
import zlib

// MARK: - Per-plugin secret and settings storage

protocol PluginSecretStorage: Sendable {
    func containsSecret(pluginID: String, name: String) -> Bool
    func readSecret(pluginID: String, name: String) -> String
    func writeSecrets(pluginID: String, entries: [String: String])
    func importIfAbsent(pluginID: String, entries: [String: String]) throws -> Bool
}

struct KeychainPluginSecrets: PluginSecretStorage {
    private static let servicePrefix = "app.lyricsadapter.swiftui.plugin."
    private static let maxNameBytes = 256
    private static let maxValueBytes = 65_536

    func importIfAbsent(pluginID: String, entries: [String: String]) throws -> Bool {
        // Never attach stale Keychain items left by an uninstalled native plugin.
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.servicePrefix + pluginID
        ]
        let status = SecItemCopyMatching(base as CFDictionary, nil)
        if status == errSecSuccess { return false }
        guard status == errSecItemNotFound else { throw PluginError.unavailable }
        var added: [String: String] = [:]
        for (name, value) in entries where !value.isEmpty {
            var item = base
            item[kSecAttrAccount as String] = name
            item[kSecValueData as String] = Data(value.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard Self.validName(name), value.utf8.count <= Self.maxValueBytes,
                  SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                writeSecrets(pluginID: pluginID, entries: added)
                throw PluginError.unavailable
            }
            added[name] = ""
        }
        return true
    }

    // Listing plugins needs only the item's existence. Never request password
    // data just to show a login badge or a saved configuration placeholder.
    func containsSecret(pluginID: String, name: String) -> Bool {
        guard PluginManifest.validID(pluginID), Self.validName(name) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.servicePrefix + pluginID,
            kSecAttrAccount as String: name,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func readSecret(pluginID: String, name: String) -> String {
        guard PluginManifest.validID(pluginID), Self.validName(name) else { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.servicePrefix + pluginID,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    func writeSecrets(pluginID: String, entries: [String: String]) {
        guard PluginManifest.validID(pluginID) else { return }
        let service = Self.servicePrefix + pluginID
        for (name, value) in entries {
            guard Self.validName(name), value.utf8.count <= Self.maxValueBytes else { continue }
            let baseQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: name
            ]
            if value.isEmpty {
                SecItemDelete(baseQuery as CFDictionary)
                continue
            }
            let data = Data(value.utf8)
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
            if updateStatus == errSecItemNotFound {
                var addQuery = baseQuery
                addQuery[kSecValueData as String] = data
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                SecItemAdd(addQuery as CFDictionary, nil)
            }
        }
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty &&
            name.utf8.count <= maxNameBytes &&
            name.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

final class InMemoryPluginSecrets: PluginSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: [String: String]]

    init(initial: [String: [String: String]] = [:]) {
        storage = initial
    }

    func containsSecret(pluginID: String, name: String) -> Bool {
        lock.withLock { storage[pluginID]?[name]?.isEmpty == false }
    }

    func readSecret(pluginID: String, name: String) -> String {
        lock.withLock { storage[pluginID]?[name] ?? "" }
    }

    func writeSecrets(pluginID: String, entries: [String: String]) {
        lock.withLock {
            var bucket = storage[pluginID] ?? [:]
            for (key, value) in entries {
                if value.isEmpty {
                    bucket.removeValue(forKey: key)
                } else {
                    bucket[key] = value
                }
            }
            storage[pluginID] = bucket
        }
    }

    func importIfAbsent(pluginID: String, entries: [String: String]) throws -> Bool {
        lock.withLock {
            guard storage[pluginID, default: [:]].isEmpty else { return false }
            storage[pluginID] = entries.filter { !$0.value.isEmpty }
            return true
        }
    }

    func snapshot(pluginID: String) -> [String: String] {
        lock.withLock { storage[pluginID] ?? [:] }
    }
}

struct PluginSettingsStorage: Sendable {
    private static let fileName = ".settings.json"
    private static let maxFileBytes = 1024 * 1024
    private static let maxKeyBytes = 256
    private static let maxValueBytes = 65_536
    private static let fileLock = NSLock()

    let pluginsDirectory: URL

    init(pluginsDirectory: URL) {
        self.pluginsDirectory = pluginsDirectory
    }

    static func stageImportedSettings(_ settings: [String: String], in folder: URL) throws {
        guard !settings.isEmpty else { return }
        let data = try JSONEncoder().encode(settings)
        guard settings.allSatisfy({ validKey($0.key) && $0.value.utf8.count <= maxValueBytes }),
              data.count <= maxFileBytes else { throw PluginError.oversized }
        try data.write(to: folder.appending(path: fileName), options: .withoutOverwriting)
    }

    func readSetting(pluginID: String, key: String) -> String? {
        guard Self.validKey(key) else { return nil }
        return Self.fileLock.withLock {
            readAllUnlocked(pluginID: pluginID)[key]
        }
    }

    func readAll(pluginID: String) -> [String: String] {
        Self.fileLock.withLock {
            readAllUnlocked(pluginID: pluginID)
        }
    }

    func writeSetting(pluginID: String, key: String, value: String?) {
        guard PluginManifest.validID(pluginID), Self.validKey(key) else { return }
        if let value, value.utf8.count > Self.maxValueBytes { return }
        Self.fileLock.withLock {
            var entries = readAllUnlocked(pluginID: pluginID)
            if let value {
                entries[key] = value
            } else {
                entries.removeValue(forKey: key)
            }
            writeAllUnlocked(pluginID: pluginID, entries: entries)
        }
    }

    private func pluginFolder(for pluginID: String) -> URL? {
        guard PluginManifest.validID(pluginID) else { return nil }
        return pluginsDirectory.appending(path: pluginID, directoryHint: .isDirectory)
    }

    private func readAllUnlocked(pluginID: String) -> [String: String] {
        guard let folder = pluginFolder(for: pluginID) else { return [:] }
        guard Self.isSafeDirectory(pluginsDirectory, allowMissing: false),
              Self.isSafeDirectory(folder, allowMissing: false) else {
            return [:]
        }
        let fileURL = folder.appending(path: Self.fileName)
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [:] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Self.maxFileBytes else {
            return [:]
        }
        guard let data = try? handle.read(upToCount: Self.maxFileBytes + 1),
              data.count == info.st_size,
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func writeAllUnlocked(pluginID: String, entries: [String: String]) {
        guard let folder = pluginFolder(for: pluginID) else { return }
        let fm = FileManager.default
        guard Self.isSafeDirectory(pluginsDirectory, allowMissing: true) else { return }
        do {
            try fm.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            return
        }
        guard Self.isSafeDirectory(folder, allowMissing: true) else { return }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        } catch CocoaError.fileWriteFileExists {
            guard Self.isSafeDirectory(folder, allowMissing: false) else { return }
        } catch {
            return
        }

        guard let encoded = try? JSONEncoder().encode(entries),
              encoded.count <= Self.maxFileBytes else {
            return
        }
        let destination = folder.appending(path: Self.fileName)
        let tempURL = folder.appending(path: ".settings.\(UUID().uuidString).tmp")
        let tempPath = tempURL.path
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }

        var succeeded = false
        defer {
            close(fd)
            if !succeeded {
                unlink(tempPath)
            }
        }
        guard fchmod(fd, 0o600) == 0 else { return }
        let written = encoded.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return rawBuffer.isEmpty }
            var offset = 0
            while offset < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
        guard written, fsync(fd) == 0 else { return }
        guard rename(tempPath, destination.path) == 0 else { return }
        succeeded = true
    }

    private static func isSafeDirectory(_ url: URL, allowMissing: Bool) -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            return allowMissing && errno == ENOENT
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    private static func validKey(_ key: String) -> Bool {
        !key.isEmpty &&
            key.utf8.count <= maxKeyBytes &&
            key.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

// MARK: - JavaScriptCore Actor Runtime

actor PluginJSCRuntime {
    static let maxResultBytes = 1024 * 1024
    static let maxFetchBytes = 10 * 1024 * 1024

    static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }

    private let secretStorage: any PluginSecretStorage
    private let settingsStorage: PluginSettingsStorage
    private let urlSession: URLSession
    private let allowInsecureHTTP: Bool
    private let logger: (@Sendable (String, String) -> Void)?
    private var workers: [String: PluginWorker] = [:]

    init(
        pluginsDirectory: URL = .applicationSupportDirectory.appending(path: "LyricsAdapterSwiftUI/Plugins"),
        secretStorage: any PluginSecretStorage = KeychainPluginSecrets(),
        settingsStorage: PluginSettingsStorage? = nil,
        urlSession: URLSession = PluginJSCRuntime.makeDefaultSession(),
        allowInsecureHTTP: Bool = false,
        logger: (@Sendable (String, String) -> Void)? = nil
    ) {
        self.secretStorage = secretStorage
        self.settingsStorage = settingsStorage ?? PluginSettingsStorage(pluginsDirectory: pluginsDirectory)
        self.urlSession = urlSession
        self.allowInsecureHTTP = allowInsecureHTTP
        self.logger = logger
    }

    func invalidate(pluginID: String) {
        workers.removeValue(forKey: pluginID)?.invalidate()
    }

    func invalidateAll() {
        let existing = workers
        workers.removeAll()
        for worker in existing.values {
            worker.invalidate()
        }
    }

    func notifyConfigurationChanged(pluginID: String) {
        workers[pluginID]?.notifyConfigurationChanged()
    }

    func call(
        pluginID: String,
        main: String,
        code: Data,
        codeDigest: String,
        method: String,
        args: [Any],
        timeout: TimeInterval = 30,
        manifest: PluginManifest? = nil
    ) async throws -> Data {
        let isPlatform = manifest?.isPlatform == true
        guard PluginManifest.validID(pluginID) else { throw PluginError.unsafePath }
        let entryPattern = isPlatform
            ? #"^[a-zA-Z0-9_.-]+\.(?:cjs|js)\z"#
            : #"^[a-zA-Z0-9_.-]+\.cjs\z"#
        guard main.utf8.count <= 255,
              main.range(of: entryPattern, options: .regularExpression) != nil else {
            throw PluginError.invalidEntry
        }
        guard !code.isEmpty, code.count <= PluginPackage.codeLimit,
              let source = String(data: code, encoding: .utf8) else {
            throw PluginError.invalidPackage
        }
        guard JSONSerialization.isValidJSONObject(args),
              let argsData = try? JSONSerialization.data(withJSONObject: args),
              let argsJSON = String(data: argsData, encoding: .utf8) else {
            throw PluginError.invalidRequest
        }
        try Task.checkCancellation()

        let rawPlatformJSON = isPlatform ? manifest?.rawPlatformJSON.flatMap { String(data: $0, encoding: .utf8) } : nil
        let manifestDigest = isPlatform ? manifest?.rawPlatformJSON.map(PluginPackage.digest) : nil
        var negotiatedExtensions: [String: String] = [:]
        if isPlatform {
            if let rawData = manifest?.rawPlatformJSON,
               let fields = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
               let coreApi = fields["coreApi"] as? String,
               let rawExt = fields["extensionApis"] as? [String: Any] {
                var extMap: [String: String] = [:]
                for (k, v) in rawExt {
                    if let s = v as? String { extMap[k] = s }
                }
                var optMap: [String: String] = [:]
                if let rawOpt = fields["optionalExtensionApis"] as? [String: Any] {
                    for (k, v) in rawOpt {
                        if let s = v as? String { optMap[k] = s }
                    }
                }
                negotiatedExtensions = try PluginManifest.negotiateExtensions(
                    coreApi: coreApi,
                    extensionApis: extMap,
                    optionalExtensionApis: optMap
                )
            } else if let providerTypes = manifest?.providerTypes {
                for type in providerTypes {
                    if let version = PluginManifest.extensionApiVersions[type] {
                        negotiatedExtensions[type] = version
                    }
                }
            }
        }

        let worker: PluginWorker
        if let existing = workers[pluginID],
           existing.codeDigest == codeDigest,
           existing.isPlatform == isPlatform,
           existing.manifestDigest == manifestDigest {
            worker = existing
        } else {
            workers.removeValue(forKey: pluginID)?.invalidate()
            let created = PluginWorker(
                pluginID: pluginID,
                main: main,
                source: source,
                codeDigest: codeDigest,
                isPlatform: isPlatform,
                manifestDigest: manifestDigest,
                rawPlatformJSON: rawPlatformJSON,
                negotiatedExtensions: negotiatedExtensions,
                secretStorage: secretStorage,
                settingsStorage: settingsStorage,
                urlSession: urlSession,
                allowInsecureHTTP: allowInsecureHTTP,
                logger: logger
            )
            workers[pluginID] = created
            worker = created
        }

        let token = UUID()
        let timeoutSeconds = max(0.01, timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ResumeGate(continuation)
                let timer = DispatchWorkItem {
                    worker.cancelRequest(token)
                    gate.resume(throwing: PluginError.timeout)
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + timeoutSeconds,
                    execute: timer
                )
                worker.invoke(
                    token: token,
                    method: method,
                    argsJSON: argsJSON
                ) { result in
                    timer.cancel()
                    gate.resume(with: result)
                }
            }
        } onCancel: {
            worker.cancelRequest(token)
        }
    }
}

// MARK: - Single-resume continuation guard

private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<Data, Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<Data, Error>? in
            let current = continuation
            continuation = nil
            return current
        }
        pending?.resume(with: result)
    }

    func resume(throwing error: Error) {
        resume(with: .failure(error))
    }
}

// MARK: - Crypto state wrappers

private enum HashState {
    case md5(Insecure.MD5)
    case sha1(Insecure.SHA1)
    case sha256(SHA256)
    case sha512(SHA512)

    init?(algorithm: String) {
        switch algorithm.lowercased() {
        case "md5": self = .md5(Insecure.MD5())
        case "sha1", "sha-1": self = .sha1(Insecure.SHA1())
        case "sha256", "sha-256": self = .sha256(SHA256())
        case "sha512", "sha-512": self = .sha512(SHA512())
        default: return nil
        }
    }

    mutating func update(_ data: Data) {
        switch self {
        case .md5(var hasher):
            hasher.update(data: data)
            self = .md5(hasher)
        case .sha1(var hasher):
            hasher.update(data: data)
            self = .sha1(hasher)
        case .sha256(var hasher):
            hasher.update(data: data)
            self = .sha256(hasher)
        case .sha512(var hasher):
            hasher.update(data: data)
            self = .sha512(hasher)
        }
    }

    func finalize() -> Data {
        switch self {
        case .md5(let hasher): return Data(hasher.finalize())
        case .sha1(let hasher): return Data(hasher.finalize())
        case .sha256(let hasher): return Data(hasher.finalize())
        case .sha512(let hasher): return Data(hasher.finalize())
        }
    }
}

private enum HmacState {
    case md5(HMAC<Insecure.MD5>)
    case sha1(HMAC<Insecure.SHA1>)
    case sha256(HMAC<SHA256>)
    case sha512(HMAC<SHA512>)

    init?(algorithm: String, key: Data) {
        let symmetricKey = SymmetricKey(data: key)
        switch algorithm.lowercased() {
        case "md5": self = .md5(HMAC<Insecure.MD5>(key: symmetricKey))
        case "sha1", "sha-1": self = .sha1(HMAC<Insecure.SHA1>(key: symmetricKey))
        case "sha256", "sha-256": self = .sha256(HMAC<SHA256>(key: symmetricKey))
        case "sha512", "sha-512": self = .sha512(HMAC<SHA512>(key: symmetricKey))
        default: return nil
        }
    }

    mutating func update(_ data: Data) {
        switch self {
        case .md5(var mac):
            mac.update(data: data)
            self = .md5(mac)
        case .sha1(var mac):
            mac.update(data: data)
            self = .sha1(mac)
        case .sha256(var mac):
            mac.update(data: data)
            self = .sha256(mac)
        case .sha512(var mac):
            mac.update(data: data)
            self = .sha512(mac)
        }
    }

    func finalize() -> Data {
        switch self {
        case .md5(let mac): return Data(mac.finalize())
        case .sha1(let mac): return Data(mac.finalize())
        case .sha256(let mac): return Data(mac.finalize())
        case .sha512(let mac): return Data(mac.finalize())
        }
    }
}

private final class CipherState {
    let operation: CCOperation
    let isECB: Bool
    let key: Data
    let iv: Data?
    var autoPadding: Bool = true
    var cryptor: CCCryptorRef?
    var finalized = false

    init(algorithm: String, isEncrypt: Bool, key: Data, iv: Data?) throws {
        self.operation = CCOperation(isEncrypt ? kCCEncrypt : kCCDecrypt)
        let normalized = algorithm.lowercased()
        let requiredKeyLength: Int
        switch normalized {
        case "aes-128-ecb":
            requiredKeyLength = kCCKeySizeAES128
            self.isECB = true
        case "aes-128-cbc":
            requiredKeyLength = kCCKeySizeAES128
            self.isECB = false
        case "aes-192-cbc":
            requiredKeyLength = kCCKeySizeAES192
            self.isECB = false
        case "aes-256-ecb":
            requiredKeyLength = kCCKeySizeAES256
            self.isECB = true
        case "aes-256-cbc":
            requiredKeyLength = kCCKeySizeAES256
            self.isECB = false
        default:
            throw CipherError.message("Unsupported cipher algorithm: \(algorithm)")
        }
        guard key.count == requiredKeyLength else {
            throw CipherError.message("Invalid key length for \(algorithm): expected \(requiredKeyLength) bytes, got \(key.count)")
        }
        if !isECB {
            guard let iv, iv.count == kCCBlockSizeAES128 else {
                throw CipherError.message("Invalid IV length for \(algorithm): expected \(kCCBlockSizeAES128) bytes")
            }
            self.iv = iv
        } else {
            self.iv = nil
        }
        self.key = key
    }

    deinit {
        release()
    }

    func release() {
        if let ref = cryptor {
            CCCryptorRelease(ref)
            cryptor = nil
        }
    }

    private func ensureCryptor() throws -> CCCryptorRef {
        if let cryptor { return cryptor }
        guard !finalized else { throw CipherError.message("Cipher has already been finalized") }
        var options: CCOptions = 0
        if autoPadding { options |= CCOptions(kCCOptionPKCS7Padding) }
        if isECB { options |= CCOptions(kCCOptionECBMode) }

        var ref: CCCryptorRef?
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            guard let keyBase = keyBytes.baseAddress else { return CCCryptorStatus(kCCParamError) }
            if let iv {
                return iv.withUnsafeBytes { ivBytes in
                    guard let ivBase = ivBytes.baseAddress else { return CCCryptorStatus(kCCParamError) }
                    return CCCryptorCreate(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBase,
                        key.count,
                        ivBase,
                        &ref
                    )
                }
            }
            return CCCryptorCreate(
                operation,
                CCAlgorithm(kCCAlgorithmAES),
                options,
                keyBase,
                key.count,
                nil,
                &ref
            )
        }
        guard status == kCCSuccess, let created = ref else {
            throw CipherError.message("CCCryptorCreate failed with status \(status)")
        }
        cryptor = created
        return created
    }

    func update(_ input: Data) throws -> Data {
        guard !finalized else { throw CipherError.message("Cipher has already been finalized") }
        let ref = try ensureCryptor()
        if input.isEmpty { return Data() }
        let capacity = CCCryptorGetOutputLength(ref, input.count, false)
        var output = Data(count: max(capacity, input.count + kCCBlockSizeAES128))
        var moved = 0
        let status: CCCryptorStatus = input.withUnsafeBytes { inBytes in
            guard let inBase = inBytes.baseAddress else { return CCCryptorStatus(kCCSuccess) }
            return output.withUnsafeMutableBytes { outBytes in
                guard let outBase = outBytes.baseAddress else { return CCCryptorStatus(kCCBufferTooSmall) }
                return CCCryptorUpdate(ref, inBase, input.count, outBase, outBytes.count, &moved)
            }
        }
        guard status == kCCSuccess else {
            throw CipherError.message("CCCryptorUpdate failed with status \(status)")
        }
        output.count = moved
        return output
    }

    func finalize() throws -> Data {
        guard !finalized else { throw CipherError.message("Cipher has already been finalized") }
        let ref = try ensureCryptor()
        finalized = true
        defer { release() }
        var output = Data(count: kCCBlockSizeAES128 * 2)
        var moved = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBytes in
            guard let outBase = outBytes.baseAddress else { return CCCryptorStatus(kCCBufferTooSmall) }
            return CCCryptorFinal(ref, outBase, outBytes.count, &moved)
        }
        guard status == kCCSuccess else {
            throw CipherError.message("CCCryptorFinal failed with status \(status)")
        }
        output.count = moved
        return output
    }

    enum CipherError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): text }
        }
    }
}

// MARK: - Zlib compression/decompression wrapper (RFC 1950)

private enum ZlibHelper {
    static let defaultMaxOutputBytes = 64 * 1024 * 1024
    private static let chunkSize = 32 * 1024

    enum ZlibError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): text }
        }
    }

    private static func withInputPointer<R>(
        _ input: Data,
        _ body: (UnsafeMutablePointer<Bytef>, uInt) throws -> R
    ) rethrows -> R {
        var dummy: UInt8 = 0
        return try input.withUnsafeBytes { rawIn in
            if let base = rawIn.baseAddress, !input.isEmpty {
                let ptr = UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: Bytef.self))
                return try body(ptr, uInt(input.count))
            }
            return try withUnsafeMutablePointer(to: &dummy) { dummyPtr in
                try body(dummyPtr, 0)
            }
        }
    }

    static func deflate(
        _ input: Data,
        level: Int32 = Z_DEFAULT_COMPRESSION,
        strategy: Int32 = Z_DEFAULT_STRATEGY,
        windowBits: Int32 = MAX_WBITS,
        memLevel: Int32 = 8,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) throws -> Data {
        guard input.count <= defaultMaxOutputBytes else {
            throw ZlibError.message("zlib input exceeds maximum allowed size")
        }
        var stream = z_stream()
        let clampedLevel = (level == Z_DEFAULT_COMPRESSION) ? Z_DEFAULT_COMPRESSION : max(0, min(9, level))
        let clampedStrategy = max(0, min(4, strategy))
        let clampedWindowBits = max(8, min(15, windowBits))
        let clampedMemLevel = max(1, min(9, memLevel))
        let initStatus = deflateInit2_(
            &stream,
            clampedLevel,
            Z_DEFLATED,
            clampedWindowBits,
            clampedMemLevel,
            clampedStrategy,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZlibError.message("zlib deflateInit2 failed with status \(initStatus)")
        }
        defer { deflateEnd(&stream) }

        return try withInputPointer(input) { inPtr, availIn in
            stream.next_in = inPtr
            stream.avail_in = availIn

            var output = Data()
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    return zlib.deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        throw ZlibError.message("zlib output exceeds maximum allowed size")
                    }
                    output.append(contentsOf: buffer[0..<produced])
                }
                if status == Z_STREAM_END {
                    return output
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    throw ZlibError.message("zlib deflate failed with status \(status)")
                }
                if status == Z_BUF_ERROR && produced == 0 {
                    throw ZlibError.message("zlib deflate stalled with Z_BUF_ERROR")
                }
            }
        }
    }

    static func inflate(
        _ input: Data,
        windowBits: Int32 = MAX_WBITS,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) throws -> Data {
        guard input.count <= defaultMaxOutputBytes else {
            throw ZlibError.message("zlib input exceeds maximum allowed size")
        }
        var stream = z_stream()
        let clampedWindowBits = max(8, min(15, windowBits))
        let initStatus = inflateInit2_(
            &stream,
            clampedWindowBits,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZlibError.message("zlib inflateInit2 failed with status \(initStatus)")
        }
        defer { inflateEnd(&stream) }

        let effectiveMax = max(0, min(maxOutputBytes, defaultMaxOutputBytes))
        return try withInputPointer(input) { inPtr, availIn in
            stream.next_in = inPtr
            stream.avail_in = availIn

            var output = Data()
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > effectiveMax {
                        throw ZlibError.message("zlib output exceeds maximum allowed size")
                    }
                    output.append(contentsOf: buffer[0..<produced])
                }
                if status == Z_STREAM_END {
                    return output
                }
                if status != Z_OK {
                    throw ZlibError.message("zlib inflate failed with status \(status)")
                }
                if produced == 0 && stream.avail_in == 0 {
                    throw ZlibError.message("Unexpected end of zlib input")
                }
            }
        }
    }
}

private final class ManualRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var capturedResponseStorage: HTTPURLResponse?

    var capturedResponse: HTTPURLResponse? {
        lock.withLock { capturedResponseStorage }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.withLock { capturedResponseStorage = response }
        completionHandler(nil)
    }
}

// MARK: - Per-plugin serial JS worker

private final class PluginWorker: @unchecked Sendable {
    let pluginID: String
    let codeDigest: String
    let isPlatform: Bool
    let manifestDigest: String?

    private let main: String
    private let source: String
    private let rawPlatformJSON: String?
    private let negotiatedExtensions: [String: String]
    private let secretStorage: any PluginSecretStorage
    private let settingsStorage: PluginSettingsStorage
    private let urlSession: URLSession
    private let allowInsecureHTTP: Bool
    private let logger: (@Sendable (String, String) -> Void)?
    private let queue: DispatchQueue

    // Only accessed on `queue`.
    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var plugin: JSValue?
    private var isInvalidated = false
    private var loadError: Error?
    private var isLoaded = false
    private var timers: [Int: DispatchWorkItem] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]
    private var hashers: [Int: HashState] = [:]
    private var hmacs: [Int: HmacState] = [:]
    private var ciphers: [Int: CipherState] = [:]
    private var nextHandleID = 1
    private var pendingCompletions: [UUID: (Result<Data, Error>) -> Void] = [:]
    private var requestTaskIDs: [UUID: Set<Int>] = [:]

    init(
        pluginID: String,
        main: String,
        source: String,
        codeDigest: String,
        isPlatform: Bool = false,
        manifestDigest: String? = nil,
        rawPlatformJSON: String? = nil,
        negotiatedExtensions: [String: String] = [:],
        secretStorage: any PluginSecretStorage,
        settingsStorage: PluginSettingsStorage,
        urlSession: URLSession,
        allowInsecureHTTP: Bool,
        logger: (@Sendable (String, String) -> Void)?
    ) {
        self.pluginID = pluginID
        self.main = main
        self.source = source
        self.codeDigest = codeDigest
        self.isPlatform = isPlatform
        self.manifestDigest = manifestDigest
        self.rawPlatformJSON = rawPlatformJSON
        self.negotiatedExtensions = negotiatedExtensions
        self.secretStorage = secretStorage
        self.settingsStorage = settingsStorage
        self.urlSession = urlSession
        self.allowInsecureHTTP = allowInsecureHTTP
        self.logger = logger
        self.queue = DispatchQueue(label: "app.lyricsadapter.plugin.\(pluginID)", qos: .userInitiated)
    }

    func notifyConfigurationChanged() {
        queue.async { [self] in
            guard !isInvalidated, isPlatform, isLoaded, let context, let plugin,
                  let notifier = context.objectForKeyedSubscript("__laNotifyConfigChanged"),
                  !notifier.isUndefined else { return }
            notifier.call(withArguments: [plugin])
            context.exception = nil
        }
    }

    func invalidate() {
        queue.async { [self] in
            guard !isInvalidated else { return }
            if isPlatform, let context, let plugin,
               let disposer = context.objectForKeyedSubscript("__laDisposePlatform"),
               !disposer.isUndefined {
                disposer.call(withArguments: [plugin])
                context.exception = nil
            }
            isInvalidated = true
            for timer in timers.values { timer.cancel() }
            timers.removeAll()
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            hashers.removeAll()
            hmacs.removeAll()
            for cipher in ciphers.values { cipher.release() }
            ciphers.removeAll()
            plugin = nil
            context = nil
            vm = nil
            let pending = pendingCompletions
            pendingCompletions.removeAll()
            requestTaskIDs.removeAll()
            for completion in pending.values {
                completion(.failure(CancellationError()))
            }
        }
    }

    func cancelRequest(_ token: UUID) {
        queue.async { [self] in
            if let taskIDs = requestTaskIDs.removeValue(forKey: token) {
                for taskID in taskIDs {
                    tasks.removeValue(forKey: taskID)?.cancel()
                }
            }
            if let completion = pendingCompletions.removeValue(forKey: token) {
                completion(.failure(CancellationError()))
            }
        }
    }

    func invoke(
        token: UUID,
        method: String,
        argsJSON: String,
        completion: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        queue.async { [self] in
            guard !isInvalidated else {
                completion(.failure(CancellationError()))
                return
            }
            do {
                try ensureLoaded()
            } catch {
                completion(.failure(error))
                return
            }
            guard let context, let plugin else {
                completion(.failure(loadError ?? PluginError.failed))
                return
            }

            pendingCompletions[token] = completion

            let resolveBlock: @convention(block) (JSValue) -> Void = { [weak self] jsonValue in
                guard let self, !self.isInvalidated else { return }
                guard let pending = self.pendingCompletions.removeValue(forKey: token) else { return }
                self.requestTaskIDs.removeValue(forKey: token)
                guard !jsonValue.isUndefined, let json = jsonValue.toString() else {
                    pending(.failure(PluginError.invalidResult))
                    return
                }
                let data = Data(json.utf8)
                guard data.count <= PluginJSCRuntime.maxResultBytes else {
                    pending(.failure(PluginError.invalidResult))
                    return
                }
                pending(.success(data))
            }

            let rejectBlock: @convention(block) (JSValue, JSValue) -> Void = { [weak self] codeValue, _ in
                guard let self, !self.isInvalidated else { return }
                guard let pending = self.pendingCompletions.removeValue(forKey: token) else { return }
                self.requestTaskIDs.removeValue(forKey: token)
                let code = codeValue.isString ? (codeValue.toString() ?? "failed") : "failed"
                pending(.failure(Self.mapError(code: code)))
            }

            guard let dispatcher = context.objectForKeyedSubscript("__laDispatch"),
                  !dispatcher.isUndefined else {
                pendingCompletions.removeValue(forKey: token)
                completion(.failure(PluginError.failed))
                return
            }

            guard let resolveFn = JSValue(object: resolveBlock, in: context),
                  let rejectFn = JSValue(object: rejectBlock, in: context) else {
                pendingCompletions.removeValue(forKey: token)
                completion(.failure(PluginError.failed))
                return
            }

            dispatcher.call(withArguments: [
                plugin,
                method,
                argsJSON,
                resolveFn,
                rejectFn
            ])

            if let exception = context.exception {
                context.exception = nil
                let message = exception.toString() ?? "Unknown plugin error"
                logger?("error", "[\(pluginID)] dispatch exception: \(message)")
                if let pending = pendingCompletions.removeValue(forKey: token) {
                    requestTaskIDs.removeValue(forKey: token)
                    pending(.failure(PluginError.failed))
                }
            }
        }
    }

    private func allocateID() -> Int {
        defer { nextHandleID += 1 }
        return nextHandleID
    }

    private func ensureLoaded() throws {
        if isLoaded {
            if let loadError { throw loadError }
            return
        }
        isLoaded = true
        do {
            let machine = JSVirtualMachine()
            guard let ctx = JSContext(virtualMachine: machine) else {
                throw PluginError.failed
            }
            ctx.name = "LyricsAdapter.Plugin.\(pluginID)"
            ctx.exceptionHandler = { [weak self] context, exception in
                context?.exception = exception
                guard let self, let message = exception?.toString() else { return }
                self.logger?("error", "[\(self.pluginID)] JS exception: \(message)")
            }

            installNativeBindings(on: ctx)
            ctx.evaluateScript(Self.bootstrapJS, withSourceURL: URL(string: "lyricsadapter://runtime/bootstrap.js"))
            if let exception = ctx.exception {
                ctx.exception = nil
                let detail = exception.toString() ?? "Bootstrap failed"
                logger?("error", "[\(pluginID)] bootstrap error: \(detail)")
                throw PluginError.failed
            }

            let sanitizedSource = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
            let filename = "/plugins/\(pluginID)/\(main)"
            let dirname = "/plugins/\(pluginID)"
            let wrapper = "(function(exports, require, module, __filename, __dirname) {\n\(sanitizedSource)\n})"
            guard let moduleFn = ctx.evaluateScript(wrapper, withSourceURL: URL(string: "lyricsadapter://plugins/\(pluginID)/\(main)")),
                  ctx.exception == nil,
                  !moduleFn.isUndefined else {
                let detail = ctx.exception?.toString() ?? "Compilation failed"
                ctx.exception = nil
                logger?("error", "[\(pluginID)] compile error: \(detail)")
                throw PluginError.failed
            }

            let result: JSValue?
            if isPlatform {
                guard let loader = ctx.objectForKeyedSubscript("__laLoadPlatformPlugin") else {
                    throw PluginError.failed
                }
                let manifestJSON = rawPlatformJSON ?? "{}"
                let negotiatedData = (try? JSONSerialization.data(withJSONObject: negotiatedExtensions)) ?? Data("{}".utf8)
                let negotiatedJSON = String(data: negotiatedData, encoding: .utf8) ?? "{}"
                result = loader.call(withArguments: [
                    moduleFn,
                    pluginID,
                    filename,
                    dirname,
                    manifestJSON,
                    negotiatedJSON,
                    PluginManifest.coreApiVersion
                ])
            } else {
                guard let loader = ctx.objectForKeyedSubscript("__laLoadPlugin") else {
                    throw PluginError.failed
                }
                result = loader.call(withArguments: [moduleFn, pluginID, filename, dirname])
            }
            if let exception = ctx.exception {
                ctx.exception = nil
                let detail = exception.toString() ?? "Load failed"
                logger?("error", "[\(pluginID)] load error: \(detail)")
                throw detail.contains("INCOMPATIBLE:") ? PluginError.incompatible : PluginError.failed
            }
            guard let loaded = result, !loaded.isUndefined, !loaded.isNull else {
                throw PluginError.incompatible
            }

            self.vm = machine
            self.context = ctx
            self.plugin = loaded
        } catch {
            self.loadError = error
            throw error
        }
    }

    private func installNativeBindings(on ctx: JSContext) {
        // Logging
        let logBlock: @convention(block) (String, String) -> Void = { [weak self] level, message in
            guard let self else { return }
            self.logger?(level, message)
        }
        ctx.setObject(logBlock, forKeyedSubscript: "__laLog" as NSString)

        // Secrets & settings
        let readSecretBlock: @convention(block) (JSValue) -> String = { [weak self] nameValue in
            guard let self, !self.isInvalidated, nameValue.isString, let name = nameValue.toString() else {
                return ""
            }
            return self.secretStorage.readSecret(pluginID: self.pluginID, name: name)
        }
        ctx.setObject(readSecretBlock, forKeyedSubscript: "__laReadSecret" as NSString)

        let writeSecretsBlock: @convention(block) (JSValue) -> Void = { [weak self] entriesValue in
            guard let self, !self.isInvalidated, let ctx = JSContext.current() else { return }
            guard let dict = entriesValue.toDictionary() else {
                ctx.exception = JSValue(newErrorFromMessage: "writeSecrets expects an object", in: ctx)
                return
            }
            var entries: [String: String] = [:]
            for (rawKey, rawValue) in dict {
                guard let key = rawKey as? String else { continue }
                if let str = rawValue as? String {
                    entries[key] = str
                } else if rawValue is NSNull {
                    entries[key] = ""
                } else {
                    entries[key] = String(describing: rawValue)
                }
            }
            self.secretStorage.writeSecrets(pluginID: self.pluginID, entries: entries)
        }
        ctx.setObject(writeSecretsBlock, forKeyedSubscript: "__laWriteSecrets" as NSString)

        let readSettingBlock: @convention(block) (JSValue) -> JSValue = { [weak self] keyValue in
            guard let ctx = JSContext.current() else { return JSValue() }
            guard let self, !self.isInvalidated, keyValue.isString, let key = keyValue.toString(),
                  let value = self.settingsStorage.readSetting(pluginID: self.pluginID, key: key) else {
                return JSValue(undefinedIn: ctx)
            }
            return JSValue(object: value, in: ctx)
        }
        ctx.setObject(readSettingBlock, forKeyedSubscript: "__laReadSetting" as NSString)

        let writeSettingBlock: @convention(block) (JSValue, JSValue) -> Void = { [weak self] keyValue, value in
            guard let self, !self.isInvalidated, keyValue.isString, let key = keyValue.toString() else { return }
            if value.isUndefined || value.isNull {
                self.settingsStorage.writeSetting(pluginID: self.pluginID, key: key, value: nil)
            } else {
                self.settingsStorage.writeSetting(pluginID: self.pluginID, key: key, value: value.toString())
            }
        }
        ctx.setObject(writeSettingBlock, forKeyedSubscript: "__laWriteSetting" as NSString)

        // Timers
        let setTimeoutBlock: @convention(block) (JSValue, JSValue) -> Int = { [weak self] callback, delayValue in
            guard let self, !self.isInvalidated else { return 0 }
            let rawDelay = delayValue.isNumber ? delayValue.toDouble() : 0
            let clampedMs = rawDelay.isFinite ? max(0, min(rawDelay, 86_400_000)) : 0
            let timerID = self.allocateID()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.isInvalidated else { return }
                guard self.timers.removeValue(forKey: timerID) != nil else { return }
                callback.call(withArguments: [])
            }
            self.timers[timerID] = item
            self.queue.asyncAfter(deadline: .now() + (clampedMs / 1000.0), execute: item)
            return timerID
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "__laSetTimeout" as NSString)

        let clearTimeoutBlock: @convention(block) (JSValue) -> Void = { [weak self] idValue in
            guard let self, idValue.isNumber else { return }
            let timerID = Int(idValue.toInt32())
            self.timers.removeValue(forKey: timerID)?.cancel()
        }
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "__laClearTimeout" as NSString)

        // Crypto: Hash
        let hashCreateBlock: @convention(block) (String) -> Int = { [weak self] algorithm in
            guard let self, let ctx = JSContext.current() else { return -1 }
            guard let state = HashState(algorithm: algorithm) else {
                ctx.exception = JSValue(newErrorFromMessage: "Digest method not supported: \(algorithm)", in: ctx)
                return -1
            }
            let handle = self.allocateID()
            self.hashers[handle] = state
            return handle
        }
        ctx.setObject(hashCreateBlock, forKeyedSubscript: "__laHashCreate" as NSString)

        let hashUpdateBlock: @convention(block) (Int, String) -> Void = { [weak self] handle, base64Data in
            guard let self, let ctx = JSContext.current() else { return }
            guard var state = self.hashers[handle] else {
                ctx.exception = JSValue(newErrorFromMessage: "Hash already finalized or invalid", in: ctx)
                return
            }
            guard let data = Data(base64Encoded: base64Data) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid hash input bytes", in: ctx)
                return
            }
            state.update(data)
            self.hashers[handle] = state
        }
        ctx.setObject(hashUpdateBlock, forKeyedSubscript: "__laHashUpdate" as NSString)

        let hashDigestBlock: @convention(block) (Int) -> String = { [weak self] handle in
            guard let self, let ctx = JSContext.current() else { return "" }
            guard let state = self.hashers.removeValue(forKey: handle) else {
                ctx.exception = JSValue(newErrorFromMessage: "Digest already called", in: ctx)
                return ""
            }
            return state.finalize().base64EncodedString()
        }
        ctx.setObject(hashDigestBlock, forKeyedSubscript: "__laHashDigest" as NSString)

        // Crypto: HMAC
        let hmacCreateBlock: @convention(block) (String, String) -> Int = { [weak self] algorithm, keyBase64 in
            guard let self, let ctx = JSContext.current() else { return -1 }
            guard let keyData = Data(base64Encoded: keyBase64) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid HMAC key bytes", in: ctx)
                return -1
            }
            guard let state = HmacState(algorithm: algorithm, key: keyData) else {
                ctx.exception = JSValue(newErrorFromMessage: "HMAC algorithm not supported: \(algorithm)", in: ctx)
                return -1
            }
            let handle = self.allocateID()
            self.hmacs[handle] = state
            return handle
        }
        ctx.setObject(hmacCreateBlock, forKeyedSubscript: "__laHmacCreate" as NSString)

        let hmacUpdateBlock: @convention(block) (Int, String) -> Void = { [weak self] handle, base64Data in
            guard let self, let ctx = JSContext.current() else { return }
            guard var state = self.hmacs[handle] else {
                ctx.exception = JSValue(newErrorFromMessage: "HMAC already finalized or invalid", in: ctx)
                return
            }
            guard let data = Data(base64Encoded: base64Data) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid HMAC input bytes", in: ctx)
                return
            }
            state.update(data)
            self.hmacs[handle] = state
        }
        ctx.setObject(hmacUpdateBlock, forKeyedSubscript: "__laHmacUpdate" as NSString)

        let hmacDigestBlock: @convention(block) (Int) -> String = { [weak self] handle in
            guard let self, let ctx = JSContext.current() else { return "" }
            guard let state = self.hmacs.removeValue(forKey: handle) else {
                ctx.exception = JSValue(newErrorFromMessage: "Digest already called", in: ctx)
                return ""
            }
            return state.finalize().base64EncodedString()
        }
        ctx.setObject(hmacDigestBlock, forKeyedSubscript: "__laHmacDigest" as NSString)

        // Crypto: Cipher / Decipher (CommonCrypto AES)
        let cipherCreateBlock: @convention(block) (String, Bool, String, JSValue) -> Int = { [weak self] algorithm, isEncrypt, keyBase64, ivValue in
            guard let self, let ctx = JSContext.current() else { return -1 }
            guard let keyData = Data(base64Encoded: keyBase64) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid cipher key bytes", in: ctx)
                return -1
            }
            let ivData: Data?
            if ivValue.isNull || ivValue.isUndefined {
                ivData = nil
            } else if let ivB64 = ivValue.toString(), let decoded = Data(base64Encoded: ivB64) {
                ivData = decoded
            } else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid cipher IV bytes", in: ctx)
                return -1
            }
            do {
                let state = try CipherState(algorithm: algorithm, isEncrypt: isEncrypt, key: keyData, iv: ivData)
                let handle = self.allocateID()
                self.ciphers[handle] = state
                return handle
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                return -1
            }
        }
        ctx.setObject(cipherCreateBlock, forKeyedSubscript: "__laCipherCreate" as NSString)

        let cipherSetAutoPaddingBlock: @convention(block) (Int, Bool) -> Void = { [weak self] handle, autoPadding in
            guard let self, let state = self.ciphers[handle] else { return }
            if state.cryptor == nil {
                state.autoPadding = autoPadding
            }
        }
        ctx.setObject(cipherSetAutoPaddingBlock, forKeyedSubscript: "__laCipherSetAutoPadding" as NSString)

        let cipherUpdateBlock: @convention(block) (Int, String) -> String = { [weak self] handle, base64Data in
            guard let self, let ctx = JSContext.current() else { return "" }
            guard let state = self.ciphers[handle] else {
                ctx.exception = JSValue(newErrorFromMessage: "Cipher already finalized or invalid", in: ctx)
                return ""
            }
            guard let input = Data(base64Encoded: base64Data) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid cipher input bytes", in: ctx)
                return ""
            }
            do {
                return try state.update(input).base64EncodedString()
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                return ""
            }
        }
        ctx.setObject(cipherUpdateBlock, forKeyedSubscript: "__laCipherUpdate" as NSString)

        let cipherFinalBlock: @convention(block) (Int) -> String = { [weak self] handle in
            guard let self, let ctx = JSContext.current() else { return "" }
            guard let state = self.ciphers.removeValue(forKey: handle) else {
                ctx.exception = JSValue(newErrorFromMessage: "Cipher already finalized or invalid", in: ctx)
                return ""
            }
            do {
                return try state.finalize().base64EncodedString()
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                return ""
            }
        }
        ctx.setObject(cipherFinalBlock, forKeyedSubscript: "__laCipherFinal" as NSString)

        // Crypto: Random
        let randomBytesBlock: @convention(block) (Int) -> String = { count in
            guard let ctx = JSContext.current() else { return "" }
            guard count >= 0, count <= 64 * 1024 * 1024 else {
                ctx.exception = JSValue(newErrorFromMessage: "randomBytes size out of range", in: ctx)
                return ""
            }
            if count == 0 { return "" }
            var data = Data(count: count)
            let status = data.withUnsafeMutableBytes { rawBuffer -> Int32 in
                guard let base = rawBuffer.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, count, base)
            }
            guard status == errSecSuccess else {
                ctx.exception = JSValue(newErrorFromMessage: "SecRandomCopyBytes failed", in: ctx)
                return ""
            }
            return data.base64EncodedString()
        }
        ctx.setObject(randomBytesBlock, forKeyedSubscript: "__laRandomBytes" as NSString)

        let randomUUIDBlock: @convention(block) () -> String = {
            UUID().uuidString.lowercased()
        }
        ctx.setObject(randomUUIDBlock, forKeyedSubscript: "__laRandomUUID" as NSString)

        // Zlib: RFC 1950 deflate / inflate backed by macOS libz
        let zlibDeflateBlock: @convention(block) (String, Int, Int, Int, Int) -> String = {
            base64Input, level, strategy, windowBits, memLevel in
            guard let ctx = JSContext.current() else { return "" }
            guard let input = Data(base64Encoded: base64Input) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid zlib deflate input bytes", in: ctx)
                return ""
            }
            do {
                let output = try ZlibHelper.deflate(
                    input,
                    level: Int32(level),
                    strategy: Int32(strategy),
                    windowBits: Int32(windowBits),
                    memLevel: Int32(memLevel)
                )
                return output.base64EncodedString()
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                return ""
            }
        }
        ctx.setObject(zlibDeflateBlock, forKeyedSubscript: "__laZlibDeflate" as NSString)

        let zlibInflateBlock: @convention(block) (String, Int, Int) -> String = {
            base64Input, windowBits, maxOutputBytes in
            guard let ctx = JSContext.current() else { return "" }
            guard let input = Data(base64Encoded: base64Input) else {
                ctx.exception = JSValue(newErrorFromMessage: "Invalid zlib inflate input bytes", in: ctx)
                return ""
            }
            do {
                let output = try ZlibHelper.inflate(
                    input,
                    windowBits: Int32(windowBits),
                    maxOutputBytes: maxOutputBytes > 0 ? maxOutputBytes : ZlibHelper.defaultMaxOutputBytes
                )
                return output.base64EncodedString()
            } catch {
                ctx.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: ctx)
                return ""
            }
        }
        ctx.setObject(zlibInflateBlock, forKeyedSubscript: "__laZlibInflate" as NSString)

        // Network: fetch backed by injectable URLSession
        let fetchBlock: @convention(block) (String, String, JSValue, JSValue, String, JSValue, JSValue) -> Void = {
            [weak self] urlString, method, headersValue, bodyBase64Value, redirectMode, resolve, reject in
            guard let self, !self.isInvalidated else {
                reject.call(withArguments: ["Plugin runtime is inactive"])
                return
            }
            guard let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil,
                  (scheme == "https" ||
                   (self.allowInsecureHTTP && scheme == "http") ||
                   (self.isPlatform && scheme == "http" && Self.isLoopbackHost(host))) else {
                reject.call(withArguments: ["Disallowed or invalid fetch URL: \(urlString)"])
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = method.isEmpty ? "GET" : method.uppercased()
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData

            if let headerPairs = headersValue.toArray() as? [[String]] {
                for pair in headerPairs where pair.count == 2 {
                    request.setValue(pair[1], forHTTPHeaderField: pair[0])
                }
            }
            if !bodyBase64Value.isNull && !bodyBase64Value.isUndefined,
               let bodyB64 = bodyBase64Value.toString(),
               let bodyData = Data(base64Encoded: bodyB64) {
                request.httpBody = bodyData
            }

            let isManualRedirect = redirectMode.lowercased() == "manual"
            let manualRedirectDelegate = isManualRedirect ? ManualRedirectDelegate() : nil
            let taskID = self.allocateID()
            let task = self.urlSession.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                self.queue.async {
                    guard !self.isInvalidated else { return }
                    guard self.tasks.removeValue(forKey: taskID) != nil else { return }
                    if let error {
                        reject.call(withArguments: [error.localizedDescription])
                        return
                    }
                    guard let http = (response as? HTTPURLResponse) ?? manualRedirectDelegate?.capturedResponse else {
                        reject.call(withArguments: ["Non-HTTP response received"])
                        return
                    }
                    if let finalURL = http.url,
                       let finalScheme = finalURL.scheme?.lowercased(),
                       let finalHost = finalURL.host,
                       !(finalScheme == "https" ||
                         (self.allowInsecureHTTP && finalScheme == "http") ||
                         (self.isPlatform && finalScheme == "http" && Self.isLoopbackHost(finalHost))) {
                        reject.call(withArguments: ["Redirected to disallowed URL"])
                        return
                    }
                    let body = data ?? Data()
                    guard body.count <= PluginJSCRuntime.maxFetchBytes else {
                        reject.call(withArguments: ["Fetch response exceeds size limit"])
                        return
                    }
                    var headersList: [[String]] = []
                    var setCookies: [String] = []
                    for (rawKey, rawValue) in http.allHeaderFields {
                        let key = String(describing: rawKey)
                        if key.lowercased() == "set-cookie" {
                            if let values = rawValue as? [String] {
                                for value in values where !value.isEmpty {
                                    setCookies.append(value)
                                    headersList.append([key, value])
                                }
                            } else {
                                let value = String(describing: rawValue)
                                setCookies.append(contentsOf: Self.splitSetCookieHeader(value))
                                headersList.append([key, value])
                            }
                        } else {
                            let value = String(describing: rawValue)
                            headersList.append([key, value])
                        }
                    }
                    let payload: [String: Any] = [
                        "status": http.statusCode,
                        "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                        "url": http.url?.absoluteString ?? url.absoluteString,
                        "headers": headersList,
                        "setCookies": setCookies,
                        "bodyBase64": body.base64EncodedString()
                    ]
                    resolve.call(withArguments: [payload])
                }
            }
            if let manualRedirectDelegate {
                task.delegate = manualRedirectDelegate
            }
            self.tasks[taskID] = task
            task.resume()
        }
        ctx.setObject(fetchBlock, forKeyedSubscript: "__laFetch" as NSString)
    }

    static func splitSetCookieHeader(_ header: String) -> [String] {
        var cookies: [String] = []
        var currentStart = header.startIndex
        var index = header.startIndex
        while index < header.endIndex {
            if header[index] == "," {
                var next = header.index(after: index)
                while next < header.endIndex, header[next] == " " || header[next] == "\t" {
                    next = header.index(after: next)
                }
                if isStartOfCookiePair(header[next...]) {
                    let segment = header[currentStart..<index].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !segment.isEmpty {
                        cookies.append(segment)
                    }
                    currentStart = next
                    index = next
                    continue
                }
            }
            index = header.index(after: index)
        }
        let tail = header[currentStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            cookies.append(tail)
        }
        return cookies
    }

    private static func isStartOfCookiePair(_ slice: Substring) -> Bool {
        var seenChar = false
        for ch in slice {
            if ch == "=" {
                return seenChar
            }
            if ch == ";" || ch == "," || ch.isWhitespace {
                return false
            }
            seenChar = true
        }
        return false
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]"
    }

    private static func mapError(code: String) -> PluginError {
        switch code {
        case "INCOMPATIBLE": return .incompatible
        case "LOGIN": return .login
        case "UNSUPPORTED": return .unsupported
        case "INVALID_REQUEST": return .invalidRequest
        case "INVALID_RESULT": return .invalidResult
        default: return .failed
        }
    }

    // MARK: - JS Host Environment Bootstrap

    private static let bootstrapJS = #"""
    (function(global) {
      'use strict';

      // ---------- Console ----------
      function makeLogFn(level) {
        return function() {
          try {
            if (typeof global.__laLog === 'function') {
              var parts = [];
              for (var i = 0; i < arguments.length; i++) {
                var a = arguments[i];
                if (typeof a === 'string') parts.push(a);
                else {
                  try { parts.push(JSON.stringify(a)); } catch (_) { parts.push(String(a)); }
                }
              }
              global.__laLog(level, parts.join(' '));
            }
          } catch (_) {}
        };
      }
      var consoleObj = {
        debug: makeLogFn('debug'),
        info: makeLogFn('info'),
        log: makeLogFn('info'),
        warn: makeLogFn('warn'),
        error: makeLogFn('error'),
        trace: makeLogFn('debug'),
        dir: makeLogFn('debug'),
        table: makeLogFn('debug')
      };
      global.console = consoleObj;

      // ---------- Timers & Microtasks ----------
      global.setTimeout = function(fn, delay) {
        if (typeof fn !== 'function') throw new TypeError('setTimeout callback must be a function');
        var args = Array.prototype.slice.call(arguments, 2);
        return global.__laSetTimeout(function() { fn.apply(undefined, args); }, Number(delay) || 0);
      };
      global.clearTimeout = function(id) {
        global.__laClearTimeout(Number(id) || 0);
      };
      global.queueMicrotask = function(fn) {
        if (typeof fn !== 'function') throw new TypeError('queueMicrotask callback must be a function');
        Promise.resolve().then(fn);
      };
      global.process = {
        nextTick: function(fn) {
          if (typeof fn !== 'function') throw new TypeError('process.nextTick callback must be a function');
          var args = Array.prototype.slice.call(arguments, 1);
          Promise.resolve().then(function() { fn.apply(undefined, args); });
        },
        env: {},
        platform: 'darwin',
        versions: {}
      };

      // ---------- Base64 helpers ----------
      var B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      var B64_LOOKUP = new Uint8Array(256);
      for (var i = 0; i < 256; i++) B64_LOOKUP[i] = 255;
      for (var i = 0; i < B64_CHARS.length; i++) B64_LOOKUP[B64_CHARS.charCodeAt(i)] = i;

      function bytesToBase64(bytes) {
        var len = bytes.length;
        var out = '';
        for (var i = 0; i < len; i += 3) {
          var b0 = bytes[i];
          var b1 = i + 1 < len ? bytes[i + 1] : 0;
          var b2 = i + 2 < len ? bytes[i + 2] : 0;
          var n = (b0 << 16) | (b1 << 8) | b2;
          out += B64_CHARS[(n >> 18) & 63];
          out += B64_CHARS[(n >> 12) & 63];
          out += i + 1 < len ? B64_CHARS[(n >> 6) & 63] : '=';
          out += i + 2 < len ? B64_CHARS[n & 63] : '=';
        }
        return out;
      }

      function base64ToBytes(input) {
        var clean = String(input).replace(/[\s]/g, '').replace(/-/g, '+').replace(/_/g, '/');
        if (!clean.length) return new Uint8Array(0);
        while (clean.length % 4 !== 0) clean += '=';
        var pad = clean.endsWith('==') ? 2 : (clean.endsWith('=') ? 1 : 0);
        var outLen = (clean.length / 4) * 3 - pad;
        var out = new Uint8Array(outLen);
        var o = 0;
        for (var i = 0; i < clean.length; i += 4) {
          var c0 = B64_LOOKUP[clean.charCodeAt(i)];
          var c1 = B64_LOOKUP[clean.charCodeAt(i + 1)];
          var c2 = clean.charCodeAt(i + 2) === 61 ? 0 : B64_LOOKUP[clean.charCodeAt(i + 2)];
          var c3 = clean.charCodeAt(i + 3) === 61 ? 0 : B64_LOOKUP[clean.charCodeAt(i + 3)];
          var n = (c0 << 18) | (c1 << 12) | (c2 << 6) | c3;
          if (o < outLen) out[o++] = (n >> 16) & 255;
          if (o < outLen) out[o++] = (n >> 8) & 255;
          if (o < outLen) out[o++] = n & 255;
        }
        return out;
      }

      function bytesToHex(bytes) {
        var hex = '';
        for (var i = 0; i < bytes.length; i++) {
          var h = bytes[i].toString(16);
          hex += h.length === 1 ? '0' + h : h;
        }
        return hex;
      }

      function hexToBytes(input) {
        var str = String(input);
        var len = Math.floor(str.length / 2);
        var out = new Uint8Array(len);
        for (var i = 0; i < len; i++) {
          var byte = parseInt(str.slice(i * 2, i * 2 + 2), 16);
          if (isNaN(byte)) return out.subarray(0, i);
          out[i] = byte;
        }
        return out;
      }

      function utf8ToBytes(str) {
        str = String(str);
        if (!str.length) return new Uint8Array(0);
        var out = [];
        for (var i = 0; i < str.length; i++) {
          var code = str.charCodeAt(i);
          if (code < 0x80) {
            out.push(code);
          } else if (code < 0x800) {
            out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
          } else if (code >= 0xd800 && code <= 0xdbff) {
            if (i + 1 < str.length) {
              var next = str.charCodeAt(i + 1);
              if (next >= 0xdc00 && next <= 0xdfff) {
                var cp = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
                out.push(
                  0xf0 | (cp >> 18),
                  0x80 | ((cp >> 12) & 0x3f),
                  0x80 | ((cp >> 6) & 0x3f),
                  0x80 | (cp & 0x3f)
                );
                i++;
                continue;
              }
            }
            out.push(0xef, 0xbf, 0xbd);
          } else if (code >= 0xdc00 && code <= 0xdfff) {
            out.push(0xef, 0xbf, 0xbd);
          } else {
            out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
          }
        }
        return new Uint8Array(out);
      }

      function bytesToUtf8(bytes) {
        if (!bytes.length) return '';
        var out = '';
        var i = 0;
        var len = bytes.length;
        while (i < len) {
          var b0 = bytes[i++];
          if (b0 < 0x80) {
            out += String.fromCharCode(b0);
          } else if ((b0 & 0xe0) === 0xc0 && i < len) {
            var b1 = bytes[i++];
            out += String.fromCharCode(((b0 & 0x1f) << 6) | (b1 & 0x3f));
          } else if ((b0 & 0xf0) === 0xe0 && i + 1 < len) {
            var b1 = bytes[i++], b2 = bytes[i++];
            out += String.fromCharCode(((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f));
          } else if ((b0 & 0xf8) === 0xf0 && i + 2 < len) {
            var b1 = bytes[i++], b2 = bytes[i++], b3 = bytes[i++];
            var cp = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
            cp -= 0x10000;
            out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
          } else {
            out += '\ufffd';
          }
        }
        return out;
      }

      function latin1ToBytes(str) {
        str = String(str);
        var out = new Uint8Array(str.length);
        for (var i = 0; i < str.length; i++) out[i] = str.charCodeAt(i) & 0xff;
        return out;
      }

      function bytesToLatin1(bytes) {
        var out = '';
        for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
        return out;
      }

      function normalizeEncoding(enc) {
        if (!enc) return 'utf8';
        var e = String(enc).toLowerCase();
        if (e === 'utf-8' || e === 'utf8') return 'utf8';
        if (e === 'base64') return 'base64';
        if (e === 'base64url') return 'base64url';
        if (e === 'hex') return 'hex';
        if (e === 'latin1' || e === 'binary' || e === 'iso-8859-1') return 'latin1';
        if (e === 'ascii') return 'ascii';
        throw new TypeError('Unknown encoding: ' + enc);
      }

      function stringToBytes(str, encoding) {
        var enc = normalizeEncoding(encoding);
        if (enc === 'utf8') return utf8ToBytes(str);
        if (enc === 'base64' || enc === 'base64url') return base64ToBytes(str);
        if (enc === 'hex') return hexToBytes(str);
        if (enc === 'latin1' || enc === 'ascii') return latin1ToBytes(str);
        return utf8ToBytes(str);
      }

      function bytesToString(bytes, encoding) {
        var enc = normalizeEncoding(encoding);
        if (enc === 'utf8') return bytesToUtf8(bytes);
        if (enc === 'base64') return bytesToBase64(bytes);
        if (enc === 'base64url') return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
        if (enc === 'hex') return bytesToHex(bytes);
        if (enc === 'latin1') return bytesToLatin1(bytes);
        if (enc === 'ascii') {
          var out = '';
          for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i] & 0x7f);
          return out;
        }
        return bytesToUtf8(bytes);
      }

      function toUint8Array(value, encoding) {
        if (value instanceof Uint8Array) return value;
        if (value instanceof ArrayBuffer) return new Uint8Array(value);
        if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
        if (typeof value === 'string') return stringToBytes(value, encoding);
        if (Array.isArray(value)) return new Uint8Array(value);
        throw new TypeError('Expected string, Buffer, TypedArray, or ArrayBuffer');
      }

      // ---------- Buffer ----------
      class Buffer extends Uint8Array {
        toString(encoding, start, end) {
          var s = start === undefined ? 0 : Math.max(0, start | 0);
          var e = end === undefined ? this.length : Math.min(this.length, end | 0);
          if (e <= s) return '';
          var view = s === 0 && e === this.length ? this : this.subarray(s, e);
          return bytesToString(view, encoding || 'utf8');
        }
        slice(start, end) {
          var len = this.length;
          var s = start === undefined ? 0 : (start < 0 ? Math.max(len + start, 0) : Math.min(start, len));
          var e = end === undefined ? len : (end < 0 ? Math.max(len + end, 0) : Math.min(end, len));
          if (e < s) e = s;
          return new Buffer(this.buffer, this.byteOffset + s, e - s);
        }
        equals(other) {
          if (!(other instanceof Uint8Array) || other.length !== this.length) return false;
          for (var i = 0; i < this.length; i++) {
            if (this[i] !== other[i]) return false;
          }
          return true;
        }
        copy(target, targetStart, sourceStart, sourceEnd) {
          targetStart = targetStart || 0;
          sourceStart = sourceStart || 0;
          sourceEnd = sourceEnd === undefined ? this.length : sourceEnd;
          var slice = this.subarray(sourceStart, sourceEnd);
          var count = Math.min(slice.length, Math.max(0, target.length - targetStart));
          if (count > 0) target.set(slice.subarray(0, count), targetStart);
          return count;
        }
        toJSON() {
          return { type: 'Buffer', data: Array.prototype.slice.call(this) };
        }
        fill(value, offset, end, encoding) {
          offset = offset === undefined ? 0 : offset;
          end = end === undefined ? this.length : end;
          if (typeof value === 'string') {
            var bytes = stringToBytes(value, encoding || 'utf8');
            if (bytes.length > 0) {
              for (var i = offset; i < end; i++) this[i] = bytes[(i - offset) % bytes.length];
            }
          } else {
            super.fill(Number(value) & 0xff, offset, end);
          }
          return this;
        }
        readUInt8(offset) { return this[offset >>> 0]; }
        writeUInt8(value, offset) { this[offset >>> 0] = value & 0xff; return (offset >>> 0) + 1; }
        readUInt16BE(offset) {
          var o = offset >>> 0;
          return (this[o] << 8) | this[o + 1];
        }
        readUInt16LE(offset) {
          var o = offset >>> 0;
          return this[o] | (this[o + 1] << 8);
        }
        readUInt32BE(offset) {
          var o = offset >>> 0;
          return (this[o] * 0x1000000) + ((this[o + 1] << 16) | (this[o + 2] << 8) | this[o + 3]);
        }
        readUInt32LE(offset) {
          var o = offset >>> 0;
          return (this[o] | (this[o + 1] << 8) | (this[o + 2] << 16)) + (this[o + 3] * 0x1000000);
        }
        writeUInt16BE(value, offset) {
          var o = offset >>> 0;
          this[o] = (value >>> 8) & 0xff;
          this[o + 1] = value & 0xff;
          return o + 2;
        }
        writeUInt16LE(value, offset) {
          var o = offset >>> 0;
          this[o] = value & 0xff;
          this[o + 1] = (value >>> 8) & 0xff;
          return o + 2;
        }
        writeUInt32BE(value, offset) {
          var o = offset >>> 0;
          this[o] = (value >>> 24) & 0xff;
          this[o + 1] = (value >>> 16) & 0xff;
          this[o + 2] = (value >>> 8) & 0xff;
          this[o + 3] = value & 0xff;
          return o + 4;
        }
        writeUInt32LE(value, offset) {
          var o = offset >>> 0;
          this[o] = value & 0xff;
          this[o + 1] = (value >>> 8) & 0xff;
          this[o + 2] = (value >>> 16) & 0xff;
          this[o + 3] = (value >>> 24) & 0xff;
          return o + 4;
        }
        readInt32BE(offset) {
          var o = offset >>> 0;
          return ((this[o] << 24) | (this[o + 1] << 16) | (this[o + 2] << 8) | this[o + 3]) | 0;
        }
        readInt32LE(offset) {
          var o = offset >>> 0;
          return (this[o] | (this[o + 1] << 8) | (this[o + 2] << 16) | (this[o + 3] << 24)) | 0;
        }
        writeInt32BE(value, offset) {
          var o = offset >>> 0;
          var v = value | 0;
          this[o] = (v >>> 24) & 0xff;
          this[o + 1] = (v >>> 16) & 0xff;
          this[o + 2] = (v >>> 8) & 0xff;
          this[o + 3] = v & 0xff;
          return o + 4;
        }
        writeInt32LE(value, offset) {
          var o = offset >>> 0;
          var v = value | 0;
          this[o] = v & 0xff;
          this[o + 1] = (v >>> 8) & 0xff;
          this[o + 2] = (v >>> 16) & 0xff;
          this[o + 3] = (v >>> 24) & 0xff;
          return o + 4;
        }
        static from(value, encodingOrOffset, length) {
          if (typeof value === 'string') {
            var bytes = stringToBytes(value, encodingOrOffset || 'utf8');
            var buf = new Buffer(bytes.length);
            buf.set(bytes);
            return buf;
          }
          if (value instanceof ArrayBuffer) {
            var off = encodingOrOffset || 0;
            var len = length === undefined ? value.byteLength - off : length;
            return new Buffer(value, off, len);
          }
          if (ArrayBuffer.isView(value)) {
            var view = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
            var copy = new Buffer(view.length);
            copy.set(view);
            return copy;
          }
          if (Array.isArray(value)) {
            var arr = new Buffer(value.length);
            for (var i = 0; i < value.length; i++) arr[i] = value[i] & 0xff;
            return arr;
          }
          if (value && typeof value === 'object' && value.type === 'Buffer' && Array.isArray(value.data)) {
            return Buffer.from(value.data);
          }
          throw new TypeError('The first argument must be a string, Buffer, ArrayBuffer, or Array');
        }
        static alloc(size, fill, encoding) {
          var buf = new Buffer(size | 0);
          if (fill !== undefined) buf.fill(fill, 0, buf.length, encoding);
          return buf;
        }
        static allocUnsafe(size) {
          return new Buffer(size | 0);
        }
        static concat(list, totalLength) {
          if (!Array.isArray(list)) throw new TypeError('The "list" argument must be an instance of Array');
          if (list.length === 0) return Buffer.alloc(0);
          var len = totalLength;
          if (len === undefined) {
            len = 0;
            for (var i = 0; i < list.length; i++) len += list[i].length;
          }
          var out = new Buffer(len);
          var pos = 0;
          for (var i = 0; i < list.length && pos < len; i++) {
            var item = list[i];
            var view = item instanceof Uint8Array ? item : new Uint8Array(item);
            var copyLen = Math.min(view.length, len - pos);
            out.set(view.subarray(0, copyLen), pos);
            pos += copyLen;
          }
          return out;
        }
        static isBuffer(obj) {
          return obj instanceof Buffer;
        }
        static isEncoding(encoding) {
          try { normalizeEncoding(encoding); return true; } catch (_) { return false; }
        }
        static byteLength(value, encoding) {
          if (typeof value === 'string') return stringToBytes(value, encoding || 'utf8').length;
          if (value instanceof ArrayBuffer) return value.byteLength;
          if (ArrayBuffer.isView(value)) return value.byteLength;
          return 0;
        }
      }
      var BUFFER_K_MAX_LENGTH = 2147483647;
      Buffer.kMaxLength = BUFFER_K_MAX_LENGTH;
      global.Buffer = Buffer;

      // ---------- atob / btoa ----------
      global.btoa = function(str) {
        str = String(str);
        var bytes = new Uint8Array(str.length);
        for (var i = 0; i < str.length; i++) {
          var code = str.charCodeAt(i);
          if (code > 255) throw new Error('InvalidCharacterError: btoa input contains non-Latin1 character');
          bytes[i] = code;
        }
        return bytesToBase64(bytes);
      };
      global.atob = function(b64) {
        return bytesToLatin1(base64ToBytes(String(b64)));
      };

      // ---------- TextEncoder / TextDecoder ----------
      class TextEncoder {
        get encoding() { return 'utf-8'; }
        encode(input) { return utf8ToBytes(input === undefined ? '' : String(input)); }
        encodeInto(source, destination) {
          var encoded = utf8ToBytes(source);
          var written = Math.min(encoded.length, destination.length);
          destination.set(encoded.subarray(0, written), 0);
          return { read: source.length, written: written };
        }
      }
      class TextDecoder {
        constructor(label) {
          this.encoding = String(label || 'utf-8').toLowerCase();
        }
        decode(input) {
          if (input === undefined || input === null) return '';
          var bytes = toUint8Array(input);
          if (this.encoding === 'latin1' || this.encoding === 'iso-8859-1') return bytesToLatin1(bytes);
          return bytesToUtf8(bytes);
        }
      }
      global.TextEncoder = TextEncoder;
      global.TextDecoder = TextDecoder;

      // ---------- URLSearchParams & URL ----------
      function encodeFormComponent(str) {
        return encodeURIComponent(String(str))
          .replace(/!/g, '%21')
          .replace(/'/g, '%27')
          .replace(/\(/g, '%28')
          .replace(/\)/g, '%29')
          .replace(/\*/g, '%2A')
          .replace(/%20/g, '+');
      }
      function decodeFormComponent(str) {
        var s = String(str).replace(/\+/g, ' ');
        try { return decodeURIComponent(s); } catch (_) { return s; }
      }

      class URLSearchParams {
        constructor(init) {
          this._pairs = [];
          this._onChange = null;
          if (init instanceof URLSearchParams) {
            for (var i = 0; i < init._pairs.length; i++) {
              this._pairs.push([init._pairs[i][0], init._pairs[i][1]]);
            }
          } else if (typeof init === 'string') {
            var q = init.startsWith('?') ? init.slice(1) : init;
            if (q.length > 0) {
              var parts = q.split('&');
              for (var i = 0; i < parts.length; i++) {
                var part = parts[i];
                if (!part) continue;
                var eq = part.indexOf('=');
                if (eq === -1) this._pairs.push([decodeFormComponent(part), '']);
                else this._pairs.push([decodeFormComponent(part.slice(0, eq)), decodeFormComponent(part.slice(eq + 1))]);
              }
            }
          } else if (Array.isArray(init)) {
            for (var i = 0; i < init.length; i++) {
              if (Array.isArray(init[i]) && init[i].length >= 2) {
                this._pairs.push([String(init[i][0]), String(init[i][1])]);
              }
            }
          } else if (init && typeof init === 'object') {
            var keys = Object.keys(init);
            for (var i = 0; i < keys.length; i++) {
              this._pairs.push([keys[i], String(init[keys[i]])]);
            }
          }
        }
        _notify() {
          if (typeof this._onChange === 'function') this._onChange();
        }
        get size() { return this._pairs.length; }
        append(name, value) {
          this._pairs.push([String(name), String(value)]);
          this._notify();
        }
        delete(name, value) {
          var k = String(name);
          var hasVal = value !== undefined;
          var v = hasVal ? String(value) : '';
          this._pairs = this._pairs.filter(function(p) { return p[0] !== k || (hasVal && p[1] !== v); });
          this._notify();
        }
        get(name) {
          var k = String(name);
          for (var i = 0; i < this._pairs.length; i++) {
            if (this._pairs[i][0] === k) return this._pairs[i][1];
          }
          return null;
        }
        getAll(name) {
          var k = String(name);
          var out = [];
          for (var i = 0; i < this._pairs.length; i++) {
            if (this._pairs[i][0] === k) out.push(this._pairs[i][1]);
          }
          return out;
        }
        has(name, value) {
          var k = String(name);
          var hasVal = value !== undefined;
          var v = hasVal ? String(value) : '';
          for (var i = 0; i < this._pairs.length; i++) {
            if (this._pairs[i][0] === k && (!hasVal || this._pairs[i][1] === v)) return true;
          }
          return false;
        }
        set(name, value) {
          var k = String(name), v = String(value);
          var found = false;
          var next = [];
          for (var i = 0; i < this._pairs.length; i++) {
            if (this._pairs[i][0] === k) {
              if (!found) { next.push([k, v]); found = true; }
            } else {
              next.push(this._pairs[i]);
            }
          }
          if (!found) next.push([k, v]);
          this._pairs = next;
          this._notify();
        }
        sort() {
          this._pairs.sort(function(a, b) { return a[0] < b[0] ? -1 : (a[0] > b[0] ? 1 : 0); });
          this._notify();
        }
        keys() { return this._pairs.map(function(p) { return p[0]; })[Symbol.iterator](); }
        values() { return this._pairs.map(function(p) { return p[1]; })[Symbol.iterator](); }
        entries() { return this._pairs.map(function(p) { return [p[0], p[1]]; })[Symbol.iterator](); }
        [Symbol.iterator]() { return this.entries(); }
        forEach(callback, thisArg) {
          for (var i = 0; i < this._pairs.length; i++) {
            callback.call(thisArg, this._pairs[i][1], this._pairs[i][0], this);
          }
        }
        toString() {
          var out = [];
          for (var i = 0; i < this._pairs.length; i++) {
            out.push(encodeFormComponent(this._pairs[i][0]) + '=' + encodeFormComponent(this._pairs[i][1]));
          }
          return out.join('&');
        }
      }
      global.URLSearchParams = URLSearchParams;

      function removeDotSegments(path) {
        var segs = path.split('/');
        var out = [];
        for (var i = 0; i < segs.length; i++) {
          var s = segs[i];
          if (s === '..') { if (out.length > 1) out.pop(); }
          else if (s !== '.') out.push(s);
        }
        var res = out.join('/');
        return res.startsWith('/') ? res : '/' + res;
      }

      function parseURLString(input, base) {
        var str = String(input);
        var absMatch = str.match(/^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/);
        if (!absMatch) {
          if (base === undefined) throw new TypeError('Invalid URL: ' + str);
          var baseURL = base instanceof URL ? base : new URL(String(base));
          if (str.startsWith('//')) {
            return parseURLString(baseURL.protocol + str);
          }
          if (str.startsWith('/')) {
            return parseURLString(baseURL.origin + str);
          }
          if (str.startsWith('?')) {
            return parseURLString(baseURL.origin + baseURL.pathname + str);
          }
          if (str.startsWith('#')) {
            return parseURLString(baseURL.origin + baseURL.pathname + baseURL.search + str);
          }
          var baseDir = baseURL.pathname.slice(0, baseURL.pathname.lastIndexOf('/') + 1);
          var relPath = str, relSuffix = '';
          var qIdx = str.indexOf('?');
          var hIdx = str.indexOf('#');
          var cut = -1;
          if (qIdx !== -1 && hIdx !== -1) cut = Math.min(qIdx, hIdx);
          else if (qIdx !== -1) cut = qIdx;
          else if (hIdx !== -1) cut = hIdx;
          if (cut !== -1) {
            relPath = str.slice(0, cut);
            relSuffix = str.slice(cut);
          }
          return parseURLString(baseURL.origin + removeDotSegments(baseDir + relPath) + relSuffix);
        }
        var protocol = absMatch[1].toLowerCase() + ':';
        var authority = absMatch[2];
        var pathname = absMatch[3] || '/';
        var search = absMatch[4] || '';
        var hash = absMatch[5] || '';
        var username = '', password = '', hostPort = authority;
        var atIdx = authority.lastIndexOf('@');
        if (atIdx !== -1) {
          var userInfo = authority.slice(0, atIdx);
          hostPort = authority.slice(atIdx + 1);
          var colon = userInfo.indexOf(':');
          if (colon !== -1) {
            username = userInfo.slice(0, colon);
            password = userInfo.slice(colon + 1);
          } else {
            username = userInfo;
          }
        }
        var hostname = hostPort, port = '';
        if (hostPort.startsWith('[')) {
          var endBracket = hostPort.indexOf(']');
          if (endBracket !== -1) {
            hostname = hostPort.slice(0, endBracket + 1);
            if (hostPort[endBracket + 1] === ':') port = hostPort.slice(endBracket + 2);
          }
        } else {
          var portColon = hostPort.lastIndexOf(':');
          if (portColon !== -1) {
            hostname = hostPort.slice(0, portColon);
            port = hostPort.slice(portColon + 1);
          }
        }
        if ((protocol === 'https:' && port === '443') || (protocol === 'http:' && port === '80')) {
          port = '';
        }
        hostname = hostname.toLowerCase();
        pathname = removeDotSegments(pathname);
        if (search === '?') search = '';
        if (hash === '#') hash = '';
        return { protocol: protocol, username: username, password: password, hostname: hostname, port: port, pathname: pathname, search: search, hash: hash };
      }

      class URL {
        constructor(url, base) {
          var parsed = parseURLString(url, base);
          this.protocol = parsed.protocol;
          this.username = parsed.username;
          this.password = parsed.password;
          this.hostname = parsed.hostname;
          this.port = parsed.port;
          this.pathname = parsed.pathname;
          this._search = parsed.search;
          this.hash = parsed.hash;
          var self = this;
          this.searchParams = new URLSearchParams(parsed.search);
          this.searchParams._onChange = function() {
            var serialized = self.searchParams.toString();
            self._search = serialized ? '?' + serialized : '';
          };
        }
        get host() { return this.port ? this.hostname + ':' + this.port : this.hostname; }
        get origin() { return this.protocol + '//' + this.host; }
        get search() { return this._search; }
        set search(val) {
          var s = String(val);
          var normalized = s ? (s.startsWith('?') ? s : '?' + s) : '';
          this._search = normalized === '?' ? '' : normalized;
          var next = new URLSearchParams(this._search);
          this.searchParams._pairs = next._pairs;
        }
        get href() {
          var auth = '';
          if (this.username) {
            auth = this.username + (this.password ? ':' + this.password : '') + '@';
          }
          return this.protocol + '//' + auth + this.host + this.pathname + this._search + this.hash;
        }
        toString() { return this.href; }
        toJSON() { return this.href; }
      }
      global.URL = URL;

      // ---------- querystring module ----------
      var querystringModule = {
        stringify: function(obj, sep, eq) {
          sep = sep === undefined ? '&' : sep;
          eq = eq === undefined ? '=' : eq;
          if (!obj || typeof obj !== 'object') return '';
          var pairs = [];
          var keys = Object.keys(obj);
          for (var i = 0; i < keys.length; i++) {
            var k = keys[i];
            var v = obj[k];
            var ek = encodeURIComponent(k);
            if (Array.isArray(v)) {
              for (var j = 0; j < v.length; j++) pairs.push(ek + eq + encodeURIComponent(String(v[j])));
            } else if (v !== undefined) {
              pairs.push(ek + eq + encodeURIComponent(v === null ? '' : String(v)));
            }
          }
          return pairs.join(sep);
        },
        parse: function(str, sep, eq) {
          sep = sep === undefined ? '&' : sep;
          eq = eq === undefined ? '=' : eq;
          var obj = Object.create(null);
          if (typeof str !== 'string' || !str.length) return obj;
          var parts = str.split(sep);
          for (var i = 0; i < parts.length; i++) {
            var part = parts[i];
            if (!part) continue;
            var idx = part.indexOf(eq);
            var rawK = idx === -1 ? part : part.slice(0, idx);
            var rawV = idx === -1 ? '' : part.slice(idx + eq.length);
            var k = decodeFormComponent(rawK);
            var v = decodeFormComponent(rawV);
            if (Object.prototype.hasOwnProperty.call(obj, k)) {
              if (Array.isArray(obj[k])) obj[k].push(v);
              else obj[k] = [obj[k], v];
            } else {
              obj[k] = v;
            }
          }
          return obj;
        },
        escape: encodeURIComponent,
        unescape: decodeFormComponent
      };
      querystringModule.encode = querystringModule.stringify;
      querystringModule.decode = querystringModule.parse;

      // ---------- crypto module ----------
      function encodeCryptoOutput(base64, outputEncoding) {
        var bytes = base64 ? base64ToBytes(base64) : new Uint8Array(0);
        if (!outputEncoding || outputEncoding === 'buffer') {
          var buf = new Buffer(bytes.length);
          buf.set(bytes);
          return buf;
        }
        return bytesToString(bytes, outputEncoding);
      }

      function createHash(algorithm) {
        var handle = global.__laHashCreate(String(algorithm));
        return {
          update: function(data, inputEncoding) {
            var bytes = toUint8Array(data, inputEncoding || 'utf8');
            global.__laHashUpdate(handle, bytesToBase64(bytes));
            return this;
          },
          digest: function(encoding) {
            var b64 = global.__laHashDigest(handle);
            return encodeCryptoOutput(b64, encoding);
          }
        };
      }

      function createHmac(algorithm, key) {
        var keyBytes = toUint8Array(key, 'utf8');
        var handle = global.__laHmacCreate(String(algorithm), bytesToBase64(keyBytes));
        return {
          update: function(data, inputEncoding) {
            var bytes = toUint8Array(data, inputEncoding || 'utf8');
            global.__laHmacUpdate(handle, bytesToBase64(bytes));
            return this;
          },
          digest: function(encoding) {
            var b64 = global.__laHmacDigest(handle);
            return encodeCryptoOutput(b64, encoding);
          }
        };
      }

      function makeCipher(algorithm, isEncrypt, key, iv) {
        var keyBytes = toUint8Array(key, 'utf8');
        var ivB64 = null;
        if (iv !== null && iv !== undefined && iv !== '') {
          var ivBytes = toUint8Array(iv, 'utf8');
          if (ivBytes.length > 0) ivB64 = bytesToBase64(ivBytes);
        }
        var handle = global.__laCipherCreate(String(algorithm), isEncrypt, bytesToBase64(keyBytes), ivB64);
        return {
          setAutoPadding: function(autoPadding) {
            global.__laCipherSetAutoPadding(handle, autoPadding !== false);
            return this;
          },
          update: function(data, inputEncoding, outputEncoding) {
            var bytes = toUint8Array(data, inputEncoding || 'utf8');
            var b64 = global.__laCipherUpdate(handle, bytesToBase64(bytes));
            return encodeCryptoOutput(b64, outputEncoding);
          },
          final: function(outputEncoding) {
            var b64 = global.__laCipherFinal(handle);
            return encodeCryptoOutput(b64, outputEncoding);
          }
        };
      }

      var cryptoModule = {
        createHash: createHash,
        createHmac: createHmac,
        createCipheriv: function(algorithm, key, iv) { return makeCipher(algorithm, true, key, iv); },
        createDecipheriv: function(algorithm, key, iv) { return makeCipher(algorithm, false, key, iv); },
        randomBytes: function(size) {
          var b64 = global.__laRandomBytes(size | 0);
          return encodeCryptoOutput(b64);
        },
        randomUUID: function() { return global.__laRandomUUID(); }
      };

      // ---------- events, util, stream, assert, zlib, fs stub ----------
      function EventEmitter() {
        this._events = Object.create(null);
        this._maxListeners = 10;
      }
      EventEmitter.prototype._ensureEvents = function() {
        if (!this._events) this._events = Object.create(null);
        return this._events;
      };
      EventEmitter.prototype.setMaxListeners = function(n) {
        this._maxListeners = n;
        return this;
      };
      EventEmitter.prototype.getMaxListeners = function() {
        return this._maxListeners === undefined ? 10 : this._maxListeners;
      };
      EventEmitter.prototype.addListener = function(type, listener) {
        if (typeof listener !== 'function') throw new TypeError('The "listener" argument must be of type Function');
        var events = this._ensureEvents();
        if (!events[type]) events[type] = [];
        events[type].push(listener);
        return this;
      };
      EventEmitter.prototype.on = EventEmitter.prototype.addListener;
      EventEmitter.prototype.once = function(type, listener) {
        if (typeof listener !== 'function') throw new TypeError('The "listener" argument must be of type Function');
        var self = this;
        function wrapper() {
          self.removeListener(type, wrapper);
          return listener.apply(this, arguments);
        }
        wrapper.listener = listener;
        return this.addListener(type, wrapper);
      };
      EventEmitter.prototype.removeListener = function(type, listener) {
        var events = this._events;
        if (!events || !events[type]) return this;
        var list = events[type];
        for (var i = list.length - 1; i >= 0; i--) {
          if (list[i] === listener || list[i].listener === listener) {
            list.splice(i, 1);
            break;
          }
        }
        if (list.length === 0) delete events[type];
        return this;
      };
      EventEmitter.prototype.off = EventEmitter.prototype.removeListener;
      EventEmitter.prototype.removeAllListeners = function(type) {
        if (!this._events) return this;
        if (arguments.length === 0) this._events = Object.create(null);
        else delete this._events[type];
        return this;
      };
      EventEmitter.prototype.listeners = function(type) {
        return this._events && this._events[type] ? this._events[type].slice() : [];
      };
      EventEmitter.prototype.listenerCount = function(type) {
        return this._events && this._events[type] ? this._events[type].length : 0;
      };
      EventEmitter.prototype.eventNames = function() {
        return this._events ? Object.keys(this._events) : [];
      };
      EventEmitter.prototype.emit = function(type) {
        var args = Array.prototype.slice.call(arguments, 1);
        var events = this._events;
        var list = events && events[type];
        if (!list || list.length === 0) {
          if (type === 'error') {
            var err = args[0];
            if (err instanceof Error) throw err;
            throw new Error(err !== undefined ? String(err) : 'Unhandled error event');
          }
          return false;
        }
        var snapshot = list.slice();
        for (var i = 0; i < snapshot.length; i++) {
          snapshot[i].apply(this, args);
        }
        return true;
      };
      EventEmitter.EventEmitter = EventEmitter;
      EventEmitter.default = EventEmitter;

      var utilInspectCustom = Symbol.for('nodejs.util.inspect.custom');
      function utilInspect(value) {
        if (value && typeof value === 'object' && typeof value[utilInspectCustom] === 'function') {
          try { return String(value[utilInspectCustom]()); } catch (_) {}
        }
        if (typeof value === 'string') return JSON.stringify(value);
        if (value === null || value === undefined || typeof value === 'number' || typeof value === 'boolean' || typeof value === 'symbol' || typeof value === 'bigint') {
          return String(value);
        }
        if (typeof value === 'function') return '[Function' + (value.name ? ': ' + value.name : '') + ']';
        if (Buffer.isBuffer(value)) return '<Buffer ' + value.toString('hex') + '>';
        try { return JSON.stringify(value); } catch (_) { return String(value); }
      }
      utilInspect.custom = utilInspectCustom;

      function utilInherits(ctor, superCtor) {
        if (ctor === undefined || ctor === null) throw new TypeError('The constructor to "inherits" must not be null or undefined');
        if (superCtor === undefined || superCtor === null) throw new TypeError('The super constructor to "inherits" must not be null or undefined');
        if (superCtor.prototype === undefined) throw new TypeError('The super constructor to "inherits" must have a prototype');
        ctor.super_ = superCtor;
        ctor.prototype = Object.create(superCtor.prototype, {
          constructor: { value: ctor, enumerable: false, writable: true, configurable: true }
        });
      }

      function utilFormat(f) {
        if (typeof f !== 'string') {
          var parts = [];
          for (var i = 0; i < arguments.length; i++) parts.push(utilInspect(arguments[i]));
          return parts.join(' ');
        }
        var argIndex = 1;
        var args = arguments;
        var str = f.replace(/%[sdifj%]/g, function(match) {
          if (match === '%%') return '%';
          if (argIndex >= args.length) return match;
          var val = args[argIndex++];
          if (match === '%s') return String(val);
          if (match === '%d' || match === '%f') return String(Number(val));
          if (match === '%i') return String(parseInt(val, 10));
          if (match === '%j') {
            try { return JSON.stringify(val); } catch (_) { return '[Circular]'; }
          }
          return match;
        });
        while (argIndex < args.length) {
          var extra = args[argIndex++];
          str += ' ' + (typeof extra === 'string' ? extra : utilInspect(extra));
        }
        return str;
      }

      var utilModule = {
        inherits: utilInherits,
        inspect: utilInspect,
        deprecate: function(fn) { return fn; },
        format: utilFormat
      };

      function Stream() {
        EventEmitter.call(this);
      }
      utilInherits(Stream, EventEmitter);
      Stream.prototype.pipe = function(dest, options) {
        var source = this;
        function onData(chunk) {
          if (dest && typeof dest.write === 'function') dest.write(chunk);
        }
        function onEnd() {
          if (dest && typeof dest.end === 'function' && (!options || options.end !== false)) {
            dest.end();
          }
        }
        source.on('data', onData);
        source.on('end', onEnd);
        if (dest && typeof dest.emit === 'function') dest.emit('pipe', source);
        return dest;
      };
      Stream.prototype.destroy = function(err) {
        if (this.destroyed) return this;
        this.destroyed = true;
        if (err) this.emit('error', err);
        this.emit('close');
        return this;
      };
      function Readable() { Stream.call(this); this.readable = true; }
      utilInherits(Readable, Stream);
      function Writable() { Stream.call(this); this.writable = true; }
      utilInherits(Writable, Stream);
      function Duplex() { Stream.call(this); this.readable = true; this.writable = true; }
      utilInherits(Duplex, Stream);
      function Transform() { Duplex.call(this); }
      utilInherits(Transform, Duplex);
      function PassThrough() { Transform.call(this); }
      utilInherits(PassThrough, Transform);
      Stream.Stream = Stream;
      Stream.Readable = Readable;
      Stream.Writable = Writable;
      Stream.Duplex = Duplex;
      Stream.Transform = Transform;
      Stream.PassThrough = PassThrough;

      function assertModule(value, message) {
        if (!value) {
          throw (message instanceof Error ? message : new Error(message !== undefined ? String(message) : 'Assertion failed'));
        }
      }
      assertModule.ok = assertModule;
      assertModule.strictEqual = function(actual, expected, message) {
        if (!Object.is(actual, expected)) {
          throw (message instanceof Error ? message : new Error(message !== undefined ? String(message) : ('Expected ' + String(actual) + ' === ' + String(expected))));
        }
      };
      assertModule.equal = function(actual, expected, message) {
        if (actual != expected) {
          throw (message instanceof Error ? message : new Error(message !== undefined ? String(message) : ('Expected ' + String(actual) + ' == ' + String(expected))));
        }
      };

      var ZLIB_CONSTANTS = {
        Z_NO_FLUSH: 0,
        Z_PARTIAL_FLUSH: 1,
        Z_SYNC_FLUSH: 2,
        Z_FULL_FLUSH: 3,
        Z_FINISH: 4,
        Z_BLOCK: 5,
        Z_TREES: 6,
        Z_OK: 0,
        Z_STREAM_END: 1,
        Z_NEED_DICT: 2,
        Z_MIN_CHUNK: 64,
        Z_DEFAULT_CHUNK: 16384,
        Z_DEFAULT_COMPRESSION: -1,
        Z_NO_COMPRESSION: 0,
        Z_BEST_SPEED: 1,
        Z_BEST_COMPRESSION: 9,
        Z_FILTERED: 1,
        Z_HUFFMAN_ONLY: 2,
        Z_RLE: 3,
        Z_FIXED: 4,
        Z_DEFAULT_STRATEGY: 0,
        Z_DEFAULT_WINDOWBITS: 15,
        Z_DEFAULT_MEMLEVEL: 8
      };

      function zlibDeflateSync(input, options) {
        var opts = options || {};
        var bytes = toUint8Array(input, 'utf8');
        var level = opts.level != null ? (opts.level | 0) : ZLIB_CONSTANTS.Z_DEFAULT_COMPRESSION;
        var strategy = opts.strategy != null ? (opts.strategy | 0) : ZLIB_CONSTANTS.Z_DEFAULT_STRATEGY;
        var windowBits = opts.windowBits != null ? (opts.windowBits | 0) : ZLIB_CONSTANTS.Z_DEFAULT_WINDOWBITS;
        var memLevel = opts.memLevel != null ? (opts.memLevel | 0) : ZLIB_CONSTANTS.Z_DEFAULT_MEMLEVEL;
        var b64 = global.__laZlibDeflate(bytesToBase64(bytes), level, strategy, windowBits, memLevel);
        return encodeCryptoOutput(b64);
      }

      function zlibInflateSync(input, options) {
        var opts = options || {};
        var bytes = toUint8Array(input, 'utf8');
        var windowBits = opts.windowBits != null ? (opts.windowBits | 0) : ZLIB_CONSTANTS.Z_DEFAULT_WINDOWBITS;
        var maxLen = opts.maxOutputLength != null
          ? (opts.maxOutputLength | 0)
          : (opts.maxLength != null ? (opts.maxLength | 0) : 67108864);
        var b64 = global.__laZlibInflate(bytesToBase64(bytes), windowBits, maxLen);
        return encodeCryptoOutput(b64);
      }

      function makeZlibStream(isDeflate, opts) {
        Stream.call(this);
        this._opts = opts || {};
        this._chunks = [];
        this._ended = false;
        this._hadError = false;
        this._isDeflate = isDeflate;
        this._chunkSize = this._opts.chunkSize || ZLIB_CONSTANTS.Z_DEFAULT_CHUNK;
        this._offset = 0;
        this._outOffset = 0;
        this._buffer = Buffer.allocUnsafe(this._chunkSize);
        this._outBuffer = this._buffer;
        this._maxLength = this._opts.maxLength != null ? this._opts.maxLength : BUFFER_K_MAX_LENGTH;
        this._finishFlushFlag = this._opts.finishFlush != null ? this._opts.finishFlush : ZLIB_CONSTANTS.Z_FINISH;
        this._syncPending = null;
        this._syncPos = 0;
        var self = this;
        this._handle = {
          writeSync: function(_flushFlag, chunk, inOff, availInBefore, outBuf, outOff, availOutBefore) {
            try {
              if (self._syncPending === null) {
                var slice = chunk.subarray(inOff, inOff + availInBefore);
                self._syncPending = self._isDeflate
                  ? zlibDeflateSync(slice, self._opts)
                  : zlibInflateSync(slice, self._opts);
                self._syncPos = 0;
              }
              var remaining = self._syncPending.length - self._syncPos;
              var copyLen = Math.min(remaining, availOutBefore);
              if (copyLen > 0) {
                outBuf.set(self._syncPending.subarray(self._syncPos, self._syncPos + copyLen), outOff);
                self._syncPos += copyLen;
              }
              return [0, availOutBefore - copyLen];
            } catch (err) {
              self._hadError = true;
              self.emit('error', err);
              return [0, availOutBefore];
            }
          },
          close: function() {
            self._syncPending = null;
            self._syncPos = 0;
          }
        };
      }
      utilInherits(makeZlibStream, Stream);
      makeZlibStream.prototype.write = function(chunk, encoding, cb) {
        if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
        if (this._ended) {
          var err = new Error('write after end');
          this.emit('error', err);
          if (typeof cb === 'function') cb(err);
          return false;
        }
        if (chunk !== undefined && chunk !== null && chunk.length !== 0) {
          this._chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, encoding || 'utf8'));
        }
        if (typeof cb === 'function') cb();
        return true;
      };
      makeZlibStream.prototype.end = function(chunk, encoding, cb) {
        if (typeof chunk === 'function') { cb = chunk; chunk = undefined; encoding = undefined; }
        else if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
        if (this._ended) {
          if (typeof cb === 'function') cb();
          return this;
        }
        if (chunk !== undefined && chunk !== null) {
          this.write(chunk, encoding);
        }
        this._ended = true;
        try {
          var input = this._chunks.length === 1 ? this._chunks[0] : Buffer.concat(this._chunks);
          this._chunks = [];
          var output = this._isDeflate
            ? zlibDeflateSync(input, this._opts)
            : zlibInflateSync(input, this._opts);
          if (output.length > 0) this.emit('data', output);
          this.emit('end');
          this.emit('close');
          if (typeof cb === 'function') cb();
        } catch (err) {
          this._hadError = true;
          this.emit('error', err);
          if (typeof cb === 'function') cb(err);
        }
        return this;
      };
      makeZlibStream.prototype.flush = function(_kind, cb) {
        if (typeof _kind === 'function') cb = _kind;
        if (typeof cb === 'function') cb();
      };
      makeZlibStream.prototype.close = function(cb) {
        if (this._handle) {
          this._handle.close();
          this._handle = null;
        }
        this.emit('close');
        if (typeof cb === 'function') cb();
      };

      function Deflate(opts) {
        if (!(this instanceof Deflate)) return new Deflate(opts);
        makeZlibStream.call(this, true, opts);
      }
      utilInherits(Deflate, makeZlibStream);

      function Inflate(opts) {
        if (!(this instanceof Inflate)) return new Inflate(opts);
        makeZlibStream.call(this, false, opts);
      }
      utilInherits(Inflate, makeZlibStream);

      var zlibModule = Object.assign({}, ZLIB_CONSTANTS, {
        constants: ZLIB_CONSTANTS,
        deflateSync: zlibDeflateSync,
        inflateSync: zlibInflateSync,
        Deflate: Deflate,
        Inflate: Inflate,
        createDeflate: function(opts) { return new Deflate(opts); },
        createInflate: function(opts) { return new Inflate(opts); }
      });

      var fsBlockedError = function() {
        throw new Error('File system access is disabled');
      };
      var fsStub = new Proxy(Object.freeze({}), {
        get: function(_target, prop) {
          if (typeof prop === 'symbol' || prop === '__esModule' || prop === 'then') {
            return undefined;
          }
          return fsBlockedError;
        },
        set: function() {
          throw new Error('File system access is disabled');
        },
        deleteProperty: function() {
          throw new Error('File system access is disabled');
        }
      });

      // ---------- fetch ----------
      function normalizeHeaders(headers) {
        var pairs = [];
        if (!headers) return pairs;
        if (typeof headers.forEach === 'function' && !Array.isArray(headers)) {
          headers.forEach(function(value, key) { pairs.push([String(key), String(value)]); });
          return pairs;
        }
        if (Array.isArray(headers)) {
          for (var i = 0; i < headers.length; i++) {
            if (Array.isArray(headers[i]) && headers[i].length >= 2) {
              pairs.push([String(headers[i][0]), String(headers[i][1])]);
            }
          }
          return pairs;
        }
        if (typeof headers === 'object') {
          var keys = Object.keys(headers);
          for (var i = 0; i < keys.length; i++) {
            var v = headers[keys[i]];
            if (v !== undefined && v !== null) pairs.push([String(keys[i]), String(v)]);
          }
        }
        return pairs;
      }

      function makeResponseHeaders(pairs, setCookies) {
        var map = Object.create(null);
        for (var i = 0; i < pairs.length; i++) {
          var k = String(pairs[i][0]).toLowerCase();
          var v = String(pairs[i][1]);
          if (Object.prototype.hasOwnProperty.call(map, k)) {
            map[k] = map[k] + ', ' + v;
          } else {
            map[k] = v;
          }
        }
        var rawSetCookies = Array.isArray(setCookies) ? setCookies.slice() : [];
        var keys = Object.keys(map);
        return {
          get: function(name) {
            var k = String(name).toLowerCase();
            return Object.prototype.hasOwnProperty.call(map, k) ? map[k] : null;
          },
          has: function(name) {
            return Object.prototype.hasOwnProperty.call(map, String(name).toLowerCase());
          },
          getSetCookie: function() {
            return rawSetCookies.slice();
          },
          forEach: function(callback, thisArg) {
            for (var i = 0; i < keys.length; i++) {
              callback.call(thisArg, map[keys[i]], keys[i], this);
            }
          },
          keys: function() { return keys.slice()[Symbol.iterator](); },
          values: function() { return keys.map(function(k) { return map[k]; })[Symbol.iterator](); },
          entries: function() { return keys.map(function(k) { return [k, map[k]]; })[Symbol.iterator](); },
          [Symbol.iterator]: function() { return keys.map(function(k) { return [k, map[k]]; })[Symbol.iterator](); }
        };
      }

      global.fetch = function(input, init) {
        init = init || {};
        var urlStr = (typeof input === 'string') ? input : (input && (input.url || input.href) ? String(input.url || input.href) : String(input));
        var method = init.method ? String(init.method).toUpperCase() : 'GET';
        var redirectMode = init.redirect ? String(init.redirect).toLowerCase() : 'follow';
        var headerPairs = normalizeHeaders(init.headers);
        var hasContentType = headerPairs.some(function(p) { return p[0].toLowerCase() === 'content-type'; });
        var bodyB64 = null;
        if (init.body !== undefined && init.body !== null) {
          if (init.body instanceof URLSearchParams) {
            bodyB64 = bytesToBase64(utf8ToBytes(init.body.toString()));
            if (!hasContentType) headerPairs.push(['Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8']);
          } else {
            bodyB64 = bytesToBase64(toUint8Array(init.body, 'utf8'));
          }
        }
        return new Promise(function(resolve, reject) {
          global.__laFetch(urlStr, method, headerPairs, bodyB64, redirectMode, function(payload) {
            var bytes = payload.bodyBase64 ? base64ToBytes(payload.bodyBase64) : new Uint8Array(0);
            var headers = makeResponseHeaders(payload.headers || [], payload.setCookies || []);
            var consumed = false;
            function consume() {
              if (consumed) return Promise.reject(new TypeError('Body has already been consumed'));
              consumed = true;
              return Promise.resolve(bytes);
            }
            resolve({
              ok: payload.status >= 200 && payload.status < 300,
              status: payload.status,
              statusText: payload.statusText || '',
              url: payload.url || urlStr,
              headers: headers,
              text: function() { return consume().then(bytesToUtf8); },
              json: function() { return consume().then(bytesToUtf8).then(JSON.parse); },
              arrayBuffer: function() { return consume().then(function(b) { return b.slice().buffer; }); }
            });
          }, function(errMsg) {
            reject(new TypeError(String(errMsg || 'Network request failed')));
          });
        });
      };

      // ---------- require() ----------
      var builtinModules = {
        crypto: cryptoModule,
        'node:crypto': cryptoModule,
        buffer: { Buffer: Buffer, kMaxLength: BUFFER_K_MAX_LENGTH },
        'node:buffer': { Buffer: Buffer, kMaxLength: BUFFER_K_MAX_LENGTH },
        url: { URL: URL, URLSearchParams: URLSearchParams },
        'node:url': { URL: URL, URLSearchParams: URLSearchParams },
        querystring: querystringModule,
        'node:querystring': querystringModule,
        events: EventEmitter,
        'node:events': EventEmitter,
        stream: Stream,
        'node:stream': Stream,
        util: utilModule,
        'node:util': utilModule,
        assert: assertModule,
        'node:assert': assertModule,
        zlib: zlibModule,
        'node:zlib': zlibModule,
        fs: fsStub,
        'node:fs': fsStub
      };

      function requireModule(name) {
        var modName = String(name);
        if (Object.prototype.hasOwnProperty.call(builtinModules, modName)) {
          return builtinModules[modName];
        }
        throw new Error('Module "' + modName + '" is not available in the built-in plugin runtime');
      }

      // ---------- Plugin loader & dispatcher ----------
      var PLUGIN_ID_RE = /^[a-z][a-z0-9-]{0,63}$/;
      var CACHE_KEY_RE = /^[a-z0-9][a-z0-9._-]{0,127}$/;
      var LOOPBACK_HOSTS = { localhost: true, '127.0.0.1': true, '::1': true, '[::1]': true };

      function parseNetworkOrigin(value) {
        try {
          var u = new URL(String(value));
          if (u.username || u.password) return null;
          if (u.protocol === 'https:' || (u.protocol === 'http:' && LOOPBACK_HOSTS[u.hostname.toLowerCase()])) {
            return u.origin;
          }
        } catch (_) {}
        return null;
      }

      function makeSignal() {
        var listeners = [];
        var sig = {
          aborted: false,
          reason: undefined,
          addEventListener: function(type, listener, options) {
            if (type !== 'abort' || typeof listener !== 'function') return;
            if (sig.aborted) {
              try { listener.call(sig, { type: 'abort' }); } catch (_) {}
              return;
            }
            listeners.push({ fn: listener, once: Boolean(options && options.once) });
          },
          removeEventListener: function(type, listener) {
            if (type !== 'abort') return;
            listeners = listeners.filter(function(entry) { return entry.fn !== listener; });
          },
          throwIfAborted: function() {
            if (sig.aborted) {
              throw sig.reason !== undefined ? sig.reason : new Error('Plugin request cancelled');
            }
          },
          __abort: function(reason) {
            if (sig.aborted) return;
            sig.aborted = true;
            sig.reason = reason !== undefined ? reason : new Error('Plugin is inactive');
            var snapshot = listeners.slice();
            listeners = [];
            for (var i = 0; i < snapshot.length; i++) {
              try { snapshot[i].fn.call(sig, { type: 'abort' }); } catch (_) {}
            }
          }
        };
        return sig;
      }

      function releaseDisposable(d) {
        try {
          if (d && typeof d.dispose === 'function') d.dispose();
        } catch (err) {
          consoleObj.warn('[Plugins] Cleanup failed', String(err && err.message ? err.message : err));
        }
      }

      function validateMusicSourceExports(plugin, id) {
        var provider = plugin && plugin.provider;
        var requiredPlugin = ['invoke', 'validateCookie', 'streamHeaders'];
        var requiredProvider = [
          'searchMusic', 'getRecommendedSongs', 'getMusicUrl',
          'getLyrics', 'getPlaylists', 'getPlaylistSongs', 'requiresCookie'
        ];
        if (!provider || provider.id !== id ||
            !requiredPlugin.every(function(k) { return typeof plugin[k] === 'function'; }) ||
            !requiredProvider.every(function(k) { return typeof provider[k] === 'function'; })) {
          return false;
        }
        return true;
      }

      global.__laLoadPlugin = function(factory, id, filename, dirname) {
        var moduleObj = { exports: {}, filename: filename, id: filename, loaded: false };
        factory(moduleObj.exports, requireModule, moduleObj, filename, dirname);
        moduleObj.loaded = true;
        var exported = moduleObj.exports;
        if (!exported || typeof exported.createPlugin !== 'function') {
          throw new Error('INCOMPATIBLE: Plugin must export createPlugin(host)');
        }
        var host = {
          logger: consoleObj,
          readSecret: function(name) { return global.__laReadSecret(name); },
          writeSecrets: function(entries) { global.__laWriteSecrets(entries); },
          readSetting: function(key) { return global.__laReadSetting(key); },
          writeSetting: function(key, value) { global.__laWriteSetting(key, value); }
        };
        var plugin = exported.createPlugin(host);
        if (!validateMusicSourceExports(plugin, id)) {
          throw new Error('INCOMPATIBLE: Invalid music plugin exports');
        }
        return plugin;
      };

      global.__laLoadPlatformPlugin = function(factory, id, filename, dirname, manifestJSON, negotiatedJSON, coreApiVersion) {
        var moduleObj = { exports: {}, filename: filename, id: filename, loaded: false };
        factory(moduleObj.exports, requireModule, moduleObj, filename, dirname);
        moduleObj.loaded = true;
        var exported = moduleObj.exports;
        if (!exported || typeof exported.activate !== 'function') {
          throw new Error('INCOMPATIBLE: Platform plugin must export activate(context)');
        }
        var manifest = manifestJSON ? JSON.parse(manifestJSON) : {};
        var negotiated = negotiatedJSON ? JSON.parse(negotiatedJSON) : {};
        var contributes = manifest.contributes && typeof manifest.contributes === 'object' ? manifest.contributes : {};
        var declaredProviders = Array.isArray(contributes.providers) ? contributes.providers : [];
        var configSchema = contributes.configuration && typeof contributes.configuration === 'object' ? contributes.configuration : {};
        var permissions = manifest.permissions && typeof manifest.permissions === 'object' ? manifest.permissions : {};
        var declaredOrigins = Array.isArray(permissions.network) ? permissions.network : [];
        var allowsSecrets = permissions.secrets === 'own';

        var lifeSignal = makeSignal();
        var subscriptions = [];
        var providers = Object.create(null);
        var providersByType = Object.create(null);
        var configListeners = [];
        var memoryCache = Object.create(null);

        function ensureLive() {
          if (lifeSignal.aborted) throw new Error('Plugin is inactive');
        }

        function checkDataKey(key) {
          if (typeof key !== 'string' || !PLUGIN_ID_RE.test(key)) {
            throw new Error('Invalid plugin data key');
          }
        }

        function checkCacheKey(key) {
          if (typeof key !== 'string' || !CACHE_KEY_RE.test(key) || key.indexOf('..') !== -1) {
            throw new Error('Invalid plugin cache key');
          }
        }

        function addSubscription(entry) {
          if (!entry || typeof entry.dispose !== 'function') {
            throw new Error('Invalid plugin subscription');
          }
          if (lifeSignal.aborted) releaseDisposable(entry);
          else subscriptions.push(entry);
        }

        function makeDisposable(callback) {
          var disposed = false;
          var d = {
            dispose: function() {
              if (!disposed) {
                disposed = true;
                callback();
              }
            }
          };
          subscriptions.push(d);
          return d;
        }

        var subscriptionsProxy = new Proxy(subscriptions, {
          get: function(target, prop, receiver) {
            if (prop === 'push') {
              return function() {
                for (var i = 0; i < arguments.length; i++) {
                  addSubscription(arguments[i]);
                }
                return target.length;
              };
            }
            return Reflect.get(target, prop, receiver);
          }
        });

        function readConfigValue(key) {
          if (!Object.prototype.hasOwnProperty.call(configSchema, key)) {
            throw new Error('Unknown configuration key');
          }
          var field = configSchema[key];
          if (field.format === 'secret') {
            return global.__laReadSecret(key) || '';
          }
          var raw = global.__laReadSetting('configuration:' + key);
          if (raw !== undefined) {
            try {
              var parsed = JSON.parse(raw);
              if (typeof parsed === field.type && (!field.enum || field.enum.indexOf(parsed) !== -1)) {
                return parsed;
              }
            } catch (_) {}
          }
          return field.default;
        }

        function allowedOrigins() {
          var origins = Object.create(null);
          for (var i = 0; i < declaredOrigins.length; i++) {
            var o = parseNetworkOrigin(declaredOrigins[i]);
            if (o) origins[o] = true;
          }
          var cfgKeys = Object.keys(configSchema);
          for (var j = 0; j < cfgKeys.length; j++) {
            var k = cfgKeys[j];
            var f = configSchema[k];
            if (f && f.format === 'endpoint') {
              var v = readConfigValue(k);
              if (typeof v === 'string' && v) {
                var epOrigin = parseNetworkOrigin(v);
                if (epOrigin) origins[epOrigin] = true;
              }
            }
          }
          return origins;
        }

        function fetchWithDeadline(url, init, timeoutMs, externalSignal) {
          return new Promise(function(resolve, reject) {
            var settled = false;
            var timer = null;
            function cleanup() {
              if (timer !== null) { clearTimeout(timer); timer = null; }
              if (externalSignal && typeof externalSignal.removeEventListener === 'function') {
                externalSignal.removeEventListener('abort', onExternalAbort);
              }
              lifeSignal.removeEventListener('abort', onLifeAbort);
            }
            function fail(err) {
              if (settled) return;
              settled = true;
              cleanup();
              reject(err);
            }
            function onExternalAbort() {
              fail(externalSignal && externalSignal.reason !== undefined ? externalSignal.reason : new Error('Plugin request cancelled'));
            }
            function onLifeAbort() {
              fail(lifeSignal.reason !== undefined ? lifeSignal.reason : new Error('Plugin is inactive'));
            }
            if (lifeSignal.aborted) { onLifeAbort(); return; }
            if (externalSignal && externalSignal.aborted) { onExternalAbort(); return; }
            lifeSignal.addEventListener('abort', onLifeAbort, { once: true });
            if (externalSignal && typeof externalSignal.addEventListener === 'function') {
              externalSignal.addEventListener('abort', onExternalAbort, { once: true });
            }
            timer = setTimeout(function() { fail(new Error('Plugin request timed out')); }, timeoutMs);
            global.fetch(url, init).then(function(resp) {
              if (settled) return;
              settled = true;
              cleanup();
              resolve(resp);
            }, fail);
          });
        }

        var contextObj = {
          pluginId: id,
          apiVersions: {
            coreApi: coreApiVersion,
            extensionApis: negotiated,
            legacyMusicApi: 1
          },
          signal: lifeSignal,
          subscriptions: subscriptionsProxy,
          logger: consoleObj,
          extensions: {
            register: function(type, providerId, provider) {
              ensureLive();
              var declared = declaredProviders.find(function(p) { return p && p.type === type && p.id === providerId; });
              if (!Object.prototype.hasOwnProperty.call(negotiated, type) || !declared) {
                throw new Error('Provider is not declared or API is unavailable');
              }
              var key = type + ':' + providerId;
              if (providers[key]) throw new Error('Provider is already registered');
              if (type === 'lyrics.translation') {
                if (!provider || typeof provider.translate !== 'function') {
                  throw new Error('Invalid translation provider');
                }
                if (declared.cacheControl && typeof provider.clearTranslation !== 'function') {
                  throw new Error('Cache control requires clearTranslation');
                }
              } else if (type === 'music.source') {
                if (!validateMusicSourceExports(provider, providerId)) {
                  throw new Error('Invalid music plugin exports');
                }
              }
              providers[key] = provider;
              if (!providersByType[type]) providersByType[type] = [];
              providersByType[type].push({ id: providerId, provider: provider, declaration: declared });
              return makeDisposable(function() {
                delete providers[key];
                if (providersByType[type]) {
                  providersByType[type] = providersByType[type].filter(function(item) { return item.id !== providerId; });
                }
              });
            }
          },
          storage: {
            get: function(key) {
              ensureLive();
              checkDataKey(key);
              var value = global.__laReadSetting('storage:' + key);
              return value === undefined ? undefined : JSON.parse(value);
            },
            set: function(key, value) {
              ensureLive();
              checkDataKey(key);
              var json = JSON.stringify(value);
              if (json === undefined || json.length > 65536) {
                throw new Error('Plugin storage value exceeds 64 KiB or is not JSON');
              }
              global.__laWriteSetting('storage:' + key, json);
            },
            delete: function(key) {
              ensureLive();
              checkDataKey(key);
              global.__laWriteSetting('storage:' + key, undefined);
            }
          },
          secrets: {
            get: function(key) {
              ensureLive();
              checkDataKey(key);
              if (!allowsSecrets) throw new Error('Plugin secrets permission is required');
              return global.__laReadSecret(key) || '';
            },
            set: function(key, value) {
              ensureLive();
              checkDataKey(key);
              if (!allowsSecrets || typeof value !== 'string' || value.length > 65536) {
                throw new Error('Invalid plugin secret or missing permission');
              }
              var entries = {};
              entries[key] = value;
              global.__laWriteSecrets(entries);
            },
            delete: function(key) {
              ensureLive();
              checkDataKey(key);
              if (!allowsSecrets) throw new Error('Plugin secrets permission is required');
              var entries = {};
              entries[key] = '';
              global.__laWriteSecrets(entries);
            }
          },
          configuration: {
            get: function(key) {
              ensureLive();
              return readConfigValue(key);
            },
            all: function() {
              ensureLive();
              var out = {};
              var keys = Object.keys(configSchema);
              for (var i = 0; i < keys.length; i++) {
                out[keys[i]] = readConfigValue(keys[i]);
              }
              return out;
            },
            onDidChange: function(listener) {
              ensureLive();
              if (typeof listener !== 'function') throw new Error('Invalid configuration listener');
              configListeners.push(listener);
              return makeDisposable(function() {
                configListeners = configListeners.filter(function(fn) { return fn !== listener; });
              });
            }
          },
          cache: {
            get: function(key) {
              ensureLive();
              checkCacheKey(key);
              if (!Object.prototype.hasOwnProperty.call(memoryCache, key)) {
                return Promise.resolve(undefined);
              }
              try {
                return Promise.resolve(JSON.parse(memoryCache[key]));
              } catch (_) {
                delete memoryCache[key];
                return Promise.resolve(undefined);
              }
            },
            set: function(key, value) {
              ensureLive();
              checkCacheKey(key);
              var json = JSON.stringify(value);
              if (json === undefined || utf8ToBytes(json).length > 1048576) {
                return Promise.reject(new Error('Plugin cache value exceeds 1 MiB or is not JSON'));
              }
              memoryCache[key] = json;
              return Promise.resolve();
            },
            delete: function(key) {
              ensureLive();
              checkCacheKey(key);
              delete memoryCache[key];
              return Promise.resolve();
            },
            clear: function() {
              ensureLive();
              memoryCache = Object.create(null);
              return Promise.resolve();
            }
          },
          network: {
            fetch: function(input, init) {
              ensureLive();
              var urlStr = (typeof input === 'string') ? input : (input && (input.url || input.href) ? String(input.url || input.href) : String(input));
              var origin = parseNetworkOrigin(urlStr);
              if (!origin || !allowedOrigins()[origin]) {
                return Promise.reject(new Error('Network origin is not declared'));
              }
              return global.fetch(input, init);
            },
            fetchText: function(url, options) {
              try {
                ensureLive();
                options = options || {};
                var origin = parseNetworkOrigin(url);
                if (!origin || !allowedOrigins()[origin]) {
                  return Promise.reject(new Error('Network origin is not declared'));
                }
                var method = options.method ? String(options.method).toUpperCase() : 'GET';
                if (method !== 'GET' && method !== 'POST') {
                  return Promise.reject(new Error('Unsupported network method'));
                }
                if (options.body !== undefined && utf8ToBytes(String(options.body)).length > 1000000) {
                  return Promise.reject(new Error('Network request body exceeds 1 MiB'));
                }
                var timeout = options.timeoutMs === undefined ? 20000 : options.timeoutMs;
                if (typeof timeout !== 'number' || Math.floor(timeout) !== timeout || timeout < 1 || timeout > 120000) {
                  return Promise.reject(new Error('Network timeout must be 1-120000 ms'));
                }
                var init = { method: method };
                if (options.headers) init.headers = options.headers;
                if (options.body !== undefined) init.body = options.body;
                return fetchWithDeadline(url, init, timeout, options.signal).then(function(resp) {
                  if (!resp.ok) {
                    return resp.text().catch(function() { return ''; }).then(function(detail) {
                      var excerpt = String(detail || '').slice(0, 500).trim();
                      throw new Error('Plugin network HTTP ' + resp.status + (excerpt ? ': ' + excerpt : ''));
                    });
                  }
                  return resp.text().then(function(text) {
                    if (utf8ToBytes(text).length > 1000000) {
                      throw new Error('Network response exceeds 1 MiB');
                    }
                    return text;
                  });
                });
              } catch (err) {
                return Promise.reject(err);
              }
            }
          }
        };

        var state = {
          __laIsPlatform: true,
          __laId: id,
          __laManifest: manifest,
          __laDeclaredProviders: declaredProviders,
          __laProviders: providers,
          __laProvidersByType: providersByType,
          __laSignal: lifeSignal,
          __laSubscriptions: subscriptions,
          __laConfigListeners: function() { return configListeners; },
          __laModule: exported,
          __laDispose: function() {
            if (lifeSignal.aborted) return;
            lifeSignal.__abort(new Error('Plugin is inactive'));
            var items = subscriptions.splice(0).reverse();
            for (var i = 0; i < items.length; i++) {
              releaseDisposable(items[i]);
            }
            Object.keys(providers).forEach(function(k) { delete providers[k]; });
            Object.keys(providersByType).forEach(function(k) { delete providersByType[k]; });
            configListeners = [];
            if (typeof exported.deactivate === 'function') {
              try { Promise.resolve(exported.deactivate()).catch(function(err) {
                consoleObj.warn('[Plugins] Deactivation failed', String(err && err.message ? err.message : err));
              }); } catch (err) {
                consoleObj.warn('[Plugins] Deactivation failed', String(err && err.message ? err.message : err));
              }
            }
          },
          __laActivatePromise: null
        };

        state.__laActivatePromise = Promise.resolve().then(function() {
          return exported.activate(contextObj);
        }).then(function(result) {
          if (lifeSignal.aborted) {
            if (result && typeof result.dispose === 'function') releaseDisposable(result);
            throw new Error('Plugin is inactive');
          }
          if (result !== undefined && result !== null) {
            if (typeof result.dispose !== 'function') {
              throw { __laCode: 'INCOMPATIBLE', message: 'activate must return void or a Disposable' };
            }
            subscriptions.push(result);
          }
          for (var i = 0; i < declaredProviders.length; i++) {
            var decl = declaredProviders[i];
            if (decl && Object.prototype.hasOwnProperty.call(negotiated, decl.type)) {
              if (!providers[decl.type + ':' + decl.id]) {
                throw { __laCode: 'INCOMPATIBLE', message: 'Provider was not registered: ' + decl.id };
              }
            }
          }
        }).catch(function(err) {
          state.__laDispose();
          throw err;
        });

        return state;
      };

      global.__laNotifyConfigChanged = function(pluginState) {
        if (!pluginState || !pluginState.__laIsPlatform || pluginState.__laSignal.aborted) return;
        var listeners = pluginState.__laConfigListeners().slice();
        for (var i = 0; i < listeners.length; i++) {
          try { listeners[i](); } catch (err) {
            consoleObj.warn('[Plugins] Configuration listener failed', String(err && err.message ? err.message : err));
          }
        }
      };

      global.__laDisposePlatform = function(pluginState) {
        if (pluginState && pluginState.__laIsPlatform && typeof pluginState.__laDispose === 'function') {
          pluginState.__laDispose();
        }
      };

      function readCurrentCookie(provider) {
        if (typeof provider.getRawCookie === 'function') {
          try {
            var raw = provider.getRawCookie();
            if (typeof raw === 'string' && raw.length > 0) return raw;
          } catch (_) {}
        }
        try {
          return global.__laReadSecret('cookie') || '';
        } catch (_) {
          return '';
        }
      }

      function enrichSongs(provider, songs, limit) {
        if (!Array.isArray(songs)) throw { __laCode: 'INVALID_RESULT' };
        var sliced = typeof limit === 'number' ? songs.slice(0, limit) : songs;
        return sliced.map(function(song) {
          if (song && typeof song === 'object' && typeof provider.getCoverUrl === 'function') {
            var cover = provider.getCoverUrl(song);
            if (cover) return Object.assign({}, song, { coverUrlFullSize: cover });
          }
          return song;
        });
      }

      function validateTranslationResult(result, request) {
        if (!result || typeof result !== 'object' || Array.isArray(result)) {
          throw { __laCode: 'INVALID_RESULT' };
        }
        if (result.documentId !== request.document.id ||
            result.documentRevision !== request.document.revision ||
            result.targetLanguage !== request.targetLanguage ||
            !Array.isArray(result.lines) ||
            result.lines.length > 5000) {
          throw { __laCode: 'INVALID_RESULT' };
        }
        var known = Object.create(null);
        for (var i = 0; i < request.document.lines.length; i++) {
          known[request.document.lines[i].id] = true;
        }
        var returned = Object.create(null);
        for (var j = 0; j < result.lines.length; j++) {
          var line = result.lines[j];
          if (!line || typeof line.lineId !== 'string' || typeof line.text !== 'string' ||
              line.text.length > 16384 || !known[line.lineId] || returned[line.lineId]) {
            throw { __laCode: 'INVALID_RESULT' };
          }
          returned[line.lineId] = true;
        }
        var encoded = JSON.stringify(result);
        if (!encoded || encoded.length > 1000000) throw { __laCode: 'INVALID_RESULT' };
        return result;
      }

      function settlePromise(promise, resolve, reject, onError) {
        promise.then(function(result) {
          if (result === undefined) {
            reject('INVALID_RESULT', 'Plugin returned undefined');
            return;
          }
          var json;
          try {
            json = JSON.stringify(result);
          } catch (err) {
            reject('INVALID_RESULT', String(err));
            return;
          }
          if (json === undefined) {
            reject('INVALID_RESULT', 'Result is not JSON-serializable');
            return;
          }
          resolve(json);
        }, function(err) {
          if (onError) onError(err);
          else if (err && err.__laCode) reject(err.__laCode, err.message || err.__laCode);
          else reject('FAILED', String(err && err.message ? err.message : err));
        });
      }

      function dispatchMusic(plugin, method, args, resolve, reject) {
        var provider = plugin.provider;
        var promise;
        function handleMusicError(err) {
          if (err && err.__laCode) {
            reject(err.__laCode, err.message || err.__laCode);
          } else if (method !== 'validateCookie' && method !== 'invoke' && provider.requiresCookie() === true && !readCurrentCookie(provider)) {
            reject('LOGIN', 'Cookie required');
          } else {
            reject('FAILED', String(err && err.message ? err.message : err));
          }
        }
        try {
          if (method === 'search' || method === 'searchMusic') {
            promise = Promise.resolve(provider.searchMusic.apply(provider, args))
              .then(function(songs) { return enrichSongs(provider, songs, args[1]); });
          } else if (method === 'stream' || method === 'getMusicUrl') {
            promise = Promise.resolve(provider.getMusicUrl.apply(provider, args))
              .then(function(stream) {
                if (stream == null) throw { __laCode: 'FAILED' };
                var cookie = readCurrentCookie(provider);
                var headers = plugin.streamHeaders(cookie);
                return Object.assign({}, stream, { headers: headers && typeof headers === 'object' ? headers : {} });
              });
          } else if (method === 'lyrics' || method === 'getLyrics') {
            promise = Promise.resolve(provider.getLyrics.apply(provider, args))
              .then(function(lyrics) {
                if (lyrics === undefined) throw { __laCode: 'INVALID_RESULT' };
                return lyrics;
              });
          } else if (method === 'validateCookie') {
            if (args.length !== 1 || typeof args[0] !== 'string') throw { __laCode: 'INVALID_REQUEST' };
            promise = Promise.resolve(plugin.validateCookie(args[0]));
          } else if (method === 'getPlaylists') {
            promise = Promise.resolve(provider.getPlaylists.apply(provider, args));
          } else if (method === 'getPlaylistSongs') {
            promise = Promise.resolve(provider.getPlaylistSongs.apply(provider, args))
              .then(function(songs) { return enrichSongs(provider, songs, args[2]); });
          } else if (method === 'getRecommendedSongs') {
            promise = Promise.resolve(provider.getRecommendedSongs.apply(provider, args))
              .then(function(songs) { return enrichSongs(provider, songs); });
          } else if (method === 'invoke') {
            if (args.length < 1 || typeof args[0] !== 'string') throw { __laCode: 'INVALID_REQUEST' };
            var invokeArgs = args.length >= 2 ? args[1] : [];
            if (!Array.isArray(invokeArgs)) throw { __laCode: 'INVALID_REQUEST' };
            promise = Promise.resolve(plugin.invoke(args[0], invokeArgs));
          } else {
            reject('UNSUPPORTED', 'Unsupported method: ' + method);
            return;
          }
        } catch (err) {
          handleMusicError(err);
          return;
        }
        settlePromise(promise, resolve, reject, handleMusicError);
      }

      function findTranslationEntry(pluginState, preferredId) {
        var entries = pluginState.__laProvidersByType['lyrics.translation'] || [];
        if (typeof preferredId === 'string' && preferredId) {
          for (var i = 0; i < entries.length; i++) {
            if (entries[i].id === preferredId) return entries[i];
          }
          return null;
        }
        return entries.length > 0 ? entries[0] : null;
      }

      global.__laDispatch = function(plugin, method, argsJSON, resolve, reject) {
        var args = JSON.parse(argsJSON);
        if (!plugin || !plugin.__laIsPlatform) {
          dispatchMusic(plugin, method, args, resolve, reject);
          return;
        }
        var work = plugin.__laActivatePromise.then(function() {
          if (plugin.__laSignal.aborted) {
            throw new Error('Plugin is inactive');
          }
          if (method === 'configurationChanged') {
            global.__laNotifyConfigChanged(plugin);
            return null;
          }
          if (method === 'translate') {
            var req = args[0];
            if (!req || typeof req !== 'object' || !req.document || typeof req.document !== 'object' ||
                !Array.isArray(req.document.lines) || typeof req.targetLanguage !== 'string') {
              throw { __laCode: 'INVALID_REQUEST' };
            }
            var tEntry = findTranslationEntry(plugin, args[1]);
            if (!tEntry) throw { __laCode: 'UNSUPPORTED' };
            if (req.cacheMode === 'reload' && !(tEntry.declaration && tEntry.declaration.cacheControl)) {
              throw { __laCode: 'UNSUPPORTED' };
            }
            var timeoutSeconds = tEntry.declaration && typeof tEntry.declaration.timeoutSeconds === 'number'
              ? tEntry.declaration.timeoutSeconds : 180;
            var callContext = {
              requestId: cryptoModule.randomUUID(),
              signal: makeSignal(),
              timeoutMs: timeoutSeconds * 1000
            };
            return Promise.resolve(tEntry.provider.translate(req, callContext)).then(function(result) {
              return validateTranslationResult(result, req);
            });
          }
          if (method === 'clearTranslation') {
            var clearReq = args[0];
            if (!clearReq || typeof clearReq !== 'object' || !clearReq.document || typeof clearReq.document !== 'object' ||
                !Array.isArray(clearReq.document.lines) || typeof clearReq.targetLanguage !== 'string') {
              throw { __laCode: 'INVALID_REQUEST' };
            }
            var cEntry = findTranslationEntry(plugin, args[1]);
            if (!cEntry || !(cEntry.declaration && cEntry.declaration.cacheControl) ||
                typeof cEntry.provider.clearTranslation !== 'function') {
              throw { __laCode: 'UNSUPPORTED' };
            }
            var clearCtx = {
              requestId: cryptoModule.randomUUID(),
              signal: makeSignal()
            };
            return Promise.resolve(cEntry.provider.clearTranslation(clearReq, clearCtx)).then(function() {
              return null;
            });
          }
          var musicEntries = plugin.__laProvidersByType['music.source'] || [];
          if (musicEntries.length === 0) {
            throw { __laCode: 'UNSUPPORTED' };
          }
          return new Promise(function(resMusic, rejMusic) {
            dispatchMusic(
              musicEntries[0].provider,
              method,
              args,
              function(json) { resMusic({ __laPreEncoded: json }); },
              function(code, msg) { rejMusic({ __laCode: code, message: msg }); }
            );
          });
        });

        work.then(function(value) {
          if (value && typeof value === 'object' && typeof value.__laPreEncoded === 'string') {
            resolve(value.__laPreEncoded);
            return;
          }
          if (value === undefined) {
            reject('INVALID_RESULT', 'Plugin returned undefined');
            return;
          }
          var json;
          try {
            json = JSON.stringify(value);
          } catch (err) {
            reject('INVALID_RESULT', String(err));
            return;
          }
          if (json === undefined) {
            reject('INVALID_RESULT', 'Result is not JSON-serializable');
            return;
          }
          resolve(json);
        }, function(err) {
          if (err && err.__laCode) {
            reject(err.__laCode, err.message || err.__laCode);
          } else {
            reject('FAILED', String(err && err.message ? err.message : err));
          }
        });
      };
    })(globalThis);
    """#
}
