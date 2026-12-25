// SPDX-License-Identifier: GPL-3.0-only
// Native timing adapter for LyricsAdapter's lrcParser.ts and amllLyrics.ts.
import Foundation

struct LyricLine: Identifiable, Sendable {
    let id: Int
    let time: TimeInterval
    let text: String
    let words: [LyricWord]
    var end: TimeInterval = 0
    var estimated = false // Untimed text has a focus-only timeline, not system karaoke timing.
}

struct LyricWord: Sendable {
    let time: TimeInterval
    var text: String
    var end: TimeInterval?
}

enum Lyrics {
    static func index(at time: TimeInterval, in lines: [LyricLine]) -> Int {
        var low = 0, high = lines.count
        let position = milliseconds(time)
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= position { low = middle + 1 } else { high = middle }
        }
        return low - 1
    }

    private static func milliseconds(_ seconds: Double) -> Double {
        max(0, (seconds * 1000).rounded() / 1000)
    }

    /// Resolve every word once, not on each frame. Preserve real gaps, overlapping
    /// lines, equal start times and the last word's own end (not the next line).
    static func timeline(_ lines: [LyricLine], plain: String = "", duration: Double) -> [LyricLine] {
        var source = lines.filter { $0.time.isFinite && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if source.isEmpty {
            let texts = plain.split(whereSeparator: \.isNewline).compactMap { row -> String? in
                var value = row.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.prefixMatch(of: #/(?i)\[(ti|ar|al|by|offset|re|ve|length|sign):/#) != nil { return nil }
                if let stamp = value.prefixMatch(of: #/\[\d{1,2}:\d{2}(:\d{2})?(\.\d+)?\]/#) {
                    value.removeSubrange(stamp.range)
                }
                return value.isEmpty || value == "//" ? nil : value
            }
            guard !texts.isEmpty, texts.count <= 20_000 else { return [] }
            let interval = duration > 0 ? duration / Double(texts.count) : 4
            source = texts.enumerated().map {
                LyricLine(id: $0.offset, time: Double($0.offset) * interval, text: $0.element, words: [], estimated: true)
            }
        }
        source.sort { $0.time < $1.time }
        var next: Double?
        for i in source.indices.reversed() {
            let line = source[i]
            let start = milliseconds(line.time)
            if i + 1 < source.count, source[i+1].time > start { next = source[i+1].time }
            let fallback = next ?? (duration > start ? milliseconds(duration) : start + 4)
            var end = max(start + 0.001, fallback)
            var words: [LyricWord] = []
            var prefix = ""
            for j in line.words.indices {
                let word = line.words[j]
                guard !word.text.isEmpty, word.time.isFinite else { continue }
                let finish = word.end ?? (j + 1 < line.words.count ? line.words[j+1].time : fallback)
                let text = decode(word.text)
                // QRC stores separators as separate, zero-duration words.
                guard finish.isFinite, finish > word.time else {
                    if words.isEmpty { prefix += text } else { words[words.count - 1].text += text }
                    continue
                }
                let t = milliseconds(word.time)
                let wordEnd = max(t + 0.001, milliseconds(finish))
                end = max(end, wordEnd)
                words.append(LyricWord(time: t, text: prefix + text, end: wordEnd))
                prefix = ""
            }
            source[i] = LyricLine(id: i, time: start, text: decode(line.text), words: words,
                                  end: end, estimated: line.estimated)
        }
        return source
    }

    private static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        for m in text.matches(of: #/&#(x[0-9a-fA-F]{1,6}|\d{1,7});/#).reversed() {
            let hex = m.1.hasPrefix("x")
            if let number = UInt32(m.1.dropFirst(hex ? 1 : 0), radix: hex ? 16 : 10),
               let scalar = Unicode.Scalar(number) {
                result.replaceSubrange(m.range, with: String(scalar))
            }
        }
        for (key, value) in [("&apos;", "'"), ("&quot;", "\""), ("&nbsp;", " "),
                             ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
        }
        return result
    }

    /// QRC timestamps follow their word; YRC timestamps precede it. Don't use
    /// an XML attribute reader here: XML normalizes lyric newlines into spaces.
    static func wordLines(_ raw: String, qrc: Bool) -> [LyricLine] {
        var content = raw[...]
        if qrc, let start = raw.firstMatch(of: #/(?i)LyricContent\s*=\s*"/#) {
            let tail = raw[start.range.upperBound...]
            guard let end = tail.firstMatch(of: #/"\s*\/>/#) else { return [] }
            content = tail[..<end.range.lowerBound]
        }
        var lines: [LyricLine] = []
        var budget = 100_000
        for row in content.split(whereSeparator: \.isNewline) {
            let line = row.drop(while: \.isWhitespace)
            guard let header = line.prefixMatch(of: #/\[(\d{1,10}),\d{1,10}\]/#),
                  let ms = Double(header.1) else { continue }
            let body = line[header.range.upperBound...]
            let stamps = body.matches(of: #/\((\d{1,10}),(\d{1,10})(?:,\d{1,10})?\)/#)
            guard !stamps.isEmpty else { continue }
            budget -= stamps.count
            guard budget >= 0, lines.count < 20_000 else { return [] }
            var cursor = body.startIndex
            var words: [LyricWord] = []
            for i in stamps.indices {
                let m = stamps[i]
                guard let t = Double(m.1), let length = Double(m.2) else { continue }
                let until = i+1 < stamps.count ? stamps[i+1].range.lowerBound : body.endIndex
                let token = qrc ? body[cursor..<m.range.lowerBound] : body[m.range.upperBound..<until]
                cursor = m.range.upperBound
                words.append(LyricWord(time: t / 1000, text: String(token), end: (t + length) / 1000))
            }
            if qrc, cursor < body.endIndex, !words.isEmpty {
                words[words.count-1].text += String(body[cursor...])
            }
            guard words.contains(where: { !$0.text.isEmpty && ($0.end ?? 0) > $0.time }) else { continue }
            lines.append(LyricLine(id: lines.count, time: ms / 1000, text: words.map(\.text).joined(), words: words))
        }
        return lines
    }

    private static func seconds(_ stamp: Substring) -> Double {
        stamp.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }

    static func parse(_ text: String) -> [LyricLine] {
        let rows = text.replacingOccurrences(of: "\u{feff}", with: "").split(whereSeparator: \.isNewline)
        let tag = #/\[(\d{1,4}:\d{1,2}(?::\d{1,2})?(?:\.\d+)?)\]/#
        let wordTag = #/<(\d{1,4}:\d{1,2}(?::\d{1,2})?(?:\.\d+)?)>/#
        let offset = text.firstMatch(of: #/(?i)\[offset:\s*([+-]?\d{1,9})\]/#)
        let shift = (offset.flatMap { Double($0.1) } ?? 0) / 1000
        var result: [LyricLine] = []
        var wordBudget = 100_000
        for row in rows {
            var body = row.drop(while: \.isWhitespace)
            var times: [Double] = []
            while let match = body.prefixMatch(of: tag) {
                guard times.count < 64 else { return [] }
                times.append(seconds(match.1))
                body = body[match.range.upperBound...].drop(while: \.isWhitespace)
            }
            guard let first = times.first else { continue }
            var cursor = body.startIndex
            var time = first
            var words: [LyricWord] = []
            for match in body.matches(of: wordTag) {
                if cursor < match.range.lowerBound {
                    words.append(LyricWord(time: time, text: String(body[cursor..<match.range.lowerBound])))
                }
                cursor = match.range.upperBound
                time = seconds(match.1)
            }
            if cursor != body.startIndex { words.append(LyricWord(time: time, text: String(body[cursor...]))) }
            let plain = words.isEmpty ? String(body) : words.map(\.text).joined()
            guard !plain.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            wordBudget -= times.count * words.count
            guard wordBudget >= 0, result.count + times.count <= 20_000 else { return [] }
            for start in times {
                let delta = start - first - shift
                let shifted = words.map { LyricWord(time: max(0, $0.time + delta), text: $0.text) }
                result.append(LyricLine(id: result.count, time: max(0, start - shift), text: plain, words: shifted))
            }
        }
        return result
    }
}
