// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// electron-updater caches the same macOS archive in two places. Only retire
/// files identified by its completed-download manifest, never the profile.
enum ElectronUpdateCache {
    private struct Manifest: Decodable {
        let fileName: String
        let sha512: String
    }

    static var directory: URL {
        URL.cachesDirectory.appending(path: "lyrics-adapter-updater")
    }

    static func cleanAfterUpgrade() {
        let app = Bundle.main
        guard app.bundleIdentifier == "com.lyricsadapter.app",
              app.object(forInfoDictionaryKey: "LAMigrationSHA256") != nil,
              let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let info = try? app.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
              info.volumeIsReadOnly == false else { return }
        let root = directory
        Task.detached(priority: .utility) { clean(root, installed: version) }
    }

    static func clean(_ root: URL, installed: String) {
        guard let version = NativeUpdateVersion(installed) else { return }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let cache = open(root.path, flags)
        guard cache >= 0 else { return }
        defer { close(cache) }
        let pending = openat(cache, "pending", flags)
        guard pending >= 0 else { return }
        defer { close(pending) }
        guard let file = regularFile("update-info.json", in: pending),
              let data = try? file.read(upToCount: 8193), data.count <= 8192,
              let record = try? JSONDecoder().decode(Manifest.self, from: data),
              let match = record.fileName.wholeMatch(of: #/LyricsAdapter-([A-Za-z0-9.+-]+)-mac-arm64\.zip/#),
              let downloaded = NativeUpdateVersion(String(match.1)), downloaded <= version,
              let expected = Data(base64Encoded: record.sha512), expected.count == 64 else { return }

        // A different update may be downloading. Keep its files and receipt.
        for (directory, name) in [(cache, "update.zip"), (pending, record.fileName)] {
            var info = stat()
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT { continue }
                return
            }
            guard let archive = regularFile(name, in: directory),
                  digest(archive) == expected, unchanged(name, in: directory, original: archive),
                  unchanged("update-info.json", in: pending, original: file),
                  unlinkat(directory, name, 0) == 0 else { return }
        }
        guard unchanged("update-info.json", in: pending, original: file) else { return }
        for directory in [cache, pending] {
            if let map = regularFile("current.blockmap", in: directory),
               unchanged("current.blockmap", in: directory, original: map) {
                unlinkat(directory, "current.blockmap", 0)
            }
        }
        unlinkat(pending, "update-info.json", 0)
    }

    private static func regularFile(_ name: String, in directory: Int32) -> FileHandle? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return handle
    }

    private static func unchanged(_ name: String, in directory: Int32, original: FileHandle) -> Bool {
        var a = stat(), b = stat()
        return fstat(original.fileDescriptor, &a) == 0 &&
            fstatat(directory, name, &b, AT_SYMLINK_NOFOLLOW) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    private static func digest(_ file: FileHandle) -> Data? {
        do {
            var hash = SHA512()
            while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty { hash.update(data: block) }
            return Data(hash.finalize())
        } catch { return nil }
    }
}
