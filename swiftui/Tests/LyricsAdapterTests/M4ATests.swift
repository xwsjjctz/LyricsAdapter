// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import XCTest
@testable import LyricsAdapter

final class M4ATests: XCTestCase {
    private func box(_ name: String, _ data: Data) -> Data {
        let length = UInt32(data.count + 8)
        let header = withUnsafeBytes(of: length.bigEndian) { Data($0) }
        return header + name.data(using: .isoLatin1)! + data
    }

    func testAppleTagsAndTailProbe() async throws {
        func value(_ type: UInt8, _ body: Data) -> Data {
            box("data", Data([0,0,0,type,0,0,0,0]) + body)
        }
        func field(_ name: String, _ text: String) -> Data {
            let mean = box("mean", Data(count: 4) + Data("com.apple.iTunes".utf8))
            let key = box("name", Data(count: 4) + Data(name.utf8))
            return box("----", mean + key + value(1, Data(text.utf8)))
        }
        let xml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
        <body><div><p begin="00:01.000" end="00:03.000"><span begin="00:01.000" end="00:01.500">A</span><span begin="00:02.000" end="00:03.000">B</span></p></div></body></tt>
        """
        var tags = box("©nam", value(1, Data("标题".utf8)))
        tags += box("cnID", value(21, Data([128,0,0,1])))
        tags += box("atID", value(21, Data([0,0,0,42])))
        tags += box("plID", value(21, Data([0,0,0,1,0,0,0,1])))
        tags += box("disk", value(0, Data([0,0,0,1,0,2])))
        tags += field("ISRC", "TEST00000001")
        tags += field("com.apple.iTunes.TTML", xml)
        tags += box("©lyr", value(1, Data("plain".utf8)))
        let artwork = Data([255,216,255,217])
        tags += box("covr", value(13, artwork))
        var config = Data(count: 28)
        config[9] = 24
        config[13] = 2
        config.replaceSubrange(24..<28, with: [0,1,119,0] as [UInt8])
        let sample = box("alac", Data(count: 28) + box("alac", config))
        let table = box("stbl", box("stsd", Data(count: 8) + sample))
        let track = box("trak", box("mdia", box("minf", table)))
        let meta = box("meta", Data(count: 4) + box("ilst", tags))
        let movie = box("moov", track + box("udta", meta))
        let header = box("ftyp", Data("M4A ".utf8))
        // Simulate a 4 GiB extended-size mdat without allocating it.
        let start = header + Data([0,0,0,1,109,100,97,116,0,0,0,1,0,0,0,0])
        let offset = Int64(header.count) + 4_294_967_296
        var probe = M4AProbe(size: offset + Int64(movie.count))
        guard case .read(let head) = probe.next(start, at: 0) else { return XCTFail("skip mdat") }
        XCTAssertEqual(head, offset..<(offset + 16))
        guard case .read(let tail) = probe.next(Data(movie.prefix(16)), at: offset) else { return XCTFail("read moov") }
        XCTAssertEqual(tail.count, movie.count)
        guard case .movie(let result) = probe.next(movie, at: offset) else { return XCTFail("decode moov") }
        XCTAssertEqual(result.audio.quality, "Hi-Res Lossless")
        XCTAssertEqual(result.audio.bits, 24)
        XCTAssertEqual(result.audio.rate, 96000)
        XCTAssertEqual(result.audio.channels, 2)
        XCTAssertEqual(result.audio.tags["TITLE"], "标题")
        XCTAssertEqual(result.audio.tags["CNID"], "2147483649")
        XCTAssertEqual(result.audio.tags["ATID"], "42")
        XCTAssertEqual(result.audio.tags["PLID"], "4294967297")
        XCTAssertEqual(result.audio.tags["DISC"], "1/2")
        XCTAssertEqual(result.audio.tags["ISRC"], "TEST00000001")
        XCTAssertEqual(result.cover, artwork)
        for fields in [result.lyrics, ["LYRICS": xml]] {
            let captions = await CaptionFile.online(fields, duration: 6)
            XCTAssertEqual(captions.source, "TTML")
            XCTAssertEqual(CaptionFile.rank(captions.lines), 3)
            let line = try XCTUnwrap(captions.lines.first)
            XCTAssertEqual(line.words.map(\.time), [1, 2])
            XCTAssertEqual(line.words.compactMap(\.end), [1.5, 3])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try (header + movie).write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try M4AProbe.local(url)?.audio, result.audio)
        let spool = try M4ASpool(length: nil)
        try spool.append(Data(header.prefix(5)))
        try spool.append(Data(header.dropFirst(5)) + movie)
        XCTAssertEqual(try M4AProbe.local(spool.file)?.lyrics, result.lyrics)
        XCTAssertEqual(try spool.read(at: 4, before: 8), Data("ftyp".utf8))
        XCTAssertThrowsError(try M4ASpool(length: 512 * 1024 * 1024 + 1))
        XCTAssertThrowsError(try M4ASpool(length: 16).append(Data(count: 16)))
    }

    func testEncodingAndBounds() {
        for codec in ["mp4a", "alac", "enca"] {
            var entry = Data(count: 28)
            entry[17] = 2
            entry[24] = 187
            entry[25] = 128
            let table = box("stbl", box("stsd", Data(count: 8) + box(codec, entry)))
            let track = box("trak", box("mdia", box("minf", table)))
            let audio = M4AMovie(box("moov", track)).audio
            XCTAssertEqual(audio.quality, codec == "mp4a" ? "AAC" : codec == "alac" ? "Lossless" : "")
        }
        let header = box("ftyp", Data("M4A ".utf8))
        var probe = M4AProbe(size: 32_000_000)
        let invalid = header + Data([1,0,0,0,109,111,111,118]) + Data(count: 8)
        guard case .stop = probe.next(invalid, at: 0) else { return XCTFail("oversized movie") }
    }

    /// Opt-in, read-only fixture with iTunes tags, cover and enhanced LRC. No playback.
    func testTaggedM4A() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRICSADAPTER_TAGGED_M4A"] else {
            throw XCTSkip("Set LYRICSADAPTER_TAGGED_M4A to a local tagged M4A")
        }
        let url = URL(fileURLWithPath: path)
        XCTAssertEqual(Importer.scan([url]).files, [url.standardizedFileURL])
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
