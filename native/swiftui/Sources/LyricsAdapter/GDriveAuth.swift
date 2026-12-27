// SPDX-License-Identifier: GPL-3.0-only
// Native SwiftUI port of electron/services/gdriveAuth.ts.
// Manages Google Drive BYO OAuth 2.0 credentials, PKCE (S256) loopback sign-in,
// Keychain-backed secret storage, and single-flight access-token refresh.
import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

struct GDriveConfig: Codable, Equatable, Sendable {
    var clientId: String
    var folderId: String?
    var folderName: String?
    var accountEmail: String?

    init(
        clientId: String = "",
        folderId: String? = nil,
        folderName: String? = nil,
        accountEmail: String? = nil
    ) {
        self.clientId = clientId
        self.folderId = folderId
        self.folderName = folderName
        self.accountEmail = accountEmail
    }
}

struct GDriveTokens: Codable, Equatable, Sendable, CustomReflectable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: TimeInterval
    var scope: String
    var accountEmail: String?

    var customMirror: Mirror {
        Mirror(self, children: [
            "expiresAt": expiresAt,
            "scope": scope,
            "hasAccessToken": !accessToken.isEmpty,
            "hasRefreshToken": !refreshToken.isEmpty
        ])
    }
}

struct GDriveStatus: Equatable, Sendable {
    let configured: Bool
    let hasClientSecret: Bool
    let authorized: Bool
    let accountEmail: String?
    let folderId: String?
    let folderName: String?
}

enum GDriveError: LocalizedError, Equatable {
    case missingClientId
    case invalidFileId
    case notAuthorized
    case authCancelled
    case authTimeout
    case authFailed(String)
    case tokenRefreshFailed(String)
    case apiError(Int, String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .missingClientId:
            return "请先配置 Google OAuth Client ID。"
        case .invalidFileId:
            return "无效的 Google Drive 文件或文件夹 ID。"
        case .notAuthorized:
            return "尚未授权 Google Drive。"
        case .authCancelled:
            return "已取消 Google Drive 授权。"
        case .authTimeout:
            return "Google Drive 授权超时，请重试。"
        case .authFailed(let reason):
            return "Google Drive 授权失败：\(reason)"
        case .tokenRefreshFailed(let reason):
            return "Google Drive 令牌刷新失败：\(reason)"
        case .apiError(let status, let message):
            return "Google Drive API 错误（HTTP \(status)）：\(message)"
        case .networkError(let message):
            return "Google Drive 网络错误：\(message)"
        }
    }
}

protocol GDriveSecretStore: Sendable {
    func readClientSecret() throws -> String?
    func saveClientSecret(_ secret: String) throws
    func deleteClientSecret() throws
    func readTokensData() throws -> Data?
    func saveTokensData(_ data: Data) throws
    func deleteTokensData() throws
}

/// Local-only generic-password Keychain items under `app.lyricsadapter.swiftui.gdrive`.
/// No iCloud sync, no UserDefaults, no plaintext fallback.
final class KeychainGDriveSecretStore: GDriveSecretStore, @unchecked Sendable {
    static let service = "app.lyricsadapter.swiftui.gdrive"
    private static let clientSecretAccount = "client-secret"
    private static let tokensAccount = "oauth-tokens"

    private let lock = NSLock()
    private let service: String

    init(service: String = KeychainGDriveSecretStore.service) {
        self.service = service
    }

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func readData(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        var itemQuery = query(account: account)
        itemQuery[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(itemQuery as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw GDriveError.authFailed("Keychain read failed (\(status))")
        }
        return data
    }

    private func saveData(_ data: Data, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let baseQuery = query(account: account)
        var status = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw GDriveError.authFailed("Keychain write failed (\(status))")
        }
    }

    private func deleteData(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let status = SecItemDelete(query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GDriveError.authFailed("Keychain delete failed (\(status))")
        }
    }

    func readClientSecret() throws -> String? {
        guard let data = try readData(account: Self.clientSecretAccount) else { return nil }
        let secret = String(decoding: data, as: UTF8.self)
        return secret.isEmpty ? nil : secret
    }

    func saveClientSecret(_ secret: String) throws {
        try saveData(Data(secret.utf8), account: Self.clientSecretAccount)
    }

    func deleteClientSecret() throws {
        try deleteData(account: Self.clientSecretAccount)
    }

    func readTokensData() throws -> Data? {
        try readData(account: Self.tokensAccount)
    }

    func saveTokensData(_ data: Data) throws {
        try saveData(data, account: Self.tokensAccount)
    }

    func deleteTokensData() throws {
        try deleteData(account: Self.tokensAccount)
    }
}

/// In-memory store for unit tests; never touches the macOS Keychain.
final class InMemoryGDriveSecretStore: GDriveSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var clientSecret: String?
    private var tokensData: Data?

    init(clientSecret: String? = nil, tokensData: Data? = nil) {
        self.clientSecret = clientSecret
        self.tokensData = tokensData
    }

    func readClientSecret() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return clientSecret
    }

    func saveClientSecret(_ secret: String) throws {
        lock.lock()
        defer { lock.unlock() }
        clientSecret = secret
    }

    func deleteClientSecret() throws {
        lock.lock()
        defer { lock.unlock() }
        clientSecret = nil
    }

    func readTokensData() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return tokensData
    }

    func saveTokensData(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        tokensData = data
    }

    func deleteTokensData() throws {
        lock.lock()
        defer { lock.unlock() }
        tokensData = nil
    }
}

private struct GoogleTokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: Double?
    let scope: String?
    let token_type: String?
    let id_token: String?
    let error: String?
    let error_description: String?
}

private struct GoogleUserInfoResponse: Decodable {
    let email: String?
}

actor GDriveAuth {
    static let shared = GDriveAuth()

    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
    static let userinfoEndpoint = "https://www.googleapis.com/oauth2/v2/userinfo"
    static let oauthScope = "https://www.googleapis.com/auth/drive.readonly openid email"

    static let authTimeoutSeconds: TimeInterval = 5 * 60
    static let tokenExpirySkewSeconds: TimeInterval = 60
    static let tokenRequestTimeoutSeconds: TimeInterval = 20
    static let revokeTimeoutSeconds: TimeInterval = 5
    static let userinfoTimeoutSeconds: TimeInterval = 10

    private static let permanentRefreshErrors: Set<String> = [
        "invalid_grant",
        "invalid_client",
        "unauthorized_client",
        "invalid_token"
    ]

    private let configURL: URL
    private let secretStore: any GDriveSecretStore
    private let session: URLSession
    private let openURL: @Sendable (URL) -> Bool
    private let now: @Sendable () -> Date

    private var authGeneration = 0
    private var refreshTask: Task<String, Error>?
    private var activeLoopback: LoopbackCallbackServer?

    init(
        configURL: URL = GDriveAuth.defaultConfigURL(),
        secretStore: any GDriveSecretStore = KeychainGDriveSecretStore(),
        session: URLSession = .shared,
        openURL: @escaping @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configURL = configURL
        self.secretStore = secretStore
        self.session = session
        self.openURL = openURL
        self.now = now
    }

    static func defaultConfigURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support
            .appendingPathComponent("LyricsAdapterSwiftUI", isDirectory: true)
            .appendingPathComponent("gdrive.json")
    }

    // MARK: - PKCE & Token Helpers

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func createPKCEPair() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 48)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        let verifier = base64URLEncode(Data(bytes))
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(digest))
        return (verifier, challenge)
    }

    static func extractEmailFromIDToken(_ idToken: String?) -> String? {
        guard let idToken, !idToken.isEmpty else { return nil }
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts[1].isEmpty else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = object["email"] as? String,
              !email.isEmpty else {
            return nil
        }
        return email
    }

    // MARK: - Config & Status

    func config() -> GDriveConfig {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(GDriveConfig.self, from: data) else {
            return GDriveConfig()
        }
        return GDriveConfig(
            clientId: decoded.clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            folderId: Self.normalizedOptional(decoded.folderId),
            folderName: Self.normalizedOptional(decoded.folderName),
            accountEmail: Self.normalizedOptional(decoded.accountEmail)
        )
    }

    func status() -> GDriveStatus {
        let current = config()
        let hasSecret = ((try? secretStore.readClientSecret()).flatMap { $0 })?.isEmpty == false
        let tokens = readTokens()
        let timestamp = now().timeIntervalSince1970
        let hasUsableToken = tokens.map {
            !$0.refreshToken.isEmpty || (!$0.accessToken.isEmpty && $0.expiresAt > timestamp)
        } ?? false
        let configured = !current.clientId.isEmpty
        return GDriveStatus(
            configured: configured,
            hasClientSecret: hasSecret,
            authorized: configured && hasUsableToken,
            accountEmail: hasUsableToken ? (tokens?.accountEmail ?? current.accountEmail) : nil,
            folderId: current.folderId,
            folderName: current.folderName
        )
    }

    // Never pair a migrated refresh token with an existing OAuth client, even
    // when the existing config is damaged or only its Keychain items remain.
    func importIfAbsent(_ drive: ElectronAccounts.Drive, tokens: ElectronAccounts.Tokens?) throws -> Bool {
        guard !FileManager.default.fileExists(atPath: configURL.path),
              try secretStore.readClientSecret() == nil, try secretStore.readTokensData() == nil,
              activeLoopback == nil, refreshTask == nil else { return false }
        let client = drive.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !client.isEmpty else { throw GDriveError.missingClientId }
        let folder = Self.normalizedOptional(drive.folderId)
        if let folder, !GDriveClient.isValidFileId(folder) { throw GDriveError.invalidFileId }
        let config = GDriveConfig(clientId: client, folderId: folder, folderName: drive.folderName,
                                  accountEmail: tokens?.accountEmail)
        var savedSecret = false, savedTokens = false
        do {
            if let secret = Self.normalizedOptional(drive.clientSecret) {
                try secretStore.saveClientSecret(secret)
                savedSecret = true
            }
            if let tokens {
                let access = tokens.accessToken ?? "", refresh = tokens.refreshToken ?? ""
                guard !access.isEmpty || !refresh.isEmpty else { throw GDriveError.notAuthorized }
                // Electron's Date.now() is in milliseconds, Swift's Date in seconds.
                try writeTokens(GDriveTokens(accessToken: access, refreshToken: refresh,
                    expiresAt: (tokens.expiresAt ?? 0) / 1000, scope: tokens.scope ?? "",
                    accountEmail: tokens.accountEmail))
                savedTokens = true
            }
            try writeConfig(config)
            return true
        } catch {
            if savedTokens { try? secretStore.deleteTokensData() }
            if savedSecret { try? secretStore.deleteClientSecret() }
            throw error
        }
    }

    func saveConfig(
        clientId: String,
        clientSecret: String?,
        folderId: String?,
        folderName: String?,
        clearClientSecret: Bool = false
    ) throws {
        let existing = config()
        let existingSecret = (try? secretStore.readClientSecret()).flatMap { $0 }
        let nextClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)

        let nextSecret: String?
        if clearClientSecret {
            nextSecret = nil
            try secretStore.deleteClientSecret()
        } else if let trimmedSecret = Self.normalizedOptional(clientSecret) {
            nextSecret = trimmedSecret
            try secretStore.saveClientSecret(trimmedSecret)
        } else {
            nextSecret = existingSecret
        }

        let nextFolderId = folderId.map { Self.normalizedOptional($0) } ?? existing.folderId
        let nextFolderName = folderName.map { Self.normalizedOptional($0) } ?? existing.folderName

        let credentialsChanged = existing.clientId != nextClientId
            || (existingSecret ?? "") != (nextSecret ?? "")

        let updated = GDriveConfig(
            clientId: nextClientId,
            folderId: nextFolderId,
            folderName: nextFolderName,
            accountEmail: credentialsChanged ? nil : existing.accountEmail
        )
        try writeConfig(updated)

        if credentialsChanged {
            beginAuthGeneration()
            try? secretStore.deleteTokensData()
        }
    }

    func setFolder(id: String, name: String) throws {
        let safeId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GDriveClient.isValidFileId(safeId) else {
            throw GDriveError.invalidFileId
        }
        var current = config()
        current.folderId = safeId
        current.folderName = Self.normalizedOptional(name)
        try writeConfig(current)
    }

    // MARK: - OAuth PKCE Loopback Flow

    func cancelPendingAuth() {
        if let server = activeLoopback {
            activeLoopback = nil
            server.cancel()
        }
    }

    func authorize() async throws -> GDriveStatus {
        let currentConfig = config()
        guard !currentConfig.clientId.isEmpty else {
            throw GDriveError.missingClientId
        }
        let clientSecret = (try? secretStore.readClientSecret()).flatMap { $0 }

        cancelPendingAuth()
        let generation = beginAuthGeneration()

        let (verifier, challenge) = Self.createPKCEPair()
        let expectedState = Self.randomHex(byteCount: 24)

        let server = try LoopbackCallbackServer(expectedState: expectedState)
        activeLoopback = server
        defer {
            if activeLoopback === server {
                activeLoopback = nil
            }
            server.cancel()
        }

        let redirectURI = server.redirectURI
        guard let authURL = Self.buildAuthorizationURL(
            clientId: currentConfig.clientId,
            redirectURI: redirectURI,
            codeChallenge: challenge,
            state: expectedState
        ) else {
            throw GDriveError.authFailed("Could not construct Google OAuth URL")
        }

        let openHandler = openURL
        let timeoutSeconds = Self.authTimeoutSeconds
        let code: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                server.start(timeoutSeconds: timeoutSeconds) { result in
                    continuation.resume(with: result)
                }
                if !openHandler(authURL) {
                    server.fail(with: GDriveError.authFailed("Failed to open default browser"))
                }
            }
        } onCancel: {
            server.cancel()
        }

        try assertAuthGeneration(generation)

        var params: [(String, String)] = [
            ("client_id", currentConfig.clientId),
            ("code", code),
            ("code_verifier", verifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI)
        ]
        if let clientSecret, !clientSecret.isEmpty {
            params.append(("client_secret", clientSecret))
        }

        let (tokenJson, httpStatus) = try await postFormToken(params)
        guard (200...299).contains(httpStatus),
              let accessToken = tokenJson?.access_token, !accessToken.isEmpty else {
            let reason = Self.sanitizeOAuthError(tokenJson, status: httpStatus)
            throw GDriveError.authFailed(reason)
        }

        let existingTokens = readTokens()
        let refreshToken = Self.normalizedOptional(tokenJson?.refresh_token)
            ?? existingTokens?.refreshToken
            ?? ""
        let expiresIn = (tokenJson?.expires_in).flatMap { $0 > 0 ? $0 : nil } ?? 3600
        let expiresAt = now().timeIntervalSince1970 + expiresIn
        let scope = Self.normalizedOptional(tokenJson?.scope) ?? Self.oauthScope

        var email = Self.extractEmailFromIDToken(tokenJson?.id_token)
        if email == nil {
            email = await fetchAccountEmail(accessToken: accessToken)
        }
        if email == nil {
            email = existingTokens?.accountEmail
        }

        try assertAuthGeneration(generation)
        beginAuthGeneration()

        let storedTokens = GDriveTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            scope: scope,
            accountEmail: email
        )
        try writeTokens(storedTokens)

        var updatedConfig = config()
        updatedConfig.accountEmail = email
        try? writeConfig(updatedConfig)

        return status()
    }

    // MARK: - Token Access & Single-Flight Refresh

    func validAccessToken() async throws -> String {
        try await validAccessToken(forceRefresh: false, failedToken: nil)
    }

    func validAccessToken(forceRefresh: Bool, failedToken: String?) async throws -> String {
        guard let tokens = readTokens() else {
            throw GDriveError.notAuthorized
        }

        let currentTime = now().timeIntervalSince1970
        let isFresh = !tokens.accessToken.isEmpty
            && (tokens.expiresAt - currentTime) > Self.tokenExpirySkewSeconds

        if forceRefresh, let failedToken, isFresh, tokens.accessToken != failedToken {
            return tokens.accessToken
        }

        if !forceRefresh, isFresh {
            return tokens.accessToken
        }

        if let existing = refreshTask {
            return try await existing.value
        }

        let generation = authGeneration
        let task = Task<String, Error> {
            try await self.executeTokenRefresh(generation: generation)
        }
        refreshTask = task
        defer {
            if refreshTask == task {
                refreshTask = nil
            }
        }
        return try await task.value
    }

    private func executeTokenRefresh(generation: Int) async throws -> String {
        try assertAuthGeneration(generation)

        let currentConfig = config()
        guard !currentConfig.clientId.isEmpty else {
            throw GDriveError.missingClientId
        }
        guard let tokens = readTokens(), !tokens.refreshToken.isEmpty else {
            try? secretStore.deleteTokensData()
            throw GDriveError.tokenRefreshFailed("Missing refresh token; please sign in again")
        }

        var params: [(String, String)] = [
            ("client_id", currentConfig.clientId),
            ("grant_type", "refresh_token"),
            ("refresh_token", tokens.refreshToken)
        ]
        if let clientSecret = (try? secretStore.readClientSecret()).flatMap({ $0 }), !clientSecret.isEmpty {
            params.append(("client_secret", clientSecret))
        }

        let tokenJson: GoogleTokenResponse?
        let httpStatus: Int
        do {
            (tokenJson, httpStatus) = try await postFormToken(params)
        } catch {
            if generation != authGeneration {
                throw GDriveError.authCancelled
            }
            if let gdriveError = error as? GDriveError {
                throw gdriveError
            }
            throw GDriveError.tokenRefreshFailed(error.localizedDescription)
        }

        try assertAuthGeneration(generation)

        guard (200...299).contains(httpStatus),
              let accessToken = tokenJson?.access_token, !accessToken.isEmpty else {
            let errorCode = tokenJson?.error ?? ""
            let reason = Self.sanitizeOAuthError(tokenJson, status: httpStatus)
            if Self.permanentRefreshErrors.contains(errorCode) || httpStatus == 400 || httpStatus == 401 {
                try? secretStore.deleteTokensData()
            }
            throw GDriveError.tokenRefreshFailed(reason)
        }

        let latestConfig = config()
        let latestTokens = readTokens()
        guard latestConfig.clientId == currentConfig.clientId,
              latestTokens?.refreshToken == tokens.refreshToken else {
            throw GDriveError.authCancelled
        }

        let expiresIn = (tokenJson?.expires_in).flatMap { $0 > 0 ? $0 : nil } ?? 3600
        let updated = GDriveTokens(
            accessToken: accessToken,
            refreshToken: Self.normalizedOptional(tokenJson?.refresh_token) ?? tokens.refreshToken,
            expiresAt: now().timeIntervalSince1970 + expiresIn,
            scope: Self.normalizedOptional(tokenJson?.scope) ?? tokens.scope,
            accountEmail: tokens.accountEmail
        )
        try assertAuthGeneration(generation)
        try writeTokens(updated)
        return updated.accessToken
    }

    // MARK: - Disconnect

    func disconnect(clearConfig: Bool = false) async {
        cancelPendingAuth()
        beginAuthGeneration()

        let existingTokens = readTokens()
        let tokenToRevoke = Self.normalizedOptional(existingTokens?.refreshToken)
            ?? Self.normalizedOptional(existingTokens?.accessToken)

        if let tokenToRevoke, let url = URL(string: Self.revokeEndpoint) {
            var request = URLRequest(url: url, timeoutInterval: Self.revokeTimeoutSeconds)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formURLEncoded([("token", tokenToRevoke)])
            _ = try? await session.data(for: request)
        }

        try? secretStore.deleteTokensData()
        if clearConfig {
            try? secretStore.deleteClientSecret()
            try? FileManager.default.removeItem(at: configURL)
        } else {
            var current = config()
            current.accountEmail = nil
            try? writeConfig(current)
        }

        beginAuthGeneration()
    }

    // MARK: - Internal Helpers

    @discardableResult
    private func beginAuthGeneration() -> Int {
        authGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        return authGeneration
    }

    private func assertAuthGeneration(_ generation: Int) throws {
        if generation != authGeneration {
            throw GDriveError.authCancelled
        }
    }

    private func writeConfig(_ config: GDriveConfig) throws {
        let dir = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(config)
        try data.write(to: configURL, options: .atomic)
    }

    private func readTokens() -> GDriveTokens? {
        guard let data = try? secretStore.readTokensData(),
              let tokens = try? JSONDecoder().decode(GDriveTokens.self, from: data),
              (!tokens.accessToken.isEmpty || !tokens.refreshToken.isEmpty) else {
            return nil
        }
        return tokens
    }

    private func writeTokens(_ tokens: GDriveTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        try secretStore.saveTokensData(data)
    }

    private func postFormToken(_ params: [(String, String)]) async throws -> (GoogleTokenResponse?, Int) {
        guard let url = URL(string: Self.tokenEndpoint) else {
            throw GDriveError.authFailed("Invalid token endpoint URL")
        }
        var request = URLRequest(url: url, timeoutInterval: Self.tokenRequestTimeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncoded(params)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GDriveError.networkError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GDriveError.networkError("Invalid HTTP response")
        }
        let decoded = try? JSONDecoder().decode(GoogleTokenResponse.self, from: data)
        return (decoded, http.statusCode)
    }

    private func fetchAccountEmail(accessToken: String) async -> String? {
        guard let url = URL(string: Self.userinfoEndpoint) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Self.userinfoTimeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let user = try? JSONDecoder().decode(GoogleUserInfoResponse.self, from: data) else {
            return nil
        }
        return Self.normalizedOptional(user.email)
    }

    private static func buildAuthorizationURL(
        clientId: String,
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) -> URL? {
        guard var components = URLComponents(string: authEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: oauthScope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        return components.url
    }

    private static func formURLEncoded(_ pairs: [(String, String)]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let body: String = pairs.map { key, value -> String in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    private static func sanitizeOAuthError(_ payload: GoogleTokenResponse?, status: Int) -> String {
        let code = normalizedOptional(payload?.error) ?? "http_\(status)"
        if let desc = normalizedOptional(payload?.error_description) {
            return "\(code): \(String(desc.prefix(200)))"
        }
        return code
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Ephemeral POSIX Loopback OAuth Callback Server

private final class LoopbackCallbackServer: @unchecked Sendable {
    private static let callbackPath = "/oauth2callback"
    private static let maxRequestBytes = 16 * 1024

    let redirectURI: String
    private let expectedState: String
    private let lock = NSLock()
    private var listenFD: Int32
    private var finished = false
    private var completion: ((Result<String, Error>) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?

    init(expectedState: String) throws {
        self.expectedState = expectedState
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GDriveError.authFailed("Failed to create loopback socket (errno \(errno))")
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GDriveError.authFailed("Failed to bind loopback socket (errno \(err))")
        }

        guard Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GDriveError.authFailed("Failed to listen on loopback socket (errno \(err))")
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &addrLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GDriveError.authFailed("Failed to read loopback port (errno \(err))")
        }

        let port = UInt16(bigEndian: boundAddr.sin_port)
        self.listenFD = fd
        self.redirectURI = "http://127.0.0.1:\(port)\(Self.callbackPath)"
    }

    func start(timeoutSeconds: TimeInterval, completion: @escaping (Result<String, Error>) -> Void) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            completion(.failure(GDriveError.authCancelled))
            return
        }
        self.completion = completion
        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(with: .failure(GDriveError.authTimeout))
        }
        self.timeoutWorkItem = timeout
        let fd = self.listenFD
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + timeoutSeconds,
            execute: timeout
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    func cancel() {
        finish(with: .failure(GDriveError.authCancelled))
    }

    func fail(with error: Error) {
        finish(with: .failure(error))
    }

    private func finish(with result: Result<String, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = completion
        completion = nil
        let timeout = timeoutWorkItem
        timeoutWorkItem = nil
        let fd = listenFD
        listenFD = -1
        lock.unlock()

        timeout?.cancel()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        callback?(result)
    }

    private func isFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    private func acceptLoop(listenFD: Int32) {
        while !isFinished() {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 200)
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if isFinished() { return }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let outcome = handleConnection(clientFD)
            Darwin.close(clientFD)
            if let outcome {
                finish(with: outcome)
                return
            }
        }
    }

    private func handleConnection(_ clientFD: Int32) -> Result<String, Error>? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var raw = Data()
        while raw.count < Self.maxRequestBytes {
            let count = Darwin.recv(clientFD, &buffer, buffer.count, 0)
            if count <= 0 { break }
            raw.append(buffer, count: count)
            if raw.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }

        guard let requestText = String(data: raw, encoding: .utf8),
              let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first else {
            Self.sendPlain(clientFD, status: "400 Bad Request", body: "Bad Request")
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            Self.sendPlain(clientFD, status: "405 Method Not Allowed", body: "Method Not Allowed")
            return nil
        }

        let target = String(parts[1])
        guard let components = URLComponents(string: "http://127.0.0.1" + target),
              components.path == Self.callbackPath else {
            Self.sendPlain(clientFD, status: "404 Not Found", body: "Not Found")
            return nil
        }

        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { first, _ in first }
        )

        // Verify state before error/code so an unauthenticated local request
        // cannot settle or cancel an active browser sign-in.
        guard let state = query["state"], state == expectedState else {
            Self.sendHTML(
                clientFD,
                status: "400 Bad Request",
                title: "授权响应无效",
                message: "State 校验失败，请关闭此标签页后重试。",
                success: false
            )
            return nil
        }

        if let errorParam = query["error"] {
            let isCancelled = errorParam == "access_denied"
            Self.sendHTML(
                clientFD,
                status: "200 OK",
                title: isCancelled ? "已取消授权" : "授权失败",
                message: isCancelled
                    ? "已取消 Google Drive 登录，可以关闭此标签页。"
                    : "Google Drive 返回错误（\(errorParam)），可以关闭此标签页。",
                success: false
            )
            return .failure(
                isCancelled
                    ? GDriveError.authCancelled
                    : GDriveError.authFailed(errorParam)
            )
        }

        guard let code = query["code"], !code.isEmpty else {
            Self.sendHTML(
                clientFD,
                status: "400 Bad Request",
                title: "授权响应无效",
                message: "回调中缺少授权码，请关闭此标签页后重试。",
                success: false
            )
            return .failure(GDriveError.authFailed("Missing authorization code"))
        }

        Self.sendHTML(
            clientFD,
            status: "200 OK",
            title: "已连接 Google Drive",
            message: "授权已完成，可以关闭此标签页并返回 LyricsAdapter。",
            success: true
        )
        return .success(code)
    }

    private static func sendPlain(_ fd: Int32, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\n"
            + "Connection: close\r\n\r\n"
        writeAll(fd, Data(header.utf8) + bodyData)
    }

    private static func sendHTML(_ fd: Int32, status: String, title: String, message: String, success: Bool) {
        let accent = success ? "#16a34a" : "#dc2626"
        let html = """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>\(escapeHTML(title)) — LyricsAdapter</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; background: #111318; color: #f3f4f6; }
            .card { max-width: 420px; padding: 28px 32px; border-radius: 14px; background: #1b1f27; border: 1px solid rgba(255,255,255,0.08); text-align: center; }
            h1 { margin: 0 0 10px; font-size: 18px; color: \(accent); }
            p { margin: 0; font-size: 14px; line-height: 1.5; color: #cbd5e1; }
          </style>
        </head>
        <body>
          <main class="card">
            <h1>\(escapeHTML(title))</h1>
            <p>\(escapeHTML(message))</p>
          </main>
        </body>
        </html>
        """
        let bodyData = Data(html.utf8)
        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Cache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
            + "Content-Length: \(bodyData.count)\r\n"
            + "Connection: close\r\n\r\n"
        writeAll(fd, Data(header.utf8) + bodyData)
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                let count = Darwin.send(fd, base.advanced(by: sent), rawBuffer.count - sent, 0)
                if count <= 0 { break }
                sent += count
            }
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
