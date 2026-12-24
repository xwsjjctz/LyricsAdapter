// SPDX-License-Identifier: GPL-3.0-only
// RFC 9639: replace only TITLE, ARTIST and ALBUM in the Vorbis Comment block.
// Retain the vendor, original key spelling, order, duplicates and raw values of
// every other entry. PICTURE and other blocks are never decoded or re-rendered.
import Foundation

extension AudioTagEditor.Source {
    func flacChanges(_ values: [(String, String)]) throws -> [Change] {
        var cursor = try id3Header()?.end ?? 0
        guard try bytes(cursor, 4).elementsEqual("fLaC".utf8) else { throw Failure.invalidTag }
        cursor += 4
        var comments: Range<Int>?
        for index in 0..<256 {
            let header = try bytes(cursor, 4)
            let type = header[0] & 0x7f
            let length = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
            let next = cursor + 4 + length
            guard next <= size, next <= 64 * 1024 * 1024, type != 127,
                  index == 0 ? type == 0 && length == 34 : type != 0 else { throw Failure.invalidTag }
            if type == 4 {
                guard comments == nil, length <= 8 * 1024 * 1024 else { throw Failure.unsupported }
                comments = cursor..<next
            }
            if header[0] & 0x80 != 0 {
                if let comments {
                    let payload = try bytes(comments.lowerBound + 4, comments.count - 4)
                    let block = try commentBlock(payload, values, last: comments.upperBound == next)
                    guard next - comments.count + block.count <= 64 * 1024 * 1024 else { throw Failure.unsupported }
                    return [Change(comments, block)]
                }
                guard index < 255 else { throw Failure.unsupported }
                let block = try commentBlock(nil, values, last: true)
                guard next + block.count <= 64 * 1024 * 1024 else { throw Failure.unsupported }
                return [Change(cursor..<(cursor + 1), Data([type])), Change(next..<next, block)]
            }
            cursor = next
        }
        throw Failure.unsupported
    }

    private func commentBlock(_ original: Data?, _ values: [(String, String)], last: Bool) throws -> Data {
        var input = original ?? Data()
        func number() throws -> Int {
            guard input.count >= 4 else { throw Failure.invalidTag }
            defer { input = input.dropFirst(4) }
            return input.prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        }
        func entry() throws -> Data {
            let size = try number()
            guard input.count >= size else { throw Failure.invalidTag }
            defer { input = input.dropFirst(size) }
            return input.prefix(size)
        }
        func encoded(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
        }

        let vendor = try original == nil ? Data("LyricsAdapter".utf8) : entry()
        let count = try original == nil ? 0 : number()
        guard count <= 4096 else { throw Failure.unsupported }
        var fields = Data()
        var kept = 0
        let keys = Set(values.map(\.0))
        for _ in 0..<count {
            let raw = try entry()
            if let equal = raw.prefix(7).firstIndex(of: 0x3d),
               let key = String(data: raw[..<equal], encoding: .ascii), keys.contains(key.uppercased()) {
                continue
            }
            fields.append(encoded(raw.count))
            fields.append(raw)
            kept += 1
        }
        for (key, value) in values where !value.isEmpty {
            let raw = Data("\(key)=\(value)".utf8)
            fields.append(encoded(raw.count))
            fields.append(raw)
            kept += 1
        }
        let length = 8 + vendor.count + fields.count + input.count
        guard kept <= 4096, length <= 8 * 1024 * 1024 else { throw Failure.unsupported }
        var result = Data([last ? 0x84 : 4])
        result.append(contentsOf: encoded(length).reversed().dropFirst())
        result.append(encoded(vendor.count))
        result.append(vendor)
        result.append(encoded(kept))
        result.append(fields)
        result.append(input)
        return result
    }
}
