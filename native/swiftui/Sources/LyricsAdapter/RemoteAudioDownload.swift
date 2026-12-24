// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import os

enum RemoteAudioDownload {
    static func save(url: URL, headers: [String: String], to destination: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        try await save(RemoteAudioRequest(url: url, headers: headers), to: destination,
                       configuration: RemoteAudioRequest.configuration, progress: progress)
    }

    static func save(_ source: RemoteAudioRequest, to destination: URL, configuration: URLSessionConfiguration,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        guard destination.isFileURL, [nil, "", "localhost"].contains(destination.host),
              !destination.hasDirectoryPath, !destination.path.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        // Stage alongside the destination so the final, exclusive rename is atomic,
        // even when the user saves to a different volume or another writer races us.
        let temporary = destination.deletingLastPathComponent().appending(path: ".LyricsAdapter-\(UUID()).part")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            if !published {
                try? file.close()
                try? files.removeItem(at: temporary)
            }
        }

        progress(0)
        var last = 0.0
        try await transfer(source, configuration: configuration) { data, received, length in
            try file.write(contentsOf: data)
            guard let length, received < length else { return }
            let fraction = Double(received) / Double(length)
            if fraction - last >= 0.01 {
                last = fraction
                progress(fraction)
            }
        }
        try file.close()
        try Task.checkCancellation()
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw CocoaError(.fileWriteFileExists) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        published = true
        progress(1)
    }

    private static func transfer(_ source: RemoteAudioRequest, configuration: URLSessionConfiguration,
                                 consume: @escaping (Data, Int64, Int64?) throws -> Void) async throws {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let running = OSAllocatedUnfairLock<URLSessionDataTask?>(initialState: nil)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    do {
                        // Installing the delegate and starting the task are serialized
                        // with cancellation, including cancellation before first resume.
                        try running.withLock { current in
                            try Task.checkCancellation()
                            let task = try source.task(in: session, range: nil, consume: consume) { _, result in
                                continuation.resume(with: result.map { _ in () })
                            }
                            current = task
                            task.resume()
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: {
                running.withLock { $0?.cancel() }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
}
