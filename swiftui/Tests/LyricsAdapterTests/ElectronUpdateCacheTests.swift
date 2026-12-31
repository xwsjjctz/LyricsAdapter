// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import XCTest
@testable import LyricsAdapter

final class ElectronUpdateCacheTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var pending: URL { root.appending(path: "pending") }
    private var receipt: URL { pending.appending(path: "update-info.json") }
    private var duplicate: URL { root.appending(path: "update.zip") }
    private let zip = Data("test".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func prepare(_ version: String) throws -> URL {
        let name = "LyricsAdapter-\(version)-mac-arm64.zip"
        let sha = Data(SHA512.hash(data: zip)).base64EncodedString()
        try JSONEncoder().encode(["fileName": name, "sha512": sha]).write(to: receipt)
        let archive = pending.appending(path: name)
        try zip.write(to: archive)
        try zip.write(to: duplicate)
        return archive
    }

    func testRetiresOnlyCompletedMatchingArchives() throws {
        let pendingZip = try prepare("0.8.0-beta.1")
        let other = root.appending(path: "user.zip")
        try zip.write(to: other)
        try zip.write(to: pending.appending(path: "current.blockmap"))
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingZip.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicate.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pending.path), [])
        XCTAssertEqual(try Data(contentsOf: other), zip)
    }

    func testKeepsNewerUnknownOrMismatchedDownloadsAndSymlinks() throws {
        let future = try prepare("0.9.0")
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        XCTAssertEqual(try Data(contentsOf: future), zip)
        XCTAssertEqual(try Data(contentsOf: duplicate), zip)
        let archive = try prepare("0.7.4")
        try Data("in progress".utf8).write(to: duplicate)
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        XCTAssertEqual(try Data(contentsOf: archive), zip)
        try FileManager.default.removeItem(at: duplicate)
        try FileManager.default.createSymbolicLink(at: duplicate, withDestinationURL: archive)
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        XCTAssertTrue(try duplicate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        XCTAssertEqual(try Data(contentsOf: archive), zip)
        try Data(#"{"fileName":"../update.zip","sha512":"bad"}"#.utf8).write(to: receipt)
        ElectronUpdateCache.clean(root, installed: "0.8.0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.path))
    }
}
