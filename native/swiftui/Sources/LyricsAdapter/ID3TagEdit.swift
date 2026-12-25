// SPDX-License-Identifier: GPL-3.0-only
// ID3v2.2/3/4: retain the original version and copy all non-target frames verbatim.
// No general tag reserialization: in particular APIC, USLT, TXXX and unknown frames
// must never pass through a lossy string/property map on export.
import Foundation

extension AudioTagEditor.Source {
    struct ID3 {
        let version: UInt8
        let flags: UInt8
        let length: Int
        var end: Int { 10 + length + (version == 4 && flags & 0x10 != 0 ? 10 : 0) }
        var headerSize: Int { version == 2 ? 6 : 10 }

        var names: [String: String] {
            version == 2
                ? ["TITLE": "TT2", "ARTIST": "TP1", "ALBUM": "TAL", "TXXX": "TXX", "USLT": "ULT"]
                : ["TITLE": "TIT2", "ARTIST": "TPE1", "ALBUM": "TALB", "TXXX": "TXXX", "USLT": "USLT"]
        }

        static func integer(_ data: Data, syncsafe: Bool) throws -> Int {
            if syncsafe && data.contains(where: { $0 >= 128 }) { throw Failure.invalidTag }
            return data.reduce(0) { ($0 << (syncsafe ? 7 : 8)) | Int($1) }
        }

        static func encoded(_ value: Int, count: Int = 4, syncsafe: Bool = true) -> Data {
            let bits = syncsafe ? 7 : 8
            return Data((0..<count).reversed().map { UInt8((value >> ($0 * bits)) & ((1 << bits) - 1)) })
        }

        func textFrame(_ name: String, _ text: String) -> Data {
            var payload = Data()
            if version == 4 {
                payload.append(3)
                payload.append(contentsOf: text.utf8)
            } else {
                payload.append(contentsOf: [1, 0xff, 0xfe]) // UTF-16 LE with BOM
                for unit in text.utf16 {
                    payload.append(UInt8(truncatingIfNeeded: unit))
                    payload.append(UInt8(unit >> 8))
                }
            }
            var frame = Data(name.utf8)
            frame.append(Self.encoded(payload.count, count: version == 2 ? 3 : 4, syncsafe: version == 4))
            if version != 2 { frame.append(contentsOf: [0, 0]) }
            frame.append(payload)
            return frame
        }
    }

    /// A FLAC can also have a leading ID3 tag; skip that whole region unchanged.
    func id3Header() throws -> ID3? {
        guard try bytes(0, 3).elementsEqual("ID3".utf8) else { return nil }
        let header = try bytes(0, 10)
        guard (2...4).contains(header[3]), header[4] == 0 else { throw Failure.unsupported }
        let length = try ID3.integer(header.suffix(4), syncsafe: true)
        let tag = ID3(version: header[3], flags: header[5], length: length)
        guard tag.end <= size, tag.end <= 64 * 1024 * 1024 else { throw Failure.invalidTag }
        return tag
    }

    private func frames(in tag: ID3, visit: (String, Range<Int>, UInt8) throws -> Void) throws {
        var cursor = 10
        let end = 10 + tag.length
        if tag.flags & 0x80 != 0 && tag.version < 4 { throw Failure.unsupported }
        if tag.flags & 0x40 != 0 {
            guard tag.version != 2 else { throw Failure.unsupported }
            let skip = try ID3.integer(bytes(cursor, 4), syncsafe: tag.version == 4)
            cursor += skip + (tag.version == 3 ? 4 : 0)
            guard cursor <= end else { throw Failure.invalidTag }
        }
        let idSize = tag.version == 2 ? 3 : 4
        for index in 0...4096 {
            try Task.checkCancellation()
            if cursor == end { return }
            let header = try bytes(cursor, min(tag.headerSize, end - cursor))
            if header[0] == 0 { return } // Padding is copied as-is.
            guard index < 4096, header.count == tag.headerSize,
                  let id = String(data: header.prefix(idSize), encoding: .ascii) else { throw Failure.invalidTag }
            let length = try ID3.integer(header[idSize..<(idSize * 2)], syncsafe: tag.version == 4)
            let next = cursor + tag.headerSize + length
            guard next <= end else { throw Failure.invalidTag }
            try visit(id, cursor..<next, tag.version == 2 ? 0 : header[9])
            cursor = next
        }
        throw Failure.unsupported
    }

    func mp3Fields(includeLyrics: Bool = true) throws -> [String: String] {
        guard let tag = try id3Header() else {
            // ID3v1-only files: read the fixed-width Latin-1 fields. On export a
            // Unicode ID3v2.3 tag takes precedence; the old trailer stays intact.
            guard size >= 128 else { return [:] }
            let trailer = try bytes(size - 128, 128)
            guard trailer.starts(with: "TAG".utf8) else { return [:] }
            var fields: [String: String] = [:]
            for (index, key) in ["TITLE", "ARTIST", "ALBUM"].enumerated() {
                let raw = trailer.dropFirst(3 + 30 * index).prefix(30).prefix { $0 != 0 }
                if let value = String(data: raw, encoding: .isoLatin1)?.trimmingCharacters(in: .whitespaces),
                   !value.isEmpty { fields[key] = value }
            }
            return fields
        }
        let keys = Dictionary(uniqueKeysWithValues: tag.names.map { ($1, $0) })
        var fields: [String: String] = [:]
        try frames(in: tag) { id, range, flags in
            guard var key = keys[id], includeLyrics || (key != "TXXX" && key != "USLT"),
                  range.count <= 2 * 1024 * 1024 + tag.headerSize,
                  flags & (tag.version == 4 ? 0xfc : 0xff) == 0 else { return }
            var body = try bytes(range.lowerBound + tag.headerSize, range.count - tag.headerSize)
            if flags & 1 != 0 { body = body.dropFirst(4) } // ID3v2.4 data length indicator
            if flags & 2 != 0 || tag.flags & 0x80 != 0 {
                var decoded = Data()
                var previous: UInt8 = 0
                for byte in body {
                    if byte != 0 || previous != 0xff { decoded.append(byte) }
                    previous = byte
                }
                body = decoded
            }
            guard let code = body.first, code <= 3 else { return }
            let encodings: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
            let text = body.dropFirst(key == "USLT" ? 4 : 1) // encoding, then USLT language
            guard var value = String(data: text, encoding: encodings[Int(code)]) else { return }
            if key == "TXXX" || key == "USLT" {
                guard let split = value.firstIndex(of: "\0") else { return }
                if key == "TXXX" {
                    key = value[..<split].uppercased()
                    guard key == "QRC" || key == "YRC" else { return }
                } else {
                    key = "LYRICS"
                }
                value = String(value[value.index(after: split)...])
            }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\0\u{feff}"))
            if value.utf8.count <= 2 * 1024 * 1024, !value.allSatisfy(\.isWhitespace) {
                fields[key] = value
            }
        }
        return fields
    }

    func mp3Changes(_ values: [(String, String)]) throws -> [Change] {
        let original = try id3Header()
        let tag = original ?? ID3(version: 3, flags: 0, length: 0)
        // Do not invalidate extended-header CRCs, restrictions, footers or tag-level unsynchronisation.
        guard tag.flags == 0 else { throw Failure.unsupported }
        let start = original?.end ?? 0
        if original == nil || start < size {
            let sync = try bytes(start, 4)
            guard sync[0] == 0xff, sync[1] & 0xe6 == 0xe2, sync[1] & 0x18 != 0x08,
                  sync[2] & 0xf0 != 0xf0, sync[2] & 0x0c != 0x0c else { throw Failure.invalidTag }
        }
        let names = tag.names
        var added = Data()
        var targets = Set<String>()
        for (key, value) in values {
            guard let name = names[key] else { throw Failure.invalidTag }
            targets.insert(name)
            if !value.isEmpty { added.append(tag.textFrame(name, value)) }
        }
        var removed: [Change] = []
        var length = tag.length + added.count
        var kept = 0
        try frames(in: tag) { id, range, _ in
            if targets.contains(id) {
                removed.append(Change(range))
                length -= range.count
            } else { kept += 1 }
        }
        if added.isEmpty && kept == 0 { return [Change(0..<start)] }
        guard length + 10 <= 64 * 1024 * 1024, kept + values.filter({ !$0.1.isEmpty }).count <= 4096 else {
            throw Failure.unsupported
        }
        var header = Data("ID3".utf8)
        header.append(contentsOf: [tag.version, 0, 0])
        header.append(ID3.encoded(length))
        header.append(added)
        return [Change(0..<(original == nil ? 0 : 10), header)] + removed
    }
}
