// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import LyricsAdapter

// Intercept every request, including any accidental escape from the configured root.
final class WebDAVFixture: URLProtocol {
    static let waiting = XCTestExpectation(description: "received headers, still streaming body")
    private static let good = "<status>HTTP/1.1 200 OK</status>"

    static func entry(_ href: String, folder: Bool = false) -> String {
        """
        <response><href>\(href)</href><propstat><prop>
        <resourcetype>\(folder ? "<collection/>" : "")</resourcetype>
        </prop>\(good)</propstat></response>
        """
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "dav.invalid", url.scheme == "https",
              request.httpMethod == "PROPFIND", request.value(forHTTPHeaderField: "Depth") == "1",
              request.value(forHTTPHeaderField: "Authorization") == "Basic cmVhZGVyOnA6dw==",
              request.value(forHTTPHeaderField: "Cookie") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var code = 207, headers = ["Content-Type": "application/xml"]
        var body = ""
        switch url.path(percentEncoded: true) {
        case "/dav/":
            body = """
            <?xml version="1.0" encoding="UTF-8"?>
            <x:multistatus xmlns:x="DAV:" xmlns="DAV:" xmlns:z="urn:ignored">
            \(Self.entry("/dav", folder: true))
            \(Self.entry("./sub/", folder: true))
            \(Self.entry("https://DAV.invalid:443/dav/%73ub", folder: true))
            \(Self.entry(".hidden/", folder: true))
            \(Self.entry("%2etrash.mp3"))
            \(Self.entry("https://other.invalid/dav/outsider.mp3"))
            \(Self.entry("//other.invalid/dav/leak/", folder: true))
            \(Self.entry("/dav/10%20Ten.MP3"))
            \(Self.entry("10 Ten.MP3"))
            \(Self.entry("2%20Two.flac"))
            \(Self.entry("11%20Eleven.M4A"))
            \(Self.entry("ignore.txt"))
            <x:response><x:href>denied.mp3</x:href><x:propstat>
            <x:status>HTTP/1.1 403 Forbidden</x:status></x:propstat></x:response>
            <z:response><href>wrong.mp3</href><propstat>\(Self.good)</propstat></z:response>
            </x:multistatus>
            """
        case "/dav/sub/":
            body = """
            <d:multistatus xmlns:d="DAV:" xmlns:r="DAV:">
            <r:response><r:href>/dav/sub/</r:href>
            <d:propstat><d:status>HTTP/1.1 200 OK</d:status><d:prop><d:resourcetype>
            <d:collection/></d:resourcetype></d:prop></d:propstat></r:response>
            <d:response><d:href>一%20&amp;%20二%20%231%3F%2520.FLAC</d:href>
            <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
            <r:status>HTTP/1.1 404 Not Found</r:status></d:propstat>
            <r:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/2 200</d:status></r:propstat>
            </d:response></d:multistatus>
            """
        case "/empty/": body = "<multistatus>\(Self.entry("/empty/", folder: true))</multistatus>"
        case "/partial/":
            body = "<multistatus>\(Self.entry("one.mp3"))\(Self.entry("blocked/", folder: true))</multistatus>"
        case "/partial/blocked/": code = 403
        case "/denied/": code = 401
        case "/redirect/": code = 302; headers["Location"] = "https://other.invalid/"
        case "/large/": headers["Content-Length"] = "999999999"
        case "/chunked/": body = String(repeating: "x", count: 65)
        case "/timeout/":
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        case "/wait/": break
        default: code = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
        if code == 302, let location = headers["Location"], let next = URL(string: location) {
            // The delegate declines the redirect, so the original 302 must still finish.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path(percentEncoded: true) == "/wait/" { Self.waiting.fulfill(); return }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class WebDAVClientTests: XCTestCase {
    private func account(_ path: String) throws -> WebDAVAccount {
        try WebDAVAccount(server: "https://DAV.invalid:443/" + path, username: "reader", password: "p:w")
    }

    func testDepthOneScanAndRedaction() async throws {
        let login = try account("dav")
        let client = WebDAVClient(protocolClass: WebDAVFixture.self)
        let songs = try await client.scan(login)
        XCTAssertEqual(songs.map(\.title), ["2 Two", "10 Ten", "11 Eleven", "一 & 二 #1?%20"])
        XCTAssertEqual(songs.last?.url.absoluteString, "https://dav.invalid/dav/sub/%E4%B8%80%20%26%20%E4%BA%8C%20%231%3F%2520.FLAC")
        XCTAssertEqual(Set(songs.map(\.id)).count, 4)
        XCTAssertTrue(songs.allSatisfy { $0.headers == ["Authorization": login.authorization] })
        let debug = String(reflecting: (songs, login))
        for secret in ["reader", "p:w", "cmVhZGVyOnA6dw=="] { XCTAssertFalse(debug.contains(secret)) }
        let empty = try await client.scan(account("empty"))
        XCTAssertTrue(empty.isEmpty)
    }

    func testOriginPathAndCredentialBoundaries() throws {
        let root = try WebDAVAddress.root(" https://DAV.invalid:443/音乐%20库// ")
        XCTAssertEqual(root.absoluteString, "https://dav.invalid/%E9%9F%B3%E4%B9%90%20%E5%BA%93/")
        for href in ["https://dav.invalid/音乐%20库/a.mp3", "./%61.mp3", "/音乐 库/a.mp3"] {
            XCTAssertEqual(WebDAVAddress.child(href, in: root, collection: false)?.absoluteString,
                           root.absoluteString + "a.mp3")
        }
        for href in ["//evil.invalid/abc", "https://dav.invalid:8443/音乐 库/a", "http://dav.invalid/音乐 库/a",
                     "https://me@dav.invalid/音乐 库/a", "/音乐 库2/a", "./", "/音乐 库", "..", "../other",
                     "%2e%2e", "a/b.mp3", "bad%2Fescape", "%2F%CC%81", "%5c", "%00", "a%ZZ", "a?key=x", "a#b", ".hidden"] {
            XCTAssertNil(WebDAVAddress.child(href, in: root, collection: true), href)
        }
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            XCTAssertNoThrow(try WebDAVAddress.root("http://\(host):8080/music"))
        }
        for url in ["http://192.168.1.2", "http://localhost.invalid/", "http://[::2]", "ftp://dav.invalid/",
                    "https://user:pass@dav.invalid", "https://dav.invalid/?key=secret", "https://dav.invalid/#fragment",
                    "https://dav.invalid/a/../b", "https://dav.invalid:65536", "dav.invalid"] {
            XCTAssertThrowsError(try WebDAVAddress.root(url), url)
        }
        XCTAssertThrowsError(try WebDAVAccount(server: root.absoluteString, username: "a:b", password: "x"))
        XCTAssertThrowsError(try WebDAVAccount(server: root.absoluteString, username: "a", password: ""))
        XCTAssertThrowsError(try WebDAVAccount(server: root.absoluteString, username: "a", password: "bad\r\n"))
    }

    func testMalformedOrDangerousXML() {
        let xml = "<multistatus>\(WebDAVFixture.entry("a.mp3"))</multistatus>"
        let nested = String(repeating: "<node>", count: 33) + String(repeating: "</node>", count: 33)
        for bad in ["", "<html/>", "<multistatus/>", xml + "<", "<!DOCTYPE multistatus>\(xml)",
                    "<!DOCTYPE multistatus [<!ENTITY e 'x'>]>\(xml)",
                    "<?xml version='1.0' encoding='UTF-7'?>\(xml)",
                    xml.replacingOccurrences(of: "</multistatus>", with: nested + "</multistatus>")] {
            XCTAssertThrowsError(try WebDAVListing.parse(Data(bad.utf8)))
        }
        XCTAssertThrowsError(try WebDAVListing.parse(xml.data(using: .utf16)!))
    }

    func testStatusAndLimitsFailTheWholeScan() async throws {
        let client = WebDAVClient(protocolClass: WebDAVFixture.self)
        let small = WebDAVClient(protocolClass: WebDAVFixture.self, maxBytes: 64)
        let checks: [(WebDAVClient, String, WebDAVError)] = [
            (client, "denied", .http(401)), (client, "partial", .http(403)), (client, "redirect", .redirect),
            (client, "timeout", .timeout), (small, "large", .limit), (small, "chunked", .limit),
            (WebDAVClient(protocolClass: WebDAVFixture.self, maxSongs: 2), "dav", .limit),
            (WebDAVClient(protocolClass: WebDAVFixture.self, maxFolders: 1), "dav", .limit)
        ]
        for (client, path, expected) in checks {
            do { _ = try await client.scan(account(path)); XCTFail("Unexpected success: \(path)") }
            catch { XCTAssertEqual(error as? WebDAVError, expected, path) }
        }
    }
}
