// SPDX-License-Identifier: GPL-3.0-only
// Stream headers and range semantics adapted from electron/protocols/streamProtocol.ts
// and electron/utils/httpRange.ts. Both playback and download use this transport.
import Foundation

enum RemoteAudioError: LocalizedError {
    case invalidRequest, invalidResponse, invalidRange, incomplete, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "音频地址或请求头无效。"
        case .invalidResponse: "服务器未返回有效的音频响应。"
        case .invalidRange: "服务器不支持所需的音频分段读取，或文件已改变。"
        case .incomplete: "收到的音频数据长度不正确。"
        case .http(let status): "音频请求失败（HTTP \(status)）。"
        }
    }
}

struct RemoteAudioRequest {
    let url: URL
    private let headers: [String: String]

    init(url: URL, headers: [String: String]) throws {
        guard Self.valid(url) else { throw RemoteAudioError.invalidRequest }
        let reserved = ["host", "connection", "content-length", "transfer-encoding", "proxy-authorization",
                        "range", "if-range", "accept-encoding", "upgrade", "te", "trailer"]
        var names = Set<String>()
        for (name, value) in headers {
            let key = name.lowercased()
            guard name.wholeMatch(of: #/[A-Za-z0-9!#$%&'*+.^_`|~-]+/#) != nil,
                  names.insert(key).inserted, !reserved.contains(key),
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw RemoteAudioError.invalidRequest
            }
        }
        self.url = url.absoluteURL
        self.headers = headers
    }

    private static func valid(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return (1...65535).contains(port(url))
    }

    private static func port(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        return config
    }

    // Rebuild rather than edit URLSession's proposed redirect: even custom headers
    // (including Referer or provider-specific tokens) are scoped to the original origin.
    func request(range: Range<Int64>?, redirect: URL? = nil) throws -> URLRequest {
        let target = redirect ?? url
        let sameScheme = target.scheme?.lowercased() == url.scheme?.lowercased()
        guard Self.valid(target), sameScheme || target.scheme?.lowercased() == "https" else {
            throw RemoteAudioError.invalidRequest
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if sameScheme, target.host?.lowercased() == url.host?.lowercased(), Self.port(target) == Self.port(url) {
            request.allHTTPHeaderFields = headers
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range {
            guard range.lowerBound >= 0, !range.isEmpty else { throw RemoteAudioError.invalidRange }
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        }
        return request
    }

    /// The session's serial delegate queue owns all callbacks. No completion-handler
    /// data task: a bad or unbounded body must never be accumulated by Foundation.
    func task(in session: URLSession, range: Range<Int64>?,
              consume: @escaping (Data, Int64, Int64?) throws -> Void,
              completion: @escaping (URLSessionTask, Result<RemoteAudioResponse, Error>) -> Void) throws -> URLSessionDataTask {
        try task(in: session, range: range, onWholeFile: nil, consume: consume, completion: completion)
    }

    func task(in session: URLSession, range: Range<Int64>?, onWholeFile: ((Int64?) throws -> Void)?,
              consume: @escaping (Data, Int64, Int64?) throws -> Void,
              completion: @escaping (URLSessionTask, Result<RemoteAudioResponse, Error>) -> Void) throws -> URLSessionDataTask {
        let task = session.dataTask(with: try request(range: range))
        task.delegate = RemoteAudioTransfer(source: self, range: range, onWholeFile: onWholeFile,
                                            consume: consume, completion: completion)
        return task
    }
}

struct RemoteAudioResponse {
    let length: Int64?
    let total: Int64?
    let mimeType: String?
    let etag: String?

    init(_ response: URLResponse, range: Range<Int64>?) throws {
        guard let http = response as? HTTPURLResponse else { throw RemoteAudioError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw RemoteAudioError.http(http.statusCode) }
        guard http.statusCode == (range == nil ? 200 : 206) else { throw RemoteAudioError.invalidRange }
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        let mime = http.mimeType?.lowercased()
        guard encoding == nil || encoding == "identity", mime?.hasPrefix("text/") != true,
              mime?.hasPrefix("multipart/") != true, mime?.hasSuffix("json") != true,
              mime?.hasSuffix("xml") != true else { throw RemoteAudioError.invalidResponse }
        mimeType = mime
        etag = http.value(forHTTPHeaderField: "ETag")
        var declared: Int64?
        if let field = http.value(forHTTPHeaderField: "Content-Length") {
            guard field.wholeMatch(of: #/[0-9]+/#) != nil, let size = Int64(field), size > 0 else {
                throw RemoteAudioError.invalidResponse
            }
            declared = size
        }
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        if let range {
            // AVFoundation needs a concrete resource length. A shorter server-limited
            // range is fine: the next read starts at the first missing byte.
            guard let match = contentRange?.lowercased().wholeMatch(of: #/bytes +([0-9]+)-([0-9]+)/([0-9]+)/#),
                  let start = Int64(match.1), let end = Int64(match.2), let size = Int64(match.3),
                  start == range.lowerBound, end >= start, end < range.upperBound, end < size,
                  declared == nil || declared == end - start + 1 else { throw RemoteAudioError.invalidRange }
            length = end - start + 1
            total = size
        } else {
            guard contentRange == nil else { throw RemoteAudioError.invalidResponse }
            length = declared
            total = declared
        }
    }
}

private final class RemoteAudioTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: RemoteAudioRequest
    private let range: Range<Int64>?
    private let onWholeFile: ((Int64?) throws -> Void)?
    private let consume: (Data, Int64, Int64?) throws -> Void
    private let completion: (URLSessionTask, Result<RemoteAudioResponse, Error>) -> Void
    private var metadata: RemoteAudioResponse?
    private var received: Int64 = 0
    private var failure: Error?

    init(source: RemoteAudioRequest, range: Range<Int64>?, onWholeFile: ((Int64?) throws -> Void)?,
         consume: @escaping (Data, Int64, Int64?) throws -> Void,
         completion: @escaping (URLSessionTask, Result<RemoteAudioResponse, Error>) -> Void) {
        self.source = source
        self.range = range
        self.onWholeFile = onWholeFile
        self.consume = consume
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url,
              response.url?.scheme?.lowercased() != "https" || target.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        completionHandler(try? source.request(range: range, redirect: target))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard metadata == nil else { throw RemoteAudioError.invalidResponse }
            // Only the first playback request may opt in. A seek or metadata
            // request must never switch to an unbounded full-file response.
            if let onWholeFile, range?.lowerBound == 0, (response as? HTTPURLResponse)?.statusCode == 200 {
                let whole = try RemoteAudioResponse(response, range: nil)
                try onWholeFile(whole.length)
                metadata = whole
            } else {
                metadata = try RemoteAudioResponse(response, range: range)
            }
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard let metadata, Int64(data.count) <= (metadata.length ?? .max) - received else {
                throw RemoteAudioError.incomplete
            }
            received += Int64(data.count)
            try consume(data, received, metadata.length)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error {
            completion(task, .failure(error))
        } else if let metadata, received > 0, metadata.length == nil || metadata.length == received {
            completion(task, .success(metadata))
        } else {
            completion(task, .failure(RemoteAudioError.incomplete))
        }
    }
}
