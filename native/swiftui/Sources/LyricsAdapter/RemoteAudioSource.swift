// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Darwin
import UniformTypeIdentifiers

@MainActor final class RemoteAudioSource {
    let player: AVPlayer
    let metadata: AsyncStream<M4AMovie>
    private let loader: RemoteAudioLoader

    convenience init(url: URL, headers: [String: String]) throws {
        try self.init(RemoteAudioRequest(url: url, headers: headers), configuration: RemoteAudioRequest.configuration)
    }

    init(_ source: RemoteAudioRequest, configuration: URLSessionConfiguration) {
        let channel = AsyncStream<M4AMovie>.makeStream(bufferingPolicy: .bufferingNewest(1))
        metadata = channel.stream
        loader = RemoteAudioLoader(source: source, configuration: configuration, metadata: channel.continuation)
        let asset = AVURLAsset(url: loader.assetURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 5
        player = AVPlayer(playerItem: item)
    }

    func cancel() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        loader.cancel()
    }

    deinit { loader.cancel() }
}

/// A per-asset window, never a growing prefix of the file. Offsets are absolute;
/// this also handles servers that cap each 206 below the requested block size.
struct RemoteAudioCache {
    static let blockSize: Int64 = 256 * 1024
    static let capacity = 4
    private var blocks: [(offset: Int64, data: Data)] = []
    private(set) var metadata: RemoteAudioResponse?

    func range(at offset: Int64) throws -> Range<Int64> {
        let limit = metadata?.total ?? Int64.max
        guard offset >= 0, offset < limit else { throw RemoteAudioError.invalidRange }
        return offset..<(offset + min(Self.blockSize, limit - offset))
    }

    mutating func insert(_ data: Data, at offset: Int64, response: RemoteAudioResponse) throws {
        guard let total = response.total, offset >= 0, offset < total,
              !data.isEmpty, data.count <= Self.blockSize, Int64(data.count) == response.length,
              Int64(data.count) <= total - offset else { throw RemoteAudioError.invalidRange }
        if let metadata {
            guard metadata.total == total else { throw RemoteAudioError.invalidRange }
            if let old = metadata.etag, let new = response.etag, old != new { throw RemoteAudioError.invalidRange }
        } else {
            metadata = response
        }
        if blocks.count == Self.capacity { blocks.removeFirst() }
        blocks.append((offset, data))
    }

    func read(from offset: Int64, before end: Int64) -> Data? {
        guard offset < end else { return nil }
        for block in blocks.reversed() where offset >= block.offset {
            let index = offset - block.offset
            guard index < block.data.count else { continue }
            let count = min(end - offset, Int64(block.data.count) - index)
            return block.data.subdata(in: Int(index)..<Int(index + count))
        }
        return nil
    }
}

// A server may ignore the very first Range. Retain an M4A response only for
// the life of this asset. No signed URL or audio enters the library.
final class M4ASpool {
    private static let limit: Int64 = 512 * 1024 * 1024
    let file: FileHandle
    private(set) var size: Int64 = 0
    private var prefix = Data()

    init(length: Int64?) throws {
        if let length, length > Self.limit { throw RemoteAudioError.invalidResponse }
        guard let temporary = tmpfile() else { throw CocoaError(.fileWriteUnknown) }
        defer { fclose(temporary) }
        let fd = dup(fileno(temporary))
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func append(_ data: Data) throws {
        guard Int64(data.count) <= Self.limit - size else { throw RemoteAudioError.invalidResponse }
        if prefix.count < 8 {
            prefix.append(contentsOf: data.prefix(8 - prefix.count))
            if prefix.count == 8, !prefix.dropFirst(4).starts(with: "ftyp".utf8) {
                throw RemoteAudioError.invalidRange
            }
        }
        try file.write(contentsOf: data)
        size += Int64(data.count)
    }

    func read(at offset: Int64, before end: Int64) throws -> Data {
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: Int(min(RemoteAudioCache.blockSize, end - offset))),
              !data.isEmpty else { throw RemoteAudioError.incomplete }
        return data
    }
}

/// AVFoundation and URLSession share one serial queue. Only one playback
/// block is in flight, independent of the optional metadata request.
private final class RemoteAudioLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "LyricsAdapter.RemoteAudio", qos: .userInitiated)
    let assetURL: URL
    private let source: RemoteAudioRequest
    private let session: URLSession
    private var cache = RemoteAudioCache()
    private var spool: M4ASpool?
    private var mediaType: String?
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var active: (owner: AVAssetResourceLoadingRequest, task: URLSessionDataTask, block: Data)?
    private var stopped = false
    private var inspected = false
    private let metadata: AsyncStream<M4AMovie>.Continuation

    init(source: RemoteAudioRequest, configuration: URLSessionConfiguration,
         metadata: AsyncStream<M4AMovie>.Continuation) {
        self.metadata = metadata
        self.source = source
        // The player gets neither a signed URL nor the provider's HTTP headers.
        let opaque = URL(string: "lyricsadapter-audio://track/\(UUID().uuidString)")!
        let ext = source.url.pathExtension.lowercased()
        assetURL = UTType(filenameExtension: ext)?.conforms(to: .audio) == true ? opaque.appendingPathExtension(ext) : opaque
        let delegates = OperationQueue()
        delegates.maxConcurrentOperationCount = 1
        delegates.underlyingQueue = queue
        session = URLSession(configuration: configuration, delegate: nil, delegateQueue: delegates)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !stopped, request.request.url == assetURL else { return false }
        pending.append(request)
        pump()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === request }
        if active?.owner === request {
            active?.task.cancel()
            active = nil
            pump()
        }
    }

    func cancel() {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            active = nil
            metadata.finish()
            session.invalidateAndCancel()
            cache = RemoteAudioCache()
            spool = nil
            failPending(URLError(.cancelled))
        }
    }

    private func failPending(_ error: Error) {
        for request in pending where !request.isCancelled { request.finishLoading(with: error) }
        pending.removeAll()
    }

    private func pump() {
        guard !stopped else { return }
        var waiting: [AVAssetResourceLoadingRequest] = []
        var next: Int64?
        for request in pending where !request.isCancelled {
            do {
                if let offset = try supply(request) {
                    waiting.append(request)
                    if next == nil { next = offset }
                } else {
                    request.finishLoading()
                }
            } catch {
                request.finishLoading(with: error)
            }
        }
        pending = waiting
        guard active == nil, let next else { return }
        // Rotate waiters so a long sequential read cannot starve a tail probe.
        let owner = pending.removeFirst()
        pending.append(owner)
        do {
            let range = try cache.range(at: next)
            var whole: M4ASpool?
            let task = try source.task(in: session, range: range, onWholeFile: { [weak self] length in
                guard let self, self.cache.metadata == nil, !self.stopped else { throw RemoteAudioError.invalidRange }
                whole = try M4ASpool(length: length)
            }) { [weak self, weak owner] bytes, _, _ in
                // A seek may have dropped the old buffer before URLSession delivers
                // its last data callback. Never append that data to the new block.
                guard let self, let owner, self.active?.owner === owner else { throw CancellationError() }
                if let whole { try whole.append(bytes) }
                else { self.active?.block.append(bytes) }
            } completion: { [weak self] task, result in
                guard let self, let current = self.active, current.task === task else { return }
                self.active = nil
                guard !current.owner.isCancelled else { return self.pump() }
                do {
                    let response = try result.get()
                    if let whole {
                        guard whole.size >= 8 else { throw RemoteAudioError.incomplete }
                        self.spool = whole
                        self.mediaType = AVFileType.m4a.rawValue
                        self.pump()
                        if let movie = try? M4AProbe.local(whole.file) { self.metadata.yield(movie) }
                        self.metadata.finish()
                        return
                    }
                    try self.cache.insert(current.block, at: next, response: response)
                    if next == 0 { self.mediaType = self.contentType(response.mimeType, bytes: current.block) }
                    self.pump()
                    if next == 0, !self.inspected, let size = response.total {
                        self.inspected = true
                        if self.mediaType == AVFileType.m4a.rawValue || current.block.count < 8 {
                            self.inspect(M4AProbe(size: size), bytes: current.block, at: 0)
                        } else { self.metadata.finish() }
                    }
                } catch {
                    self.failPending(error)
                }
            }
            active = (owner, task, Data())
            task.resume()
        } catch {
            failPending(error)
        }
    }

    // Metadata transfers share the authenticated session and cancellation,
    // but never take ownership of the player's pending read or evict audio.
    private func inspect(_ state: M4AProbe, bytes: Data, at offset: Int64, remaining: Int = 32) {
        var probe = state
        switch probe.next(bytes, at: offset) {
        case .read(let range):
            readMovie(probe, range: range, remaining: remaining)
        case .movie(let movie):
            metadata.yield(movie)
            metadata.finish()
        case .stop: metadata.finish()
        }
    }

    private func readMovie(_ probe: M4AProbe, range: Range<Int64>, remaining: Int, prefix: Data = Data()) {
        guard !stopped, remaining > 0 else { metadata.finish(); return }
        var block = prefix
        let missing = (range.lowerBound + Int64(block.count))..<range.upperBound
        let task = try? source.task(in: session, range: missing) { data, _, _ in
            guard data.count <= range.count - block.count else { throw RemoteAudioError.invalidRange }
            block.append(data)
        } completion: { [weak self] _, result in
            guard let self, !self.stopped else { return }
            guard let response = try? result.get(), response.total == probe.size,
                  self.cache.metadata?.etag == nil || self.cache.metadata?.etag == response.etag,
                  block.count > prefix.count else { self.metadata.finish(); return }
            if block.count < range.count {
                self.readMovie(probe, range: range, remaining: remaining - 1, prefix: block)
            } else {
                self.inspect(probe, bytes: block, at: range.lowerBound, remaining: remaining - 1)
            }
        }
        guard let task else { metadata.finish(); return }
        task.priority = URLSessionTask.lowPriority
        task.resume()
    }

    /// Returns the first missing offset, or nil once the loader request is satisfied.
    private func supply(_ request: AVAssetResourceLoadingRequest) throws -> Int64? {
        guard let total = spool?.size ?? cache.metadata?.total else { return 0 }
        if let info = request.contentInformationRequest {
            info.contentLength = total
            info.isByteRangeAccessSupported = true
            info.contentType = mediaType
        }
        guard let data = request.dataRequest else { return nil }
        let start = data.requestedOffset
        guard start >= 0, data.requestsAllDataToEndOfResource || data.requestedLength >= 0 else {
            throw RemoteAudioError.invalidRange
        }
        guard start < total else { return nil }
        let end = data.requestsAllDataToEndOfResource ? total : start + min(Int64(data.requestedLength), total - start)
        var offset = max(start, data.currentOffset)
        while offset < end, !request.isCancelled {
            if let spool {
                let bytes = try spool.read(at: offset, before: end)
                data.respond(with: bytes)
                offset += Int64(bytes.count)
                continue
            }
            guard let bytes = cache.read(from: offset, before: end) else { return offset }
            data.respond(with: bytes)
            offset += Int64(bytes.count)
        }
        return nil
    }

    private func contentType(_ mime: String?, bytes: Data) -> String? {
        if bytes.dropFirst(4).starts(with: "ftyp".utf8) { return AVFileType.m4a.rawValue }
        switch mime {
        case "audio/mpeg", "audio/mp3": return AVFileType.mp3.rawValue
        case "audio/flac", "audio/x-flac": return UTType(filenameExtension: "flac")?.identifier
        case "audio/mp4", "audio/x-m4a": return AVFileType.m4a.rawValue
        default:
            if let mime, let type = UTType(mimeType: mime), type.conforms(to: .audio) { return type.identifier }
            if !assetURL.pathExtension.isEmpty { return UTType(filenameExtension: assetURL.pathExtension)?.identifier }
        }
        // Some CDN links have neither a filename nor a specific MIME type.
        // AVFoundation still needs a type hint to open a custom-scheme asset.
        if bytes.starts(with: "fLaC".utf8) { return UTType(filenameExtension: "flac")?.identifier }
        if bytes.starts(with: "ID3".utf8) { return AVFileType.mp3.rawValue }
        if bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).starts(with: "WAVE".utf8) {
            return AVFileType.wav.rawValue
        }
        if bytes.count >= 2, bytes[0] == 0xff, bytes[1] & 0xe0 == 0xe0 {
            return bytes[1] & 0x06 == 0 ? UTType(filenameExtension: "aac")?.identifier : AVFileType.mp3.rawValue
        }
        return nil
    }
}
