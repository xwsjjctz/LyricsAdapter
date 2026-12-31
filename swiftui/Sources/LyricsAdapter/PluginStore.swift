// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Only explicitly approved packages participate. Placing a directory under Plugins never grants trust.
struct PluginStore {
    struct Approval: Codable, Equatable {
        let manifestDigest, codeDigest: String
        var enabled: Bool
        var libraryDigest: String?
    }

    let directory: URL
    private var index: URL { directory.appending(path: "installed.json") }
    private let files = FileManager.default

    // FileManager.fileExists also returns false for dangling symbolic links.
    private func exists(_ url: URL, as type: FileAttributeType) throws -> Bool {
        do {
            let attributes = try files.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type else { throw PluginError.unsafePath }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    func approvals() throws -> [String: Approval] {
        guard try exists(directory.deletingLastPathComponent(), as: .typeDirectory),
              try exists(directory, as: .typeDirectory),
              try exists(index, as: .typeRegular) else { return [:] }
        let bytes = try PluginPackage.read(index, limit: 1024 * 1024)
        let records = try JSONDecoder().decode([String: Approval].self, from: bytes)
        guard records.keys.allSatisfy(PluginManifest.validID) else { throw PluginError.unsafePath }
        return records
    }

    private func save(_ records: [String: Approval]) throws {
        let bytes = try JSONEncoder().encode(records)
        guard bytes.count <= 1024 * 1024 else { throw PluginError.oversized }
        try bytes.write(to: index, options: .atomic)
    }

    private func location(_ id: String) throws -> URL {
        guard PluginManifest.validID(id) else { throw PluginError.unsafePath }
        return directory.appending(path: id, directoryHint: .isDirectory)
    }

    func load(_ id: String, approved: Approval) throws -> (manifest: PluginManifest, code: Data) {
        let folder = try location(id)
        guard try exists(folder, as: .typeDirectory) else { throw PluginError.unavailable }
        let data = try PluginPackage.read(folder.appending(path: "manifest.json"), limit: PluginPackage.manifestLimit)
        guard PluginPackage.digest(data) == approved.manifestDigest else { throw PluginError.checksum }
        let manifest = try PluginManifest.parse(data)
        guard manifest.id == id else { throw PluginError.invalidManifest }
        let code = try PluginPackage.read(folder.appending(path: manifest.main), limit: PluginPackage.codeLimit)
        guard PluginPackage.digest(code) == approved.codeDigest else { throw PluginError.checksum }
        return (manifest, code)
    }

    func importedLibraries() throws -> [String: ElectronQueues] {
        var libraries: [String: ElectronQueues] = [:]
        for (id, approval) in try approvals() {
            guard let digest = approval.libraryDigest,
                  let folder = try? location(id), (try? exists(folder, as: .typeDirectory)) == true,
                  let bytes = try? PluginPackage.read(folder.appending(path: ".electron-library.json"),
                                                      limit: 96 * 1024 * 1024),
                  PluginPackage.digest(bytes) == digest else { continue }
            libraries[id] = try? JSONDecoder().decode(ElectronQueues.self, from: bytes)
        }
        return libraries
    }

    func install(_ package: PluginPackage, replacing previous: Approval?,
                 importedSettings: [String: String] = [:], enableImported: Bool = false,
                 library: ElectronQueues? = nil) throws {
        let id = package.manifest.id
        var records = try approvals()
        guard records[id] == previous else { throw PluginError.unavailable }
        let folder = try location(id)
        let existing = try exists(folder, as: .typeDirectory)
        guard !existing || previous != nil else { throw PluginError.unsafePath }
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staging = directory.appending(path: ".install-\(UUID())")
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        try package.manifestData.write(to: staging.appending(path: "manifest.json"))
        try package.code.write(to: staging.appending(path: package.manifest.main))

        try PluginSettingsStorage.stageImportedSettings(importedSettings, in: staging)

        let indexName = ".electron-library.json"
        var libraryDigest: String?
        if let library {
            let bytes = try JSONEncoder().encode(library)
            try bytes.write(to: staging.appending(path: indexName))
            libraryDigest = PluginPackage.digest(bytes)
        } else if let digest = previous?.libraryDigest,
                  let bytes = try? PluginPackage.read(folder.appending(path: indexName), limit: 96 * 1024 * 1024),
                  PluginPackage.digest(bytes) == digest {
            try bytes.write(to: staging.appending(path: indexName))
            libraryDigest = digest
        }

        // Keep the previous code until the approval has also been committed. Updates start disabled.
        let backup = directory.appending(path: ".previous-\(UUID())")
        if existing { try files.moveItem(at: folder, to: backup) }
        do {
            try files.moveItem(at: staging, to: folder)
            records[id] = Approval(manifestDigest: PluginPackage.digest(package.manifestData),
                                   codeDigest: package.codeDigest, enabled: enableImported && previous == nil,
                                   libraryDigest: libraryDigest)
            do { try save(records) }
            catch {
                try? files.removeItem(at: folder)
                throw error
            }
        } catch {
            if existing { try? files.moveItem(at: backup, to: folder) }
            throw error
        }
        if existing { try? files.removeItem(at: backup) }
    }

    func setEnabled(_ enabled: Bool, for id: String) throws {
        var records = try approvals()
        guard let approved = records[id] else { throw PluginError.unavailable }
        if enabled, let reason = try load(id, approved: approved).manifest.blocked { throw reason }
        records[id]?.enabled = enabled
        try save(records)
    }

    func uninstall(_ id: String) throws {
        var records = try approvals()
        guard records.removeValue(forKey: id) != nil else { throw PluginError.unavailable }
        let folder = try location(id)
        if try exists(folder, as: .typeDirectory) { try files.removeItem(at: folder) }
        try save(records)
    }
}
