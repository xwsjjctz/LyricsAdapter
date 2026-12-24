// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Share only in-flight transfers. Artwork owns the decoded thumbnail cache.
actor OnlineArtwork {
    static let shared = OnlineArtwork()

    private struct Request {
        var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
        var task: URLSessionDataTask?
    }

    private let session: URLSession
    private var requests: [URL: Request] = [:]
    private var queue: [URL] = []
    private var running: [Int: URL] = [:]

    init(protocolClass: URLProtocol.Type? = nil) {
        let config = URLSessionConfiguration.ephemeral
        if let protocolClass { config.protocolClasses = [protocolClass] }
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = ["Accept": "image/jpeg,image/png,image/webp"]
        let delegate = ArtworkTransfer()
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        delegate.owner = self
    }

    deinit { session.invalidateAndCancel() }

    func data(for url: URL) async throws -> Data {
        try Task.checkCancellation()
        guard ArtworkTransfer.allowed(url) else { throw URLError(.badURL) }
        let id = UUID()
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                if requests[url] == nil { queue.append(url) }
                requests[url, default: Request()].waiters[id] = waiter
                startNext()
            }
        } onCancel: {
            Task { await self.cancel(id, for: url) }
        }
        try Task.checkCancellation()
        return data
    }

    private func startNext() {
        while running.count < 4, !queue.isEmpty {
            let url = queue.removeFirst()
            let task = session.dataTask(with: url)
            requests[url]?.task = task
            running[task.taskIdentifier] = url
            task.resume()
        }
    }

    private func cancel(_ id: UUID, for url: URL) {
        guard let waiter = requests[url]?.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        guard requests[url]?.waiters.isEmpty == true else { return }
        if let task = requests.removeValue(forKey: url)?.task {
            task.cancel()
        } else {
            queue.removeAll { $0 == url }
        }
    }

    fileprivate func finish(_ id: Int, with result: Result<Data, Error>) {
        guard let url = running.removeValue(forKey: id) else { return }
        // A fresh request for the same URL may already have replaced a cancelled one.
        if requests[url]?.task?.taskIdentifier == id, let request = requests.removeValue(forKey: url) {
            for waiter in request.waiters.values { waiter.resume(with: result) }
        }
        startNext()
    }
}

// URLSession's default delegate queue is serial. Bound the body as chunks arrive,
// including responses without Content-Length and transparently decompressed data.
private final class ArtworkTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var owner: OnlineArtwork?
    private var bodies: [Int: Data] = [:]
    private let limit = 8 * 1024 * 1024

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil,
              let host = url.host(percentEncoded: true)?.lowercased(), host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let suffix = labels.last, suffix.count >= 2, suffix.allSatisfy(\.isLetter),
              !["localhost", "local", "localdomain", "internal", "lan", "home", "arpa", "onion",
                "corp", "invalid", "example", "test"].contains(suffix)
        else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.allowed(url) else {
            task.cancel()
            return completionHandler(nil)
        }
        completionHandler(URLRequest(url: url))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, Self.allowed(http.url),
              http.value(forHTTPHeaderField: "Content-Range") == nil,
              http.expectedContentLength <= limit else { return completionHandler(.cancel) }
        bodies[dataTask.taskIdentifier] = Data()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        guard let count = bodies[id]?.count, data.count <= limit - count else {
            bodies[id] = nil
            return dataTask.cancel()
        }
        bodies[id]?.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let body = bodies.removeValue(forKey: id)
        let result = Result {
            if let error { throw error }
            guard let body, let http = task.response as? HTTPURLResponse,
                  http.expectedContentLength < 0 || http.expectedContentLength == body.count ||
                    http.value(forHTTPHeaderField: "Content-Encoding") != nil,
                  Self.isImage(body) else { throw URLError(.cannotDecodeContentData) }
            return body
        }
        Task { await owner?.finish(id, with: result) }
    }

    private static func isImage(_ data: Data) -> Bool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard data.count >= 12, let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?,
              completeContainer(data, type: type),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return false }
        return width <= 16_777_216 / height
    }

    // ImageIO can report a complete source even when the end of the file is missing.
    private static func completeContainer(_ data: Data, type: String) -> Bool {
        switch type {
        case UTType.jpeg.identifier:
            return data.suffix(2).elementsEqual([0xff, 0xd9]) // EOI
        case UTType.png.identifier:
            return data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) // IEND
        case UTType.webP.identifier:
            let riffSize = data.dropFirst(4).prefix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
            return riffSize == data.count - 8
        default:
            return false
        }
    }
}
