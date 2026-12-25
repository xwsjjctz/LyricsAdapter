// SPDX-License-Identifier: GPL-3.0-only
// Independent Foundation reader based on RFC 9639 (FLAC metadata) and the ID3v2 header format.
// Tag policy: LyricsAdapter, src/services/metadata/metadataService.ts
// (parseVorbisComment and applyWordLyricTags). No audio or lyric decoding here.
import Foundation

enum FLACTags {
    private static let maxCommentBytes = 8 * 1024 * 1024
    private static let maxFieldBytes = 2 * 1024 * 1024
    private static let maxPictureBytes = 12 * 1024 * 1024
    private static let keys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "QRC", "YRC", "LRC", "LYRICS", "LYRIC",
        "UNSYNCEDLYRICS", "SYNCEDLYRICS", "SYNCHRONIZEDLYRICS", "UNSYNCHRONIZEDLYRICS",
        "COMMENT", "DESCRIPTION"
    ]

    /// Keep candidates separate so the caller can try usable QRC, then YRC, then line lyrics.
    /// Only timestamped COMMENT/DESCRIPTION values are candidates for the final fallback.
    static func fields(at url: URL, includeLyrics: Bool = true) -> [String: String] {
        read(at: url, blockType: 4) { blocks in
            guard var comments = blocks.first, comments.count <= maxCommentBytes else { return nil }
            let vendorLength = try comments.uint32(littleEndian: true)
            _ = try comments.take(vendorLength)
            let count = try comments.uint32(littleEndian: true)
            guard count <= 4096, count <= comments.count / 4 else { return nil }

            var fields: [String: String] = [:]
            for _ in 0..<count {
                let length = try comments.uint32(littleEndian: true)
                var entry = try comments.take(length)
                // Probe just the key before reading a potentially large, unrelated value.
                let prefix = try entry.take(min(length, 32)).data()
                guard let split = prefix.firstIndex(of: 0x3D),
                      let key = String(data: prefix[..<split], encoding: .ascii)?.uppercased(),
                      keys.contains(key), includeLyrics || key == "TITLE" || key == "ARTIST" || key == "ALBUM" else { continue }
                var bytes = prefix[(split + 1)...]
                guard bytes.count + entry.count <= maxFieldBytes else { continue }
                if entry.count > 0 { bytes.append(try entry.data()) }
                guard let value = String(data: bytes, encoding: .utf8),
                      !value.allSatisfy(\.isWhitespace) else { continue }
                if key == "COMMENT" || key == "DESCRIPTION" {
                    guard value.range(of: #"\[[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,3})?\]"#,
                                      options: .regularExpression) != nil else { continue }
                }
                fields[key] = value
            }
            return fields
        } ?? [:]
    }

    /// Prefer the front cover (PICTURE type 3). Read only the selected image payload.
    static func picture(at url: URL) -> Data? {
        read(at: url, blockType: 6) { blocks in
            var fallback: Region?
            for block in blocks {
                guard let picture = try? pictureInfo(block) else { continue }
                if picture.type == 3 { return try picture.image.data() }
                if fallback == nil { fallback = picture.image }
            }
            return try fallback?.data()
        }
    }

    private static func pictureInfo(_ block: Region) throws -> (type: Int, image: Region)? {
        var input = block
        let type = try input.uint32()
        let mimeLength = try input.uint32()
        let mime = try input.take(mimeLength)
        if mime.count == 3, try mime.data().elementsEqual("-->".utf8) { return nil } // External URI
        let descriptionLength = try input.uint32()
        _ = try input.take(descriptionLength)
        _ = try input.take(16) // Width, height, depth, palette size
        let length = try input.uint32()
        guard length > 0, length <= maxPictureBytes, length == input.count else { return nil }
        return (type, input)
    }

    /// Index only the requested block type. The last-block bit ends the metadata, not EOF.
    private static func read<Value>(at url: URL, blockType: Int,
                                    parse: ([Region]) throws -> Value?) -> Value? {
        guard url.isFileURL else { return nil }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let end = min(try file.seekToEnd(), 64 * 1024 * 1024)
            var input = Region(file: file, start: 0, end: Int(end))
            var marker = try input.take(4).data()
            if marker.starts(with: "ID3".utf8) {
                let version = marker[3]
                let header = try input.take(6).data()
                let size = header.suffix(4)
                guard (2...4).contains(version), size.allSatisfy({ $0 < 128 }) else { return nil }
                let payload = size.reduce(0) { ($0 << 7) | Int($1) }
                let footer = version == 4 && header[1] & 0x10 != 0 ? 10 : 0
                _ = try input.take(payload + footer)
                marker = try input.take(4).data()
            }
            guard marker.elementsEqual("fLaC".utf8) else { return nil }

            var blocks: [Region] = []
            for _ in 0..<256 {
                let header = try input.uint32()
                let type = (header >> 24) & 0x7F
                guard type != 127 else { return nil }
                let block = try input.take(header & 0xFF_FFFF)
                if type == blockType { blocks.append(block) }
                if header & 0x8000_0000 != 0 { return try parse(blocks) }
            }
        } catch { return nil }
        return nil
    }

    private enum ReadError: Error { case truncated }

    /// A checked file range. Taking a subrange advances the cursor without doing any I/O.
    private struct Region {
        let file: FileHandle
        var start: Int
        let end: Int
        var count: Int { end - start }

        mutating func take(_ length: Int) throws -> Region {
            guard length >= 0, length <= count else { throw ReadError.truncated }
            let offset = start
            start += length
            return Region(file: file, start: offset, end: start)
        }

        func data() throws -> Data {
            if count == 0 { return Data() }
            try file.seek(toOffset: UInt64(start))
            guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                throw ReadError.truncated
            }
            return bytes
        }

        mutating func uint32(littleEndian: Bool = false) throws -> Int {
            let bytes = try take(4).data()
            let word = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return Int(littleEndian ? word.byteSwapped : word)
        }
    }
}
