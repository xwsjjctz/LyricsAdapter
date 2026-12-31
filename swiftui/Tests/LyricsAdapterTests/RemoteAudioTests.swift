// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import os
import XCTest
@testable import LyricsAdapter

/// Intercepts every URL in these sessions. The only media is an in-memory WAV
/// header plus zero-filled PCM ranges; no player output, socket or music library.
private final class RemoteAudioProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Accept-Encoding") == "identity" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let expected = url.host == "example.invalid" ? "Bearer fixture" : nil
        guard request.value(forHTTPHeaderField: "Authorization") == expected else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        var data = Data([1, 2, 3, 4])
        var fields = ["Content-Type": "audio/mpeg"]
        var status = 200
        switch url.lastPathComponent {
        case "whole.m4a":
            data = Data([0,0,0,12]) + Data("ftypM4A ".utf8)
            fields["Content-Length"] = String(data.count)
        case "redirect":
            let target = URL(string: "https://cdn.invalid/ok")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            var proposed = request
            proposed.url = target
            client?.urlProtocol(self, wasRedirectedTo: proposed, redirectResponse: response)
            return
        case "silence.wav", "stream":
            guard let field = request.value(forHTTPHeaderField: "Range"),
                  let match = field.wholeMatch(of: #/bytes=([0-9]+)-([0-9]+)/#),
                  let start = Int(match.1), let last = Int(match.2), last >= start,
                  last - start < RemoteAudioCache.blockSize, start < 524332 else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            // 8 seconds, mono 16-bit PCM at 32768 Hz (524288 data bytes).
            let header = Data([82,73,70,70, 36,0,8,0, 87,65,86,69, 102,109,116,32, 16,0,0,0,
                               1,0,1,0, 0,128,0,0, 0,0,1,0, 2,0,16,0, 100,97,116,97, 0,0,8,0])
            // Split even the WAV header across ranges to exercise currentOffset.
            let end = min(last, start == 0 ? 15 : 524331)
            data = Data(count: end - start + 1)
            if start < header.count {
                let bytes = header[start..<min(header.count, end + 1)]
                data.replaceSubrange(0..<bytes.count, with: bytes)
            }
            status = 206
            let mime = url.pathExtension.isEmpty ? "application/octet-stream" : "audio/wav"
            fields = ["Content-Type": mime, "Content-Range": "bytes \(start)-\(end)/524332"]
        case "oversized", "short":
            status = 206
            fields["Content-Range"] = url.lastPathComponent == "oversized" ? "bytes 0-2/6" : "bytes 0-4/6"
        case "stall", "truncated": fields["Content-Length"] = "8"
        case "ok": fields["Content-Length"] = "4"
        case "chunked": break
        default: status = 403
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        if url.lastPathComponent != "stall" { client?.urlProtocolDidFinishLoading(self) }
    }
}

final class RemoteAudioTests: XCTestCase {
    private var configuration: URLSessionConfiguration {
        let config = RemoteAudioRequest.configuration
        config.protocolClasses = [RemoteAudioProtocol.self]
        return config
    }

    private func source(_ name: String) throws -> RemoteAudioRequest {
        try RemoteAudioRequest(url: URL(string: "https://example.invalid/\(name)?token=fixture")!,
                               headers: ["Authorization": "Bearer fixture"])
    }

    private func destination() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "new.mp3")
    }

    @MainActor
    func testAVFoundationReadsDurationThroughPrivateResourceLoader() async throws {
        for name in ["silence.wav", "stream"] {
            let remote = RemoteAudioSource(try source(name), configuration: configuration)
            let asset = try XCTUnwrap(remote.player.currentItem?.asset as? AVURLAsset)
            XCTAssertNil(asset.url.query)
            XCTAssertNotEqual(asset.url.host, "example.invalid")
            let duration = try await asset.load(.duration)
            XCTAssertEqual(duration.seconds, 8, accuracy: 0.01)
            remote.cancel()
            remote.cancel()
            XCTAssertNil(remote.player.currentItem)
        }
    }

    func testOnlyFirstPlaybackRangeCanSpool() async throws {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for start: Int64 in [0, 8] {
            var spool: M4ASpool?
            let result: Result<RemoteAudioResponse, Error> = await withCheckedContinuation { continuation in
                do {
                    let task = try source("whole.m4a").task(in: session, range: start..<16, onWholeFile: {
                        spool = try M4ASpool(length: $0)
                    }) { bytes, _, _ in
                        try spool?.append(bytes)
                    } completion: { _, result in continuation.resume(returning: result) }
                    task.resume()
                } catch { continuation.resume(returning: .failure(error)) }
            }
            if start == 0 {
                XCTAssertEqual(try result.get().length, 12)
                XCTAssertEqual(try spool?.read(at: 4, before: 8), Data("ftyp".utf8))
            } else {
                XCTAssertThrowsError(try result.get())
                XCTAssertNil(spool)
            }
        }
    }

    func testBodyBoundsWithoutDeclaredContentLength() async throws {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for name in ["oversized", "short"] {
            let result = await withCheckedContinuation { continuation in
                do {
                    let task = try source(name).task(in: session, range: 0..<6) { _, _, _ in
                        if name == "oversized" { XCTFail("Oversized chunk reached the consumer") }
                    } completion: { _, result in continuation.resume(returning: result) }
                    task.resume()
                } catch {
                    continuation.resume(returning: Result<RemoteAudioResponse, Error>.failure(error))
                }
            }
            guard case .failure(RemoteAudioError.incomplete) = result else { return XCTFail("\(name): \(result)") }
        }
    }

    func testDownloadCommitsOnlySuccessfulResponses() async throws {
        for name in ["ok", "redirect", "chunked", "denied", "truncated"] {
            let file = try destination()
            let progress = OSAllocatedUnfairLock(initialState: [Double]())
            let successful = ["ok", "redirect", "chunked"].contains(name)
            do {
                try await RemoteAudioDownload.save(source(name), to: file, configuration: configuration) { value in
                    progress.withLock { $0.append(value) }
                }
                XCTAssertTrue(successful)
                XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3, 4]))
            } catch {
                XCTAssertFalse(successful, "\(error)")
            }
            let entries = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            XCTAssertEqual(entries, successful ? [file.lastPathComponent] : [])
            let values = progress.withLock { $0 }
            XCTAssertEqual(values.first, 0)
            XCTAssertEqual(values.last == 1, successful)
            XCTAssertEqual(values, values.sorted())
        }
    }

    func testDownloadNeverReplacesAnExistingOrRacingDestination() async throws {
        for race in [false, true] {
            let file = try destination()
            let original = Data("keep".utf8)
            if !race { try original.write(to: file) }
            do {
                try await RemoteAudioDownload.save(source("ok"), to: file, configuration: configuration) { fraction in
                    if race && fraction == 0 { try? original.write(to: file, options: .withoutOverwriting) }
                }
                XCTFail("An existing file was replaced")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileWriteFileExists)
            }
            XCTAssertEqual(try Data(contentsOf: file), original)
            let entries = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            XCTAssertEqual(entries, [file.lastPathComponent])
        }
    }

    func testCancellationRemovesThePartialFile() async throws {
        let file = try destination()
        let writing = expectation(description: "First chunk written")
        let download = Task {
            try await RemoteAudioDownload.save(source("stall"), to: file, configuration: configuration) { fraction in
                if fraction == 0.5 { writing.fulfill() }
                XCTAssertLessThan(fraction, 1)
            }
        }
        await fulfillment(of: [writing], timeout: 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        download.cancel()
        do {
            try await download.value
            XCTFail("Cancellation was ignored")
        } catch is CancellationError {}
        let entries = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertTrue(entries.isEmpty)
    }
}
