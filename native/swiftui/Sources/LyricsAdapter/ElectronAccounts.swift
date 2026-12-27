// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Decoded only from the verified migration assistant's private pipe.
struct ElectronAccounts: Decodable, Sendable {
    struct DAV: Decodable, Sendable {
        let serverUrl, username, password: String
    }
    struct Drive: Decodable, Sendable {
        let clientId: String
        let clientSecret, folderId, folderName: String?
    }
    struct Tokens: Decodable, Sendable {
        let accessToken, refreshToken, scope, accountEmail: String?
        let expiresAt: Double?
    }
    struct Plugin: Decodable, Sendable {
        let id, digest: String
        let source, manifestData: Data
        let secrets, settings: [String: String]
        let wasEnabled: Bool
        let library: ElectronQueues?
    }
    struct CloudReference: Decodable, Sendable {
        let resume: Double?
        let webdavPath, fileName, gdriveFileId, gdriveLrcFileId: String?
    }
    let cloud: [CloudReference]
    let version: Int
    let dav: DAV?
    let drive: Drive?
    let tokens: Tokens?
    let plugins: [Plugin]
    let skipped: Int

    struct Result {
        var webdav: WebDAVAccount?
        var cloud: [CloudReference] = []
        var driveFolder: String?
        var driveImported = false
        var libraries: [String: ElectronQueues] = [:]
        var plugins = 0
        var skipped = 0
        var failed = 0
    }

    func apply(webDAV: any WebDAVCredentialStore, google: GDriveAuth, service: PluginService,
               enablePrevious: Bool) async throws -> Result {
        guard version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        var result = Result(cloud: cloud, skipped: skipped)
        if let dav {
            do {
                let account = try WebDAVAccount(server: dav.serverUrl, username: dav.username, password: dav.password)
                if try await webDAV.importIfAbsent(account) { result.webdav = account }
                else { result.skipped += 1 }
            } catch { result.failed += 1 }
        }
        if let drive {
            do {
                if try await google.importIfAbsent(drive, tokens: tokens) {
                    result.driveImported = true
                    if await google.status().authorized { result.driveFolder = drive.folderId }
                } else { result.skipped += 1 }
            } catch { result.failed += 1 }
        }
        for plugin in plugins {
            do {
                if try await service.importIfAbsent(plugin, enablePrevious: enablePrevious) {
                    result.plugins += 1
                    result.libraries[plugin.id] = plugin.library
                } else { result.skipped += 1 }
            } catch { result.failed += 1 }
        }
        return result
    }
}
