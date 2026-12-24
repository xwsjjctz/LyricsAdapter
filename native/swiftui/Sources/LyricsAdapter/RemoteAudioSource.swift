// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import UniformTypeIdentifiers

@MainActor final class RemoteAudioSource {
    let player: AVPlayer
    private let loader: RemoteAudioLoader

    convenience init(url: URL, headers: [String: String]) throws {
        try self.init(RemoteAudioRequest(url: url, headers: headers), configuration: RemoteAudioRequest.configuration)
    }

    init(_ source: RemoteAudioRequest, configuration: URLSessionConfiguration) {
        loader = RemoteAudioLoader(source: source, configuration: configuration)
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

/// AVFoundation and URLSession share one serial queue. Only one block is in
/// flight, including when AVFoundation asks for the entire remaining resource.
private final class RemoteAudioLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "LyricsAdapter.RemoteAudio", qos: .userInitiated)
    let assetURL: URL
    private let source: RemoteAudioRequest
    private let session: URLSession
    private var cache = RemoteAudioCache()
    private var mediaType: String?
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var active: (owner: AVAssetResourceLoadingRequest, task: URLSessionDataTask, block: Data)?
    private var stopped = false

    init(source: RemoteAudioRequest, configuration: URLSessionConfiguration) {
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
            session.invalidateAndCancel()
            cache = RemoteAudioCache()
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
            let task = try source.task(in: session, range: range) { [weak self, weak owner] bytes, _, _ in
                // A seek may have dropped the old buffer before URLSession delivers
                // its last data callback. Never append that data to the new block.
                guard let self, let owner, self.active?.owner === owner else { throw CancellationError() }
                self.active?.block.append(bytes)
            } completion: { [weak self] task, result in
                guard let self, let current = self.active, current.task === task else { return }
                self.active = nil
                guard !current.owner.isCancelled else { return self.pump() }
                do {
                    let response = try result.get()
                    try self.cache.insert(current.block, at: next, response: response)
                    if next == 0 { self.mediaType = self.contentType(response.mimeType, bytes: current.block) }
                    self.pump()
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

    /// Returns the first missing offset, or nil once the loader request is satisfied.
    private func supply(_ request: AVAssetResourceLoadingRequest) throws -> Int64? {
        guard let total = cache.metadata?.total else { return 0 }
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
            guard let bytes = cache.read(from: offset, before: end) else { return offset }
            data.respond(with: bytes)
            offset += Int64(bytes.count)
        }
        return nil
    }

    private func contentType(_ mime: String?, bytes: Data) -> String? {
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
        if bytes.dropFirst(4).starts(with: "ftyp".utf8) { return AVFileType.m4a.rawValue }
        if bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).starts(with: "WAVE".utf8) {
            return AVFileType.wav.rawValue
        }
        if bytes.count >= 2, bytes[0] == 0xff, bytes[1] & 0xe0 == 0xe0 {
            return bytes[1] & 0x06 == 0 ? UTType(filenameExtension: "aac")?.identifier : AVFileType.mp3.rawValue
        }
        return nil
    }
}
