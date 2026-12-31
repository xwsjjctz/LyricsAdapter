// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct M4AAudio: Hashable, Sendable {
    var codec = ""
    var rate = 0
    var bits = 0
    var channels = 0
    var tags: [String: String] = [:]

    var quality: String {
        if codec == "AAC" { return codec }
        guard codec == "ALAC" else { return "" }
        return rate > 48_000 ? "Hi-Res Lossless" : "Lossless"
    }

    var format: String {
        var parts = [codec]
        if bits > 0 { parts.append("\(bits) bit") }
        if rate > 0 { parts.append("\((Double(rate) / 1000).formatted()) kHz") }
        if channels > 0 { parts.append("\(channels) ch") }
        return parts.joined(separator: " · ")
    }
}

// One offset walker for local files and authenticated range playback. A
// top-level mdat is skipped by its declared size, including 64-bit atoms.
struct M4AProbe {
    private var offset: Int64 = 0
    private var remaining = 12
    let size: Int64
    init(size: Int64) { self.size = size }

    enum Step { case read(Range<Int64>), movie(M4AMovie), stop }
    mutating func next(_ bytes: Data, at start: Int64) -> Step {
        while remaining > 0, size - offset >= 8 {
            let need = min(16, size - offset)
            let relative = offset - start
            guard relative >= 0, relative <= Int64(bytes.count) - need else {
                return .read(offset..<(offset + need))
            }
            let i = Int(relative)
            guard let box = M4ABox.header(bytes, at: i, available: size - offset),
                  offset != 0 || box.name == "ftyp" else { return .stop }
            if box.name == "moov" {
                guard box.length <= 8 * 1024 * 1024 else { return .stop }
                guard box.length >= 16 else { return .stop }
                if box.length > Int64(bytes.count) - relative {
                    return .read(offset..<(offset + box.length))
                }
                return .movie(M4AMovie(bytes.subdata(in: i..<(i + Int(box.length)))))
            }
            offset += box.length
            remaining -= 1
        }
        return .stop
    }

    static func local(_ url: URL) throws -> M4AMovie? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try local(file)
    }

    static func local(_ file: FileHandle) throws -> M4AMovie? {
        let count = try file.seekToEnd()
        guard let size = Int64(exactly: count), size >= 8 else { return nil }
        var probe = M4AProbe(size: size)
        var range: Range<Int64> = 0..<min(4096, size)
        while !Task.isCancelled {
            try file.seek(toOffset: UInt64(range.lowerBound))
            guard let bytes = try file.read(upToCount: range.count), bytes.count == range.count else { return nil }
            switch probe.next(bytes, at: range.lowerBound) {
            case .read(let next): range = next
            case .movie(let result): return result
            case .stop: return nil
            }
        }
        return nil
    }
}

private extension Data {
    func number(_ at: Int, _ count: Int) -> UInt64 {
        self[at..<(at + count)].reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

private struct M4ABox {
    let name: String
    let start: Int
    let end: Int
    static func header(_ bytes: Data, at i: Int, available: Int64) -> (name: String, length: Int64, skip: Int)? {
        guard available >= 8, i >= 0, bytes.count - i >= 8 else { return nil }
        var size = bytes.number(i, 4)
        let skip = size == 1 ? 16 : 8
        guard available >= skip, bytes.count - i >= skip else { return nil }
        if size == 1 { size = bytes.number(i + 8, 8) }
        else if size == 0 { size = UInt64(available) }
        guard size >= skip, size <= available,
              let name = String(data: bytes.subdata(in: i+4..<i+8), encoding: .isoLatin1) else { return nil }
        return (name, Int64(size), skip)
    }
}

struct M4AMovie: Sendable {
    var audio = M4AAudio()
    var lyrics: [String: String] = [:]
    var cover: Data?

    private static let names = [
        "©nam":"TITLE", "©ART":"ARTIST", "©alb":"ALBUM", "aART":"ALBUMARTIST",
        "©day":"DATE", "©gen":"GENRE", "©wrt":"COMPOSER", "©lyr":"LYRICS",
        "cprt":"COPYRIGHT", "trkn":"TRACK", "disk":"DISC", "tmpo":"BPM",
        "cnID":"CNID", "atID":"ATID", "plID":"PLID", "sfID":"SFID", "geID":"GEID",
        "cmID":"CMID", "ISRC":"ISRC"
    ]
    static let lyricKeys = ["TTML", "QRC", "YRC", "LRC", "SYNCEDLYRICS", "LYRICS", "LYRIC", "UNSYNCEDLYRICS"]
    static func normalized(_ name: String) -> String {
        let key = name.replacingOccurrences(of: "com.apple.iTunes.", with: "", options: [.anchored, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch key {
        case "APPLE MUSIC TTML", "APPLE_MUSIC_TTML", "TTMLLYRICS": return "TTML"
        case "SYNCHRONIZEDLYRICS": return "SYNCEDLYRICS"
        case "UNSYNCHRONIZEDLYRICS": return "UNSYNCEDLYRICS"
        default: return key
        }
    }

    init(_ data: Data) {
        var budget = 4096
        func children(_ parent: M4ABox, skip: Int = 0) -> [M4ABox] {
            var i = parent.start + skip
            var boxes: [M4ABox] = []
            while budget > 0, let next = M4ABox.header(data, at: i, available: Int64(parent.end - i)) {
                budget -= 1
                let end = i + Int(next.length)
                boxes.append(M4ABox(name: next.name, start: i + next.skip, end: end))
                i = end
            }
            return boxes
        }
        func path(_ parent: M4ABox, _ keys: String...) -> [M4ABox] {
            keys.reduce([parent]) { parents, key in
                parents.flatMap { children($0, skip: $0.name == "meta" ? 4 : 0) }.filter { $0.name == key }
            }
        }
        guard let movie = path(M4ABox(name: "", start: 0, end: data.count), "moov").first else { return }
        for box in path(movie, "trak", "mdia", "minf", "stbl", "stsd").flatMap({ children($0, skip: 8) }) {
            let p = box.start
            guard box.name == "alac" || box.name == "mp4a", box.end - p >= 28 else { continue }
            audio.codec = box.name == "alac" ? "ALAC" : "AAC"
            audio.rate = Int(data.number(p + 24, 2))
            audio.channels = Int(data.number(p + 16, 2))
            let skip = data[p+9] == 1 ? 44 : data[p+9] == 2 ? 64 : 28
            let nested = M4ABox(name: "", start: p + skip, end: box.end)
            if box.name == "alac", let config = (path(nested, "alac") + path(nested, "wave", "alac")).first,
               config.end - config.start >= 28 {
                let c = config.start + 4
                audio.bits = Int(data[c+5])
                audio.channels = Int(data[c+9])
                audio.rate = Int(data.number(c + 20, 4))
            }
            if !(8000...768000).contains(audio.rate) { audio.rate = 0 }
            if !(1...32).contains(audio.channels) { audio.channels = 0 }
            if ![16,20,24,32].contains(audio.bits) { audio.bits = 0 }
            break
        }
        let lists = path(movie, "udta", "meta", "ilst") + path(movie, "meta", "ilst")
        var remaining = 4 * 1024 * 1024
        for item in lists.flatMap({ children($0) }) {
            let entries = children(item)
            guard let value = entries.first(where: { $0.name == "data" }), value.end - value.start > 8 else { continue }
            let start = value.start + 8, count = value.end - start
            if item.name == "covr" {
                if cover == nil, count <= 4 * 1024 * 1024,
                   data[start..<value.end].starts(with: [255,216,255]) || data[start..<value.end].starts(with: [137,80,78,71]) {
                    cover = data.subdata(in: start..<value.end)
                }
                continue
            }
            var field = Self.names[item.name]
            if item.name == "----", let name = entries.first(where: { $0.name == "name" }),
               (5...260).contains(name.end - name.start),
               let key = String(data: data.subdata(in: name.start+4..<name.end), encoding: .utf8) {
                field = Self.normalized(key)
            }
            guard let key = field else { continue }
            let lyric = Self.lyricKeys.contains(key)
            guard lyric || Self.names.values.contains(key), count <= (lyric ? 2097152 : 4096), count <= remaining else { continue }
            remaining -= count
            let type = data.number(value.start, 4)
            if ["disk","trkn"].contains(item.name), count >= 6 {
                let n = data.number(start+2, 2), total = data.number(start+4, 2)
                audio.tags[key] = total > 0 ? "\(n)/\(total)" : String(n)
            } else if !lyric, [0,21,22].contains(type), count <= 8 {
                audio.tags[key] = String(data.number(start, count))
            } else if type == 1 || type == 2 {
                let raw = data.subdata(in: start..<value.end)
                let encoding: String.Encoding = type == 1 ? .utf8 : raw.starts(with: [255,254]) ? .utf16LittleEndian : .utf16BigEndian
                guard let text = String(data: raw, encoding: encoding)?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}\0")),
                      !text.isEmpty else { continue }
                if lyric { lyrics[key] = text } else { audio.tags[key] = text }
            }
        }
    }
}
