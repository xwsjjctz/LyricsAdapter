// SPDX-License-Identifier: GPL-3.0-only
// Read-only counterpart to electron/{services/webdavCredentials,ipc/core/webdavCore}.ts.
import Foundation

enum WebDAVError: LocalizedError, Equatable {
    case address, insecure, credentials, redirect, invalidListing, limit, network, timeout, keychain, notSaved
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .address: "请填写完整的 WebDAV 目录地址，不要包含账号、查询参数或片段。"
        case .insecure: "只有本机可使用 HTTP，请改用 HTTPS。"
        case .credentials: "请填写用户名和密码，用户名不能包含冒号。"
        case .redirect: "WebDAV 不跟随重定向，请直接填写最终目录地址。"
        case .invalidListing: "未收到有效的 WebDAV 目录列表。"
        case .limit: "目录或响应过大，请选择较小的音乐目录。"
        case .network: "连接失败，请检查网络、服务器地址和证书。"
        case .timeout: "连接超时，请稍后重试。"
        case .keychain: "无法访问本机钥匙串。"
        case .notSaved: "尚未保存 WebDAV 连接。"
        case .http(401), .http(403): "认证失败或没有读取权限，请检查账号和密码。"
        case .http(404): "找不到 WebDAV 目录。"
        case .http(let status): "WebDAV 请求失败（HTTP \(status)）。"
        }
    }
}

// Not Codable: only the caller issuing an audio request to this exact URL should
// use headers. The audio transport must not forward them through redirects.
struct WebDAVSong: Identifiable, Sendable, CustomReflectable {
    let url: URL
    let title: String
    var id: String { "webdav-" + url.absoluteString }
    var headers: [String: String] { ["Authorization": authorization] }
    private let authorization: String

    static func imported(path: String, account: WebDAVAccount) -> Self? {
        guard path.utf8.count <= 8192, !path.hasPrefix("//"), !path.contains("://"),
              !path.contains("?"), !path.contains("#") else { return nil }
        let parts = path.split(separator: "/")
        guard !parts.isEmpty, parts.count <= 128 else { return nil }
        var url = account.root
        for (index, part) in parts.enumerated() {
            guard let child = WebDAVAddress.child(String(part), in: url, collection: index < parts.count - 1)
            else { return nil }
            url = child
        }
        guard Importer.formats.contains(url.pathExtension.lowercased()) else { return nil }
        return Self(url: url, authorization: account.authorization)
    }

    fileprivate init(url: URL, authorization: String) {
        self.url = url
        self.title = url.deletingPathExtension().lastPathComponent
        self.authorization = authorization
    }

    var customMirror: Mirror { Mirror(self, children: ["id": id, "title": title]) }
}

private final class WebDAVPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let tls = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(tls ? .performDefaultHandling : .rejectProtectionSpace, nil)
    }
}

struct WebDAVClient: Sendable {
    var protocolClass: URLProtocol.Type?
    var maxBytes = 8 * 1024 * 1024
    var maxSongs = 20_000
    var maxFolders = 4096

    func scan(_ account: WebDAVAccount) async throws -> [WebDAVSong] {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        if let protocolClass { config.protocolClasses = [protocolClass] }
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config, delegate: WebDAVPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let auth = account.authorization
        var pending = [account.root], folders: Set<URL> = [account.root], files = Set<URL>()
        var songs: [WebDAVSong] = []
        var remaining = 64 * 1024 * 1024
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            // Only the validated root and its canonical direct children reach this point.
            var request = URLRequest(url: directory)
            request.httpMethod = "PROPFIND"
            request.setValue("1", forHTTPHeaderField: "Depth")
            request.setValue(auth, forHTTPHeaderField: "Authorization")
            request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
            let data = try await fetch(request, session: session, limit: min(maxBytes, remaining))
            remaining -= data.count

            var subfolders: [URL] = [], tracks: [URL] = []
            for item in try WebDAVListing.parse(data) {
                try Task.checkCancellation()
                guard let url = WebDAVAddress.child(item.href, in: directory, collection: item.collection) else { continue }
                if item.collection {
                    guard folders.insert(url).inserted else { continue }
                    guard folders.count <= maxFolders else { throw WebDAVError.limit }
                    subfolders.append(url)
                } else if Importer.formats.contains(url.pathExtension.lowercased()), files.insert(url).inserted {
                    guard files.count <= maxSongs else { throw WebDAVError.limit }
                    tracks.append(url)
                }
            }
            func naturally(_ a: URL, _ b: URL) -> Bool {
                a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
            songs += tracks.sorted(by: naturally).map { WebDAVSong(url: $0, authorization: auth) }
            pending.append(contentsOf: subfolders.sorted(by: naturally).reversed())
        }
        try Task.checkCancellation()
        return songs
    }

    private func fetch(_ request: URLRequest, session: URLSession, limit: Int) async throws -> Data {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let task = bytes.task
            defer { task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw WebDAVError.invalidListing }
            guard response.url == request.url, !(300..<400).contains(http.statusCode) else { throw WebDAVError.redirect }
            guard [200, 207].contains(http.statusCode) else { throw WebDAVError.http(http.statusCode) }
            guard response.expectedContentLength <= limit else { throw WebDAVError.limit }
            return try await withTaskCancellationHandler {
                var data = Data()
                for try await byte in bytes {
                    guard data.count < limit else { throw WebDAVError.limit }
                    data.append(byte)
                }
                try Task.checkCancellation()
                return data
            } onCancel: { task.cancel() }
        } catch {
            try Task.checkCancellation()
            if let error = error as? WebDAVError { throw error }
            if (error as? URLError)?.code == .timedOut { throw WebDAVError.timeout }
            throw WebDAVError.network // Never surface a URLRequest, server text or credential.
        }
    }
}
