// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Security

struct WebDAVAccount: Sendable, CustomReflectable {
    let root: URL
    let username: String
    private let password: String

    init(server: String, username: String, password: String) throws {
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.username.isEmpty, !self.username.contains(":"), !password.isEmpty,
              self.username.rangeOfCharacter(from: .controlCharacters) == nil,
              password.rangeOfCharacter(from: .controlCharacters) == nil else { throw WebDAVError.credentials }
        root = try WebDAVAddress.root(server)
        self.password = password
    }

    var authorization: String {
        "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    var customMirror: Mirror { Mirror(self, children: [:]) }

    fileprivate var keychainValue: [String: String] {
        ["server": root.absoluteString, "username": username, "password": password]
    }
}

protocol WebDAVCredentialStore: Sendable {
    func read() async throws -> WebDAVAccount
    func save(_ account: WebDAVAccount) async throws
    func clear() async throws
    func importIfAbsent(_ account: WebDAVAccount) async throws -> Bool
}

extension WebDAVCredentialStore {
    func importIfAbsent(_ account: WebDAVAccount) async throws -> Bool {
        do { _ = try await read(); return false }
        catch WebDAVError.notSaved { try await save(account); return true }
    }
}

// A single local generic-password item. No launch/onAppear reads, UserDefaults,
// iCloud sync or fallback to a file. Keep blocking Security calls off MainActor.
actor WebDAVKeychain: WebDAVCredentialStore {
    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.lyricsadapter.swiftui.webdav",
         kSecAttrAccount as String: "connection",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> WebDAVAccount {
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw WebDAVError.notSaved }
        guard status == errSecSuccess, let data = result as? Data,
              let item = try? PropertyListDecoder().decode([String: String].self, from: data),
              let url = item["server"], let name = item["username"], let password = item["password"]
        else { throw WebDAVError.keychain }
        return try WebDAVAccount(server: url, username: name, password: password)
    }

    func importIfAbsent(_ account: WebDAVAccount) async throws -> Bool {
        var item = key
        item[kSecValueData as String] = try PropertyListEncoder().encode(account.keychainValue)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else { throw WebDAVError.keychain }
        return true
    }

    func save(_ account: WebDAVAccount) throws {
        try Task.checkCancellation()
        guard let data = try? PropertyListEncoder().encode(account.keychainValue) else { throw WebDAVError.keychain }
        let values = [kSecValueData as String: data]
        var status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = key
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WebDAVError.keychain }
    }

    func clear() throws {
        try Task.checkCancellation()
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WebDAVError.keychain }
    }
}
