// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import LyricsAdapter

final class RemoteAudioHTTPTests: XCTestCase {
    private let url = URL(string: "https://music.invalid/track.mp3")!

    func testRedirectsRebuildOnlyTransportHeadersOffOrigin() throws {
        let headers = ["Authorization": "Basic fixture", "Cookie": "test=1", "X-Token": "custom", "Referer": "private"]
        let source = try RemoteAudioRequest(url: url, headers: headers)
        let same = try source.request(range: 7..<12, redirect: URL(string: "https://MUSIC.invalid:443/next")!)
        for (key, value) in headers { XCTAssertEqual(same.value(forHTTPHeaderField: key), value) }
        for url in ["https://music.invalid:444/file", "https://cdn.invalid/track"] {
            let other = try source.request(range: 7..<12, redirect: URL(string: url)!)
            for key in headers.keys { XCTAssertNil(other.value(forHTTPHeaderField: key)) }
            XCTAssertEqual(other.value(forHTTPHeaderField: "Range"), "bytes=7-11")
            XCTAssertEqual(other.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        }
        for url in ["http://music.invalid/plain", "file:///not-http", "https://user:pw@music.invalid/a"] {
            XCTAssertThrowsError(try source.request(range: nil, redirect: URL(string: url)!))
        }
        let configuration = RemoteAudioRequest.configuration
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
    }

    func testRejectsUntrustedFramingAndInvalidCredentials() throws {
        for headers in [["RANGE": "bytes=1-"], ["Content-Length": "0"], ["Host": "elsewhere.invalid"],
                        ["X-Token": "a\r\nInjected: b"], ["Header: name": "value"], ["X": "1", "x": "2"]] {
            XCTAssertThrowsError(try RemoteAudioRequest(url: url, headers: headers))
        }
        XCTAssertThrowsError(try RemoteAudioRequest(url: URL(string: "file:///track")!, headers: [:]))
        let source = try RemoteAudioRequest(url: url, headers: [:])
        XCTAssertThrowsError(try source.request(range: -1..<4))
        XCTAssertThrowsError(try source.request(range: 2..<2))
    }

    private func response(_ headers: [String: String], status: Int = 206,
                          range: Range<Int64>? = 2..<6) throws -> RemoteAudioResponse {
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return try RemoteAudioResponse(http, range: range)
    }

    func testRangeChecksStartEndTotalLengthAndEncoding() throws {
        let valid = ["Content-Range": "bytes 2-4/5", "Content-Length": "3"]
        XCTAssertEqual(try response(valid).length, 3)
        XCTAssertEqual(try response(valid).total, 5)
        XCTAssertThrowsError(try response(valid, status: 200))
        XCTAssertThrowsError(try response(valid, range: nil))
        XCTAssertThrowsError(try response(valid, status: 200, range: nil))
        for value in ["", "bytes 1-4/5", "bytes 2-6/7", "bytes 2-4/4", "bytes 2-1/5", "bytes 2-4/*",
                      "bytes 2-4/5extra", "bytes 2-4/9223372036854775808", "bytes 2-4/6, 5-5/6"] {
            XCTAssertThrowsError(try response(["Content-Range": value]), value)
        }
        for value in ["2", "4", "-1", "3x", "0"] {
            XCTAssertThrowsError(try response(["Content-Range": "bytes 2-4/5", "Content-Length": value]), value)
        }
        XCTAssertThrowsError(try response(["Content-Range": "bytes 2-4/5", "Content-Encoding": "gzip"]))
        XCTAssertThrowsError(try response(["Content-Type": "text/html"], status: 200, range: nil))
    }

    func testCacheBoundsEvictionSlicingAndResourceChanges() throws {
        var cache = RemoteAudioCache()
        XCTAssertEqual(try cache.range(at: 0), 0..<RemoteAudioCache.blockSize)
        XCTAssertEqual(try cache.range(at: .max - 1), (Int64.max - 1)..<Int64.max)
        for i in 0...RemoteAudioCache.capacity {
            let offset = Int64(i) * 4
            let metadata = try response(["Content-Range": "bytes \(offset)-\(offset + 3)/64", "ETag": "original"],
                                        range: cache.range(at: offset))
            try cache.insert(Data([10, 11, 12, 13]), at: offset, response: metadata)
        }
        XCTAssertNil(cache.read(from: 0, before: 1))
        XCTAssertEqual(cache.read(from: 5, before: 7), Data([11, 12]))
        XCTAssertEqual(cache.read(from: 7, before: 20), Data([13]))
        XCTAssertEqual(try cache.range(at: 60), 60..<64)
        XCTAssertThrowsError(try cache.range(at: 64))
        for (total, tag) in [(65, "original"), (64, "changed")] {
            let changed = try response(["Content-Range": "bytes 2-5/\(total)", "ETag": tag])
            XCTAssertThrowsError(try cache.insert(Data(count: 4), at: 2, response: changed))
        }
    }
}
