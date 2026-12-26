// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import XCTest
@testable import LyricsAdapter

final class M4ATests: XCTestCase {
    /// Opt-in, read-only fixture with iTunes tags, cover and enhanced LRC. No playback.
    func testTaggedM4A() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRICSADAPTER_TAGGED_M4A"] else {
            throw XCTSkip("Set LYRICSADAPTER_TAGGED_M4A to a local tagged M4A")
        }
        let url = URL(fileURLWithPath: path)
        XCTAssertEqual(Importer.scan([url]).files, [url])
        let loaded = await Importer.track(at: url)
        let track = try XCTUnwrap(loaded)
        let fields = await AudioTagEditor.fields(at: url)
        XCTAssertEqual(track.title, fields["TITLE"])
        XCTAssertEqual(track.artist, fields["ARTIST"])
        XCTAssertEqual(track.album, fields["ALBUM"])
        XCTAssertNotNil(fields["TRACKNUMBER"])
        let tags = try await AVURLAsset(url: url).load(.commonMetadata)
        XCTAssertTrue(tags.contains { $0.commonKey == .commonKeyArtwork })
        let cover = await Artwork.shared.image(for: track, pixels: 128)
        XCTAssertNotNil(cover)
        let caption = await CaptionFile.load(for: track)
        let lines = caption.timeline(duration: track.duration)
        let words = lines.flatMap(\.words)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { ($0.end ?? 0) > $0.time })
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        try file.read(into: buffer)
        XCTAssertGreaterThan(buffer.frameLength, 0)
        print("M4A fields=\(fields.count) lines=\(lines.count) words=\(words.count) duration=\(track.duration)")
    }
}
