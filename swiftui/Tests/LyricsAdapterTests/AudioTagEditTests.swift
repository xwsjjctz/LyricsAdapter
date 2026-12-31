// SPDX-License-Identifier: GPL-3.0-only
// Fixtures are metadata only: no audio frames, samples or real library paths.
import AVFoundation
import XCTest
@testable import LyricsAdapter

final class AudioTagEditTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func fixture(_ name: String, _ metadata: Data) throws -> URL {
        let url = root.appending(path: name)
        try metadata.write(to: url, options: .withoutOverwriting)
        return url
    }

    private func export(_ original: URL, _ copy: URL, title: String = "标题 é") async throws {
        try await AudioTagEditor.exportCopy(of: original, to: copy, title: title, artist: "演唱者", album: "专辑")
    }

    private func rejected(_ original: URL, _ copy: URL, title: String = "标题") async {
        do {
            try await export(original, copy, title: title)
            XCTFail("Unexpectedly published a copy")
        } catch {}
    }

    private func id3(_ body: Data, version: UInt8 = 3, flags: UInt8 = 0) -> Data {
        Data([73, 68, 51, version, 0, flags, 0, 0, UInt8(body.count / 128), UInt8(body.count % 128)]) + body
    }

    private func frame(_ name: String, _ payload: Data, version: UInt8 = 3) -> Data {
        let base = version == 4 ? 128 : 256
        var raw = Data(name.utf8)
        if version != 2 { raw.append(0) }
        raw.append(contentsOf: [0, UInt8(payload.count / base), UInt8(payload.count % base)])
        if version != 2 { raw.append(contentsOf: [0, 0]) }
        return raw + payload
    }

    func testMP3UTF16WordLyricsAndOpaqueFramesAreNotReserialized() async throws {
        let qrc = "<QrcInfos>[120,150]字(120,150)</QrcInfos>"
        let yrc = "[120,150](120,150,0)字"
        func pair(_ description: String, _ value: String) -> Data {
            frame("TXXX", Data([1]) + (description + "\0").data(using: .utf16)! + value.data(using: .utf16)!)
        }
        let lyrics = frame("USLT", Data([1, 101, 110, 103]) + "备注\0[00:01]歌词".data(using: .utf16)!)
        var preserved = pair("qrc", qrc) + pair("YRC", yrc) + lyrics
        preserved += pair("OTHER", "unrelated")
        preserved += frame("APIC", Data([0, 255, 16]) + Data(repeating: 0xac, count: 180))
        preserved += frame("XABC", Data([1, 2, 0, 255]))
        let old = frame("TIT2", Data([0]) + Data("old title".utf8))
        let metadata = id3(old + preserved + old + Data(repeating: 0, count: 11))
        let original = try fixture("read only.MP3", metadata)
        let copy = root.appending(path: "新副本.mp3")
        let before = await AudioTagEditor.fields(at: original)
        XCTAssertEqual(before["TITLE"], "old title")
        XCTAssertEqual(before["QRC"], qrc)
        XCTAssertEqual(before["YRC"], yrc)
        XCTAssertEqual(before["LYRICS"], "[00:01]歌词")
        try await export(original, copy)
        let after = await AudioTagEditor.fields(at: copy)
        XCTAssertEqual(after, ["TITLE": "标题 é", "ARTIST": "演唱者", "ALBUM": "专辑",
                               "QRC": qrc, "YRC": yrc, "LYRICS": "[00:01]歌词"])
        let data = try Data(contentsOf: copy)
        XCTAssertNotNil(data.range(of: preserved))
        XCTAssertNil(data.range(of: old))
        XCTAssertEqual(try Data(contentsOf: original), metadata)
    }

    func testReadsLegacyID3v1WithoutChangingIt() async throws {
        var trailer = Data("TAG".utf8)
        for value in ["Track", "Artist", "Album"] {
            trailer.append(contentsOf: value.utf8)
            trailer.append(Data(count: 30 - value.utf8.count))
        }
        trailer.append(Data(count: 35))
        let original = try fixture("legacy.mp3", trailer)
        let fields = await AudioTagEditor.fields(at: original)
        XCTAssertEqual(fields, ["TITLE": "Track", "ARTIST": "Artist", "ALBUM": "Album"])
        XCTAssertEqual(try Data(contentsOf: original), trailer)
    }

    func testID3VersionsAndEmptyField() async throws {
        for version: UInt8 in [2, 4] {
            let qrc = String(repeating: "x", count: 150)
            let word = frame(version == 2 ? "TXX" : "TXXX", Data([0]) + Data("QRC\0\(qrc)".utf8), version: version)
            let title = frame(version == 2 ? "TT2" : "TIT2", Data([0, 65]), version: version)
            let original = try fixture("v\(version).mp3", id3(word + title, version: version))
            let copy = root.appending(path: "out\(version).mp3")
            try await export(original, copy, title: "")
            let fields = await AudioTagEditor.fields(at: copy)
            XCTAssertNil(fields["TITLE"])
            XCTAssertEqual(fields["ARTIST"], "演唱者")
            XCTAssertEqual(fields["ALBUM"], "专辑")
            XCTAssertEqual(fields["QRC"], qrc)
            XCTAssertEqual(try Data(contentsOf: copy)[3], version)
        }
    }

    private func block(_ type: UInt8, _ payload: Data) -> Data {
        Data([type, 0, UInt8(payload.count / 256), UInt8(payload.count % 256)]) + payload
    }

    private func field(_ text: String) -> Data {
        Data([UInt8(text.utf8.count), 0, 0, 0]) + Data(text.utf8)
    }

    func testFLACPreservesPrefixVendorRepeatedFieldsPictureAndUnknownBlocks() async throws {
        let prefix = id3(frame("TXXX", Data([0, 65, 0, 66]))) + Data("fLaC".utf8) + block(0, Data(count: 34))
        let vendor = field("vendor v1")
        let preserved = ["QRC=逐字", "YrC=原文", "LYRICS=歌词", "X-Tag=one", "x-tag=two", "EMPTY="]
            .reduce(Data()) { $0 + field($1) }
        var comments = vendor + Data([9, 0, 0, 0]) + preserved
        comments += field("title=old") + field("TITLE=second") + field("artist=old")
        let tail = block(6, Data([3, 0, 251, 0, 1])) + block(0x82, Data([78, 65, 77, 69]))
        let metadata = prefix + block(4, comments) + tail
        let original = try fixture("input.flac", metadata)
        let copy = root.appending(path: "新副本.FLAC")
        try await export(original, copy)
        let fields = await AudioTagEditor.fields(at: copy)
        XCTAssertEqual(fields, ["TITLE": "标题 é", "ARTIST": "演唱者", "ALBUM": "专辑",
                                "QRC": "逐字", "YRC": "原文", "LYRICS": "歌词"])
        let expected = vendor + Data([9, 0, 0, 0]) + preserved
            + field("TITLE=标题 é") + field("ARTIST=演唱者") + field("ALBUM=专辑")
        XCTAssertEqual(try Data(contentsOf: copy), prefix + block(4, expected) + tail)
        XCTAssertEqual(try Data(contentsOf: original), metadata)
    }

    func testFLACInsertsMissingCommentsAndMovesOnlyLastBlockBit() async throws {
        let original = try fixture("untagged.flac", Data("fLaC".utf8) + block(0x80, Data(count: 34)))
        let copy = root.appending(path: "copy.flac")
        try await export(original, copy)
        let data = try Data(contentsOf: copy)
        XCTAssertEqual(data[4], 0)
        XCTAssertEqual(data[42], 0x84)
        XCTAssertEqual(FLACTags.fields(at: copy)["ALBUM"], "专辑")
    }

    func testNeverOverwritesOrFollowsLinksAndRejectsUnsafeInputs() async throws {
        let metadata = id3(frame("TIT2", Data([0, 65])))
        let original = try fixture("in.mp3", metadata)
        let existing = try fixture("out.mp3", Data("keep".utf8))
        let link = root.appending(path: "link.mp3")
        let absent = root.appending(path: "absent.mp3")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: absent)
        await rejected(original, original)
        await rejected(original, existing)
        await rejected(original, link)
        await rejected(original, root.appending(path: "wrong.flac"))
        await rejected(original, absent, title: "a\0b")
        await rejected(original, absent, title: String(repeating: "a", count: 65537))
        await rejected(try fixture("truncated.mp3", metadata.dropLast()), absent)
        await rejected(try fixture("bad.mp3", Data("not an MP3".utf8)), absent)
        await rejected(try fixture("flags.mp3", id3(Data(count: 12), flags: 0x40)), absent)
        let invalid = Data("fLaC".utf8) + block(0, Data(count: 34)) + block(0x84, Data([255, 255, 255, 255]))
        await rejected(try fixture("bad.flac", invalid), root.appending(path: "absent.flac"))
        XCTAssertEqual(try Data(contentsOf: original), metadata)
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), absent.path)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(Set(names), ["in.mp3", "out.mp3", "link.mp3", "truncated.mp3", "bad.mp3", "flags.mp3", "bad.flac"])
    }

    func testConcurrentExportsPublishExactlyOneCompleteCopy() async throws {
        let original = try fixture("in.mp3", id3(frame("TIT2", Data([0, 65]))))
        let copy = root.appending(path: "out.mp3")
        let winners = await withTaskGroup(of: String?.self) { group in
            for title in ["First", "Second"] {
                group.addTask {
                    do {
                        try await self.export(original, copy, title: title)
                        return title
                    } catch { return nil }
                }
            }
            var won: [String] = []
            for await title in group { if let title { won.append(title) } }
            return won
        }
        let fields = await AudioTagEditor.fields(at: copy)
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(fields["TITLE"], winners.first)
        XCTAssertEqual(fields["ALBUM"], "专辑")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testOptInRealCopies() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRICSADAPTER_AUDIO_DIR"], !path.isEmpty else {
            throw XCTSkip("Set LYRICSADAPTER_AUDIO_DIR to a read-only local music directory.")
        }
        let files = Importer.scan([URL(fileURLWithPath: path, isDirectory: true)]).files
        XCTAssertFalse(files.isEmpty)
        for ext in ["mp3", "flac"] {
            guard let original = files.first(where: { $0.pathExtension.lowercased() == ext }) else { continue }
            let input = root.appending(path: "input.\(ext)")
            let copy = root.appending(path: "export.\(ext)")
            // Even the editor's input is a disposable copy, never a library path.
            try FileManager.default.copyItem(at: original, to: input)
            let before = await AudioTagEditor.fields(at: input)
            try await export(input, copy)
            let after = await AudioTagEditor.fields(at: copy)
            var expected = before
            expected["TITLE"] = "标题 é"
            expected["ARTIST"] = "演唱者"
            expected["ALBUM"] = "专辑"
            XCTAssertTrue(after == expected, "Metadata changed outside the selected fields")
            let imported = await Importer.track(at: copy)
            XCTAssertEqual(imported?.title, "标题 é")
            XCTAssertEqual(imported?.artist, "演唱者")
            XCTAssertEqual(imported?.album, "专辑")
            XCTAssertTrue(FileManager.default.contentsEqual(atPath: input.path, andPath: original.path))
            let a = try AVAudioFile(forReading: input)
            let b = try AVAudioFile(forReading: copy)
            XCTAssertEqual(a.length, b.length)
            XCTAssertEqual(a.processingFormat, b.processingFormat)
            let left = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 8192))
            let right = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 8192))
            for offset in [AVAudioFramePosition(0), a.length / 2] {
                a.framePosition = offset
                b.framePosition = offset
                try a.read(into: left, frameCount: left.frameCapacity)
                try b.read(into: right, frameCount: right.frameCapacity)
                XCTAssertGreaterThan(left.frameLength, 0)
                guard left.frameLength == right.frameLength else { return XCTFail("PCM length changed") }
                for channel in 0..<Int(a.processingFormat.channelCount) {
                    let lhs = try XCTUnwrap(left.floatChannelData)[channel]
                    let rhs = try XCTUnwrap(right.floatChannelData)[channel]
                    XCTAssertEqual(memcmp(lhs, rhs, Int(left.frameLength) * MemoryLayout<Float>.size), 0)
                }
            }
            if ext == "flac" {
                XCTAssertTrue(FLACTags.picture(at: input) == FLACTags.picture(at: copy))
            } else {
                func artwork(_ url: URL) async throws -> Data? {
                    let tags = try await AVURLAsset(url: url).load(.commonMetadata)
                    return try await tags.first { $0.commonKey == .commonKeyArtwork }?.load(.dataValue)
                }
                let old = try await artwork(input)
                let new = try await artwork(copy)
                XCTAssertTrue(old == new)
            }
        }
    }
}
