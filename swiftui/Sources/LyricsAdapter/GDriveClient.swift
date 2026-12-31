// SPDX-License-Identifier: GPL-3.0-only
// Native SwiftUI port of electron/services/gdriveClient.ts.
// Lists folders (resolving shortcuts), scans audio libraries recursively with
// sidecar lyrics matching (TTML > QRC > YRC > LRC), and maps files into
// RemotePlaylist entries with authenticated Drive media streams.
import Foundation

struct GDriveFolder: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

struct GDriveAudioFile: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let size: Int64
    let modifiedTime: String?
    let lyricsFileId: String?
    let lyricsExtension: String?
}

private struct DriveListResponse: Decodable {
    let nextPageToken: String?
    let files: [DriveFileResource]?
}

private struct DriveShortcutDetails: Decodable {
    let targetId: String?
    let targetMimeType: String?
}

private struct DriveFileResource: Decodable {
    let id: String?
    let name: String?
    let mimeType: String?
    let size: String?
    let modifiedTime: String?
    let shortcutDetails: DriveShortcutDetails?
}

private struct DriveErrorEnvelope: Decodable {
    struct Body: Decodable {
        struct Entry: Decodable {
            let reason: String?
            let message: String?
        }
        let message: String?
        let status: String?
        let errors: [Entry]?
    }
    let error: Body?
}

struct GDriveClient: Sendable {
    static let filesEndpoint = "https://www.googleapis.com/drive/v3/files"
    static let folderMimeType = "application/vnd.google-apps.folder"
    static let shortcutMimeType = "application/vnd.google-apps.shortcut"
    static let rootFolderId = "root"

    static let pageSize = 1000
    static let maxPagesPerList = 20
    static let maxScanFolders = 500
    static let maxTextFileBytes = 2 * 1024 * 1024
    static let requestTimeoutSeconds: TimeInterval = 30

    static let audioExtensions: Set<String> = [
        "mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac"
    ]
    static let lyricsExtensionsPriority: [String] = ["ttml", "qrc", "yrc", "lrc"]

    private static let lyricsExtensions: Set<String> = Set(lyricsExtensionsPriority)

    let session: URLSession
    let tokenProvider: @Sendable () async throws -> String

    init(
        session: URLSession = .shared,
        tokenProvider: @escaping @Sendable () async throws -> String = {
            try await GDriveAuth.shared.validAccessToken()
        }
    ) {
        self.session = session
        self.tokenProvider = tokenProvider
    }

    // MARK: - Validation & Helpers

    static func isValidFileId(_ id: String) -> Bool {
        let count = id.utf8.count
        guard count >= 4 && count <= 128 else { return false }
        for byte in id.utf8 {
            let isUpper = byte >= 0x41 && byte <= 0x5A
            let isLower = byte >= 0x61 && byte <= 0x7A
            let isDigit = byte >= 0x30 && byte <= 0x39
            if !(isUpper || isLower || isDigit || byte == 0x5F || byte == 0x2D) {
                return false
            }
        }
        return true
    }

    static func isAudioFileName(_ name: String) -> Bool {
        guard let ext = fileExtensionLower(of: name) else { return false }
        return audioExtensions.contains(ext)
    }

    static func isLyricsFileName(_ name: String) -> Bool {
        guard let ext = fileExtensionLower(of: name) else { return false }
        return lyricsExtensions.contains(ext)
    }

    static func mediaURL(for fileId: String) -> URL? {
        let safeId = fileId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidFileId(safeId) else { return nil }
        return URL(string: "\(filesEndpoint)/\(safeId)?alt=media")
    }

    private static func fileExtensionLower(of fileName: String) -> String? {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else {
            return nil
        }
        let next = fileName.index(after: dot)
        guard next < fileName.endIndex else { return nil }
        return fileName[next...].lowercased()
    }

    private static func stem(of fileName: String) -> String {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else {
            return fileName
        }
        return String(fileName[..<dot])
    }

    private static func lyricsPriority(for ext: String) -> Int {
        lyricsExtensionsPriority.firstIndex(of: ext.lowercased()) ?? Int.max
    }

    private static func resolveFolderEntry(_ item: DriveFileResource) -> GDriveFolder? {
        guard let name = item.name, !name.isEmpty else { return nil }
        if item.mimeType == folderMimeType {
            guard let id = item.id, isValidFileId(id) else { return nil }
            return GDriveFolder(id: id, name: name)
        }
        if item.mimeType == shortcutMimeType,
           let details = item.shortcutDetails,
           details.targetMimeType == folderMimeType,
           let targetId = details.targetId,
           isValidFileId(targetId) {
            return GDriveFolder(id: targetId, name: name)
        }
        return nil
    }

    // MARK: - Folder Listing

    func listFolders(parentId: String = rootFolderId) async throws -> [GDriveFolder] {
        let safeParentId = parentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidFileId(safeParentId) else {
            throw GDriveError.invalidFileId
        }

        var folders = try await listFolderChildren(parentId: safeParentId)
        if folders.isEmpty && safeParentId != Self.rootFolderId {
            if let targetId = try await resolveFolderShortcutTarget(folderId: safeParentId) {
                folders = try await listFolderChildren(parentId: targetId)
            }
        }
        return folders
    }

    private func listFolderChildren(parentId: String) async throws -> [GDriveFolder] {
        var foldersById: [String: GDriveFolder] = [:]
        var usedTokens = Set<String>()
        var pageToken: String?
        var pagesFetched = 0

        repeat {
            try Task.checkCancellation()
            if let token = pageToken { usedTokens.insert(token) }

            let query = "'\(parentId)' in parents and trashed = false"
                + " and (mimeType = '\(Self.folderMimeType)' or mimeType = '\(Self.shortcutMimeType)')"
            var components = URLComponents(string: Self.filesEndpoint)!
            var items = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken, files(id, name, mimeType, shortcutDetails(targetId, targetMimeType))"),
                URLQueryItem(name: "orderBy", value: "name"),
                URLQueryItem(name: "pageSize", value: String(Self.pageSize)),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let token = pageToken {
                items.append(URLQueryItem(name: "pageToken", value: token))
            }
            components.queryItems = items

            guard let url = components.url else {
                throw GDriveError.invalidFileId
            }
            let page: DriveListResponse = try await fetchJSON(url: url)
            for resource in page.files ?? [] {
                guard let folder = Self.resolveFolderEntry(resource),
                      foldersById[folder.id] == nil else { continue }
                foldersById[folder.id] = folder
            }

            pagesFetched += 1
            pageToken = try Self.nextPageToken(
                from: page,
                usedTokens: usedTokens,
                pagesFetched: pagesFetched
            )
        } while pageToken != nil

        return foldersById.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func resolveFolderShortcutTarget(folderId: String) async throws -> String? {
        var components = URLComponents(string: "\(Self.filesEndpoint)/\(folderId)")!
        components.queryItems = [
            URLQueryItem(name: "fields", value: "id, name, mimeType, shortcutDetails(targetId, targetMimeType)"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw GDriveError.invalidFileId
        }
        let resource: DriveFileResource = try await fetchJSON(url: url)
        guard resource.mimeType == Self.shortcutMimeType else { return nil }
        guard let details = resource.shortcutDetails,
              details.targetMimeType == Self.folderMimeType,
              let targetId = details.targetId,
              Self.isValidFileId(targetId) else {
            throw GDriveError.apiError(400, "Selected folder shortcut does not point to a valid folder")
        }
        return targetId
    }

    // MARK: - Recursive Audio Scan

    func scanAudioFiles(
        folderId: String,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [GDriveAudioFile] {
        let safeFolderId = folderId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidFileId(safeFolderId) else {
            throw GDriveError.invalidFileId
        }

        let rootId: String
        if safeFolderId == Self.rootFolderId {
            rootId = safeFolderId
        } else {
            rootId = (try await resolveFolderShortcutTarget(folderId: safeFolderId)) ?? safeFolderId
        }
        var visited = Set<String>([rootId])
        var queue: [String] = [rootId]
        var cursor = 0
        var discovered: [GDriveAudioFile] = []

        while cursor < queue.count {
            try Task.checkCancellation()
            let currentFolderId = queue[cursor]
            cursor += 1

            var folderAudio: [(id: String, name: String, size: Int64, modifiedTime: String?)] = []
            var sidecarsByStem: [String: (id: String, ext: String, priority: Int)] = [:]
            var usedTokens = Set<String>()
            var pageToken: String?
            var pagesFetched = 0

            repeat {
                try Task.checkCancellation()
                if let token = pageToken { usedTokens.insert(token) }

                let query = "'\(currentFolderId)' in parents and trashed = false"
                var components = URLComponents(string: Self.filesEndpoint)!
                var items = [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "fields", value: "nextPageToken, files(id, name, mimeType, size, modifiedTime, shortcutDetails(targetId, targetMimeType))"),
                    URLQueryItem(name: "pageSize", value: String(Self.pageSize)),
                    URLQueryItem(name: "supportsAllDrives", value: "true"),
                    URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
                ]
                if let token = pageToken {
                    items.append(URLQueryItem(name: "pageToken", value: token))
                }
                components.queryItems = items

                guard let url = components.url else {
                    throw GDriveError.invalidFileId
                }
                let page: DriveListResponse = try await fetchJSON(url: url)

                for resource in page.files ?? [] {
                    guard let id = resource.id, let name = resource.name, !name.isEmpty,
                          Self.isValidFileId(id) else { continue }

                    if resource.mimeType == Self.folderMimeType || resource.mimeType == Self.shortcutMimeType {
                        if let folder = Self.resolveFolderEntry(resource),
                           !visited.contains(folder.id),
                           visited.count < Self.maxScanFolders {
                            visited.insert(folder.id)
                            queue.append(folder.id)
                        }
                        continue
                    }

                    if Self.isLyricsFileName(name), let ext = Self.fileExtensionLower(of: name) {
                        let key = Self.stem(of: name).lowercased()
                        let priority = Self.lyricsPriority(for: ext)
                        if let existing = sidecarsByStem[key], existing.priority <= priority {
                            continue
                        }
                        sidecarsByStem[key] = (id: id, ext: ext, priority: priority)
                        continue
                    }

                    if Self.isAudioFileName(name) {
                        let parsedSize = resource.size.flatMap(Int64.init).flatMap { $0 >= 0 ? $0 : nil } ?? 0
                        let modified = resource.modifiedTime.flatMap { $0.isEmpty ? nil : $0 }
                        folderAudio.append((id: id, name: name, size: parsedSize, modifiedTime: modified))
                    }
                }

                pagesFetched += 1
                pageToken = try Self.nextPageToken(
                    from: page,
                    usedTokens: usedTokens,
                    pagesFetched: pagesFetched
                )
            } while pageToken != nil

            for audio in folderAudio {
                let sidecar = sidecarsByStem[Self.stem(of: audio.name).lowercased()]
                discovered.append(
                    GDriveAudioFile(
                        id: audio.id,
                        name: audio.name,
                        size: audio.size,
                        modifiedTime: audio.modifiedTime,
                        lyricsFileId: sidecar?.id,
                        lyricsExtension: sidecar?.ext
                    )
                )
            }
            onProgress?(discovered.count)
        }

        return discovered
    }

    // MARK: - Text Download & Playlist Mapping

    func downloadTextFile(fileId: String) async throws -> String {
        guard let url = Self.mediaURL(for: fileId) else {
            throw GDriveError.invalidFileId
        }
        let token = try await tokenProvider()
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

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
        guard (200...299).contains(http.statusCode) else {
            throw GDriveError.apiError(http.statusCode, Self.extractErrorMessage(from: data, status: http.statusCode))
        }
        if http.expectedContentLength > Int64(Self.maxTextFileBytes) || data.count > Self.maxTextFileBytes {
            throw GDriveError.apiError(413, "Sidecar lyrics file exceeds 2 MiB limit")
        }
        guard var text = String(data: data, encoding: .utf8) else {
            throw GDriveError.apiError(http.statusCode, "File is not valid UTF-8 text")
        }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        return text
    }

    func remotePlaylist(from files: [GDriveAudioFile]) -> RemotePlaylist {
        let client = self
        let entries: [RemoteSong] = files.compactMap { file in
            guard let url = Self.mediaURL(for: file.id) else { return nil }
            let title = Self.stem(of: file.name)
            let lyricsLoader: (@Sendable () async throws -> [String: String])?
            if let lyricsId = file.lyricsFileId,
               Self.isValidFileId(lyricsId),
               let lyricsExt = file.lyricsExtension?.lowercased() {
                lyricsLoader = {
                    let text = try await client.downloadTextFile(fileId: lyricsId)
                    guard !text.isEmpty else { return [:] }
                    switch lyricsExt {
                    case "ttml": return ["TTML": text]
                    case "qrc": return ["QRC": text]
                    case "yrc": return ["YRC": text]
                    default: return ["LYRICS": text]
                    }
                }
            } else {
                lyricsLoader = nil
            }
            return RemoteSong(
                library: .cloud,
                key: "gdrive/\(file.id)",
                title: title,
                artist: "",
                album: "",
                duration: 0,
                artworkURL: nil
            ) { _ in
                let token = try await client.tokenProvider()
                return StreamRequest(
                    url: url,
                    headers: ["Authorization": "Bearer \(token)"],
                    quality: .flac,
                    lyrics: lyricsLoader
                )
            }
        }
        return RemotePlaylist(entries)
    }

    // MARK: - Transport Helpers

    private func fetchJSON<T: Decodable>(url: URL) async throws -> T {
        let token = try await tokenProvider()
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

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
        guard (200...299).contains(http.statusCode) else {
            throw GDriveError.apiError(http.statusCode, Self.extractErrorMessage(from: data, status: http.statusCode))
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw GDriveError.apiError(http.statusCode, "Invalid JSON response")
        }
    }

    private static func nextPageToken(
        from page: DriveListResponse,
        usedTokens: Set<String>,
        pagesFetched: Int
    ) throws -> String? {
        guard let next = page.nextPageToken, !next.isEmpty else { return nil }
        if usedTokens.contains(next) {
            throw GDriveError.apiError(500, "Repeated pagination token")
        }
        if pagesFetched >= maxPagesPerList {
            return nil
        }
        return next
    }

    private static func extractErrorMessage(from data: Data, status: Int) -> String {
        if let envelope = try? JSONDecoder().decode(DriveErrorEnvelope.self, from: data),
           let body = envelope.error {
            if let reason = body.errors?.first?.reason, !reason.isEmpty {
                return reason
            }
            if let message = body.message, !message.isEmpty {
                return String(message.prefix(200))
            }
            if let statusText = body.status, !statusText.isEmpty {
                return statusText
            }
        }
        return "HTTP \(status)"
    }
}
