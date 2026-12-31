// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// One request per process; no module cache or plugin timers outlive a call.
/// Node permissions reduce exposure, but do not make untrusted JavaScript safe.
final class PluginProcess: @unchecked Sendable {
    static var node: URL? {
        // Do not search the current directory, start a shell or run an installer.
        ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let exited = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopped: Error?

    init(node: URL) throws {
        process.executableURL = node
        process.arguments = ["--permission", "--max-old-space-size=192", "--input-type=commonjs", "-e", Self.bridge]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        // No inherited secrets, NODE_PATH, NODE_OPTIONS or user configuration.
        process.environment = ["HOME": "/var/empty", "PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw PluginError.failed }
        do { try process.run() } catch { throw PluginError.noNode }
    }

    func stop(_ reason: Error = CancellationError()) {
        lock.withLock {
            guard stopped == nil else { return }
            stopped = reason
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func response(to request: Data, timeout: TimeInterval) async throws -> Data {
        try await withTaskCancellationHandler {
            let timer = DispatchWorkItem { [weak self] in self?.stop(PluginError.timeout) }
            let deadline = DispatchTime.now() + timeout
            DispatchQueue.global().asyncAfter(deadline: deadline, execute: timer)
            defer { timer.cancel() }
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try self.exchange(request, deadline: deadline) })
                }
            }
        } onCancel: { self.stop() }
    }

    private func exchange(_ request: Data, deadline: DispatchTime) throws -> Data {
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        let limit = 1024 * 1024
        var data = Data()
        do {
            // The bridge reads all of stdin before loading the module or producing output.
            try writer.write(contentsOf: request)
            try writer.close()
            while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { throw PluginError.invalidResult }
                data.append(chunk)
            }
        } catch {
            try? writer.close()
            // Never accept a truncated reply, even if Node exited before the final read.
            stop(error as? PluginError ?? PluginError.failed)
        }
        try? reader.close()
        // waitUntilExit pumps a thread-local run loop that can miss an immediate exit on GCD.
        if exited.wait(timeout: deadline + 1) == .timedOut { stop(PluginError.timeout) }
        if let reason = lock.withLock({ stopped }) { throw reason }
        guard process.terminationReason == .exit else { throw PluginError.failed }
        switch process.terminationStatus {
        case 0: return data
        case 9: throw PluginError.noNode // Node rejected --permission
        case 40: throw PluginError.incompatible
        case 41: throw PluginError.login
        case 42: throw PluginError.invalidResult
        default: throw PluginError.failed
        }
    }

    // Equivalent to the legacy createPlugin / validateMusicSource path in pluginHandle.ts and
    // pluginRuntime.ts. Only the operations below may cross this bridge. No path is reopened.
    private static let bridge = #"""
    const Module = require('node:module');
    const noop = () => {};
    const logger = { debug: noop, info: noop, log: noop, warn: noop, error: noop };
    Object.assign(console, logger);
    async function run() {
      if (!process.permission) process.exit(9);
      const chunks = [];
      for await (const chunk of process.stdin) chunks.push(chunk);
      const input = Buffer.concat(chunks);
      const line = input.indexOf(10);
      const { id, main, method, args } = JSON.parse(input.toString('utf8', 0, line));
      const filename = '/plugins/' + id + '/' + main;
      const entry = new Module(filename);
      entry.filename = filename;
      entry._compile(input.toString('utf8', line + 1), filename);
      if (typeof entry.exports?.createPlugin !== 'function') process.exit(40);
      const unsupported = () => { throw new Error('Unsupported host operation'); };
      const plugin = entry.exports.createPlugin({
        logger, readSecret: () => '', writeSecrets: unsupported,
        readSetting: () => undefined, writeSetting: unsupported
      });
      const provider = plugin?.provider;
      if (provider?.id !== id ||
          !['invoke', 'validateCookie', 'streamHeaders'].every(k => typeof plugin[k] === 'function') ||
          !['searchMusic', 'getRecommendedSongs', 'getMusicUrl', 'getLyrics', 'getPlaylists',
            'getPlaylistSongs', 'requiresCookie'].every(k => typeof provider[k] === 'function')) process.exit(40);
      if (provider.requiresCookie() !== false) process.exit(41);
      let result;
      if (method === 'search') {
        const songs = await provider.searchMusic(...args);
        if (!Array.isArray(songs)) process.exit(42);
        result = songs.slice(0, args[1]).map(song =>
          song && typeof provider.getCoverUrl === 'function'
            ? { ...song, coverUrlFullSize: provider.getCoverUrl(song) } : song);
      } else if (method === 'stream') {
        const stream = await provider.getMusicUrl(...args);
        if (stream == null) process.exit(1);
        result = { ...stream, headers: plugin.streamHeaders('') };
      } else if (method === 'lyrics') {
        result = await provider.getLyrics(...args);
        if (result === undefined) process.exit(42);
      } else process.exit(40);
      const json = JSON.stringify(result);
      if (Buffer.byteLength(json) > 1024 * 1024) process.exit(42);
      process.stdout.write(json, () => process.exit(0));
    }
    run().catch(() => process.exit(1));
    """#
}
