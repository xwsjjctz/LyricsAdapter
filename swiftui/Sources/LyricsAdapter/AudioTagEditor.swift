// SPDX-License-Identifier: GPL-3.0-only
// Field policy: electron/services/metadata/{audioMetadataService,wordLyricsTagService}.ts.
// Export is opt-in and never a write-back. Only the three text fields are replaced.
import Darwin
import Foundation

enum AudioTagEditor {
    static let editableFormats = ["mp3", "flac"]

    /// Same keys as FLACTags. Leave QRC, YRC and line lyrics separate for CaptionFile.
    static func fields(at url: URL, includeLyrics: Bool = true) async -> [String: String] {
        guard isLocalFile(url), !Task.isCancelled else { return [:] }
        switch url.pathExtension.lowercased() {
        case "flac": return FLACTags.fields(at: url, includeLyrics: includeLyrics)
        case "m4a": return await M4AMetadata.fields(at: url, includeLyrics: includeLyrics)
        case "mp3":
            guard let input = try? Source(url) else { return [:] }
            defer { try? input.file.close() }
            return (try? input.mp3Fields(includeLyrics: includeLyrics)) ?? [:]
        default: return [:]
        }
    }

    /// Supply a user-selected, *new* destination. Empty values clear their fields.
    static func exportCopy(of source: URL, to destination: URL,
                           title: String, artist: String, album: String) async throws {
        try Task.checkCancellation()
        let format = source.pathExtension.lowercased()
        guard isLocalFile(source), isLocalFile(destination), source.standardizedFileURL != destination.standardizedFileURL,
              editableFormats.contains(format), destination.pathExtension.lowercased() == format else {
            throw Failure.invalidPath
        }
        let values = [("TITLE", title), ("ARTIST", artist), ("ALBUM", album)]
        guard values.allSatisfy({ $0.1.utf8.count <= 64 * 1024 && !$0.1.utf8.contains(0) }) else {
            throw Failure.invalidText
        }
        let input = try Source(source)
        defer { try? input.file.close() }
        let changes = try format == "mp3" ? input.mp3Changes(values) : input.flacChanges(values)
        try input.publish(changes, to: destination)
    }

    static func isLocalFile(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && (url.host == nil || url.host == "" || url.host == "localhost")
            && !url.path.utf8.contains(0) && !url.lastPathComponent.contains("/")
    }

    enum Failure: LocalizedError {
        case invalidPath, invalidText, invalidTag, unsupported, changed

        var errorDescription: String? {
            switch self {
            case .invalidPath: return "请选择同格式的全新本地 MP3 或 FLAC 文件。"
            case .invalidText: return "标签文字不能含空字符或超过 64 KiB。"
            case .invalidTag: return "文件格式或标签长度无效，未导出。"
            case .unsupported: return "无法安全保留此文件的标签，未导出。"
            case .changed: return "源文件在导出过程中发生变化，请重试。"
            }
        }
    }

    /// Ordered, non-overlapping byte ranges in the original file.
    struct Change {
        let range: Range<Int>
        let data: Data

        init(_ range: Range<Int>, _ data: Data = Data()) {
            self.range = range
            self.data = data
        }
    }

    struct Source {
        typealias Failure = AudioTagEditor.Failure
        typealias Change = AudioTagEditor.Change

        fileprivate let file: FileHandle
        private let info: stat
        var size: Int { Int(info.st_size) }

        fileprivate init(_ url: URL) throws {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw systemError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var initial = stat()
            guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG else {
                try? handle.close()
                throw Failure.invalidPath
            }
            file = handle
            info = initial
        }

        func bytes(_ start: Int, _ count: Int) throws -> Data {
            guard start >= 0, count >= 0, count <= size - start else { throw Failure.invalidTag }
            if count == 0 { return Data() }
            try file.seek(toOffset: UInt64(start))
            guard let data = try file.read(upToCount: count), data.count == count else { throw Failure.changed }
            return data
        }

        /// Pin the directory while staging and publishing. RENAME_EXCL, not the
        /// preliminary check, prevents replacing a file or symlink created mid-copy.
        fileprivate func publish(_ changes: [Change], to url: URL) throws {
            let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard directory >= 0 else { throw systemError() }
            defer { close(directory) }
            let name = url.lastPathComponent
            var existing = stat()
            guard fstatat(directory, name, &existing, AT_SYMLINK_NOFOLLOW) != 0 else {
                throw CocoaError(.fileWriteFileExists)
            }
            guard errno == ENOENT else { throw systemError() }
            let temporary = ".lyricsadapter-\(UUID().uuidString)"
            let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw systemError() }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                var cursor = 0
                for change in changes + [Change(size..<size)] {
                    guard cursor <= change.range.lowerBound, change.range.upperBound <= size else {
                        throw Failure.invalidTag
                    }
                    while cursor < change.range.lowerBound {
                        try Task.checkCancellation()
                        let count = min(1024 * 1024, change.range.lowerBound - cursor)
                        try autoreleasepool { try output.write(contentsOf: bytes(cursor, count)) }
                        cursor += count
                    }
                    if !change.data.isEmpty { try output.write(contentsOf: change.data) }
                    cursor = change.range.upperBound
                }
                try output.synchronize()
                try output.close()
                var final = stat()
                guard fstat(file.fileDescriptor, &final) == 0, final.st_size == info.st_size,
                      final.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                      final.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Failure.changed }
                try Task.checkCancellation()
                guard renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw systemError()
                }
            } catch {
                try? output.close()
                unlinkat(directory, temporary, 0)
                throw error
            }
        }
    }

    private static func systemError() -> Error {
        let code = errno
        if code == EEXIST { return CocoaError(.fileWriteFileExists) }
        return POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
