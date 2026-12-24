// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import LyricsAdapter

final class OnlineArtworkTests: XCTestCase {
    private let loader = OnlineArtwork(protocolClass: CoverFixture.self)
    private let base = URL(string: "https://artwork.example.com/")!

    override func setUp() { CoverFixture.reset() }

    private func reject(_ url: URL) async {
        do {
            _ = try await loader.data(for: url)
            XCTFail("Unexpected artwork from \(url)")
        } catch {
            XCTAssertNotEqual((error as? URLError)?.code, .timedOut, url.absoluteString)
        }
    }

    func testAnonymousAndNotCached() async throws {
        for _ in 0..<2 {
            let data = try await loader.data(for: base)
            XCTAssertEqual(data, CoverFixture.png)
        }
        XCTAssertEqual(CoverFixture.requests.count, 2)
        for request in CoverFixture.requests {
            for field in ["Cookie", "Authorization", "Proxy-Authorization"] {
                XCTAssertNil(request.value(forHTTPHeaderField: field))
            }
        }
    }

    func testRejectsNonPublicAddressesBeforeLoadingAndRechecksRedirects() async {
        for address in ["http://artwork.example.com/", "https://name:pass@artwork.example.com/",
                        "https://%ff@artwork.example.com/", "https://localhost/", "https://a.localhost/",
                        "https://router.local/", "https://10.0.0.1/", "https://127.0.0.1./",
                        "https://printer/", "https://[::1]/", "https://[fc00::1]/", "https://127.1/",
                        "https://192.168.0.1/", "https://169.254.169.254/", "https://0x7f.0x1/"] {
            await reject(URL(string: address)!)
        }
        XCTAssertTrue(CoverFixture.requests.isEmpty)
        for path in ["downgrade", "private"] { await reject(base.appendingPathComponent(path)) }
        XCTAssertEqual(CoverFixture.requests.compactMap { $0.url?.path }, ["/downgrade", "/private"])
    }

    func testWebPIdentifiedFromBytesNotContentType() async throws {
        let data = try await loader.data(for: base.appendingPathComponent("webp"))
        XCTAssertEqual(data, CoverFixture.webp)
    }

    func testRejectsPartialOversizedOrInvalidImages() async {
        for path in ["partial", "range", "declared", "streamed", "short", "text", "truncated", "badWebp", "pixels"] {
            await reject(base.appendingPathComponent(path))
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Fixture did not reach expected state")
    }

    func testSharedTransferSurvivesOneCancellation() async throws {
        let url = base.appendingPathComponent("hold")
        let first = Task { try await loader.data(for: url) }
        let second = Task { try await loader.data(for: url) }
        try await waitUntil { CoverFixture.requests.count == 1 }
        first.cancel()
        do { _ = try await first.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        CoverFixture.release()
        let data = try await second.value
        XCTAssertEqual(data, CoverFixture.png)
        XCTAssertEqual(CoverFixture.requests.count, 1)
    }

    func testGlobalLimitAndCancellationOfRunningAndQueuedRequests() async throws {
        func load(_ n: Int) -> Task<Data, Error> {
            Task { try await loader.data(for: URL(string: "https://cdn\(n).example.com/hold")!) }
        }
        let tasks = (1...4).map(load)
        try await waitUntil { CoverFixture.requests.count == 4 }
        let queued = load(5)
        let next = load(6)
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(CoverFixture.requests.count, 4)
        queued.cancel()
        do { _ = try await queued.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        tasks[0].cancel()
        do { _ = try await tasks[0].value; XCTFail("Expected cancellation") } catch is CancellationError {}
        try await waitUntil { CoverFixture.requests.count == 5 && CoverFixture.heldCount == 4 }
        XCTAssertEqual(CoverFixture.requests.last?.url?.host, "cdn6.example.com")
        CoverFixture.release()
        for task in tasks.dropFirst() + [next] {
            let data = try await task.value
            XCTAssertEqual(data, CoverFixture.png)
        }
    }
}

/// Every scheme and host is intercepted, including any unexpected redirect.
private final class CoverFixture: URLProtocol {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVR42mNgAAAAAgAB5Sfe/AAAAABJRU5ErkJggg==")!
    static let webp = Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==")!
    // A valid 8192 x 2049 all-black 1-bit PNG, just over the pixel budget.
    static let large = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAIAAAAAgBAQAAAABt31OqAAAICklEQVR42u3BMQEAAADCoPVPbQsvo"
        + String(repeating: "A", count: 2713) + "BOBg3hAAEZusn9AAAAAElFTkSuQmCC")!
    private static let lock = NSLock()
    private static var log: [URLRequest] = []
    private static var held: [CoverFixture] = []
    private static var blocking = true
    static var requests: [URLRequest] { lock.withLock { log } }
    static var heldCount: Int { lock.withLock { held.count } }

    static func reset() {
        lock.withLock { log = []; blocking = true }
    }

    static func release() {
        let pending = lock.withLock {
            blocking = false
            defer { held.removeAll() }
            return held
        }
        pending.forEach { $0.reply() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let paused = Self.lock.withLock {
            Self.log.append(request)
            guard request.url?.path == "/hold", Self.blocking else { return false }
            Self.held.append(self)
            return true
        }
        if !paused { reply() }
    }

    override func stopLoading() {
        Self.lock.withLock { Self.held.removeAll { $0 === self } }
    }

    private func reply() {
        let url = request.url!
        var headers = ["Content-Type": "image/png", "Set-Cookie": "fixture=1; Path=/"]
        var data = Self.png
        switch url.path {
        case "/downgrade", "/private":
            let target = URL(string: url.path == "/private" ? "https://router.local/" : "http://artwork.example.com/")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        case "/declared": headers["Content-Length"] = "8388609"
        case "/range": headers["Content-Range"] = "bytes 0-66/1000"
        case "/text": data = Data("<html>".utf8)
        case "/short": headers["Content-Length"] = "1000"
        case "/truncated": data = data.dropLast(12)
        case "/webp": data = Self.webp
        case "/badWebp": data = Self.webp.dropLast()
        case "/pixels": data = Self.large
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: url.path == "/partial" ? 206 : 200,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        if url.path == "/streamed" { client?.urlProtocol(self, didLoad: Data(count: 8 * 1024 * 1024)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
