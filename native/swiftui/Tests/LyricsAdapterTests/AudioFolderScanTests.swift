// SPDX-License-Identifier: GPL-3.0-only
// Port of test/electron/services/audioFolderScan.test.ts. Names alone are
// relevant here: directory entries contain no audio or synthesized samples.
import XCTest
@testable import LyricsAdapter

final class AudioFolderScanTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func entry(_ path: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url
    }

    func testLocalFilesBeforeSubdirectoriesInNaturalOrder() throws {
        let ten = try entry("Album/10 Ten.mp3")
        let two = try entry("Album/2 Two.flac")
        let one = try entry("Album/CD2/1 One.MP3")
        try entry("Album/cover.jpg")
        let song = try entry("Album/Song.M4A")
        let scan = Importer.scan([root])
        XCTAssertEqual(scan.files, [two, ten, song, one])
        XCTAssertFalse(scan.truncated)
    }

    func testHiddenFilesAndFolders() throws {
        try entry(".Trash/Deleted.mp3")
        let hidden = try entry("Music/._Song.mp3")
        let song = try entry("Music/Song.mp3")
        XCTAssertEqual(Importer.scan([root, hidden]).files, [song])
    }

    func testSkipsLinksAndDirectoryCycles() throws {
        let song = try entry("Real/Song.mp3")
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Real/Loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Real/Alias.mp3"), withDestinationURL: song)
        XCTAssertEqual(Importer.scan([root]).files, [song])
    }

    func testLooseFilesAndRepeatedRootsKeepUserOrder() throws {
        let song = try entry("Album/Song.flac")
        let loose = try entry("Loose.mp3")
        let text = try entry("notes.txt")
        let roots = [song, song.deletingLastPathComponent(), loose, text, root.appending(path: "missing.mp3")]
        XCTAssertEqual(Importer.scan(roots).files, [song, loose])
        XCTAssertEqual(Importer.scan(roots, excluding: [song.path]).files, [loose])
    }

    func testLimitsOnlyReportTruncationWhenCutShort() throws {
        let a = try entry("a.mp3")
        let b = try entry("b.mp3")
        try entry("Sub/c.mp3")
        XCTAssertFalse(Importer.scan([root], maxFiles: 3, maxFolders: 10).truncated)
        for scan in [Importer.scan([root], maxFiles: 2), Importer.scan([root], maxFolders: 1)] {
            XCTAssertTrue(scan.truncated)
            XCTAssertEqual(scan.files, [a, b])
        }
    }
}
