// SPDX-License-Identifier: GPL-3.0-only

import Foundation

enum TTML {
    private final class Builder {
        let begin: TimeInterval
        let end: TimeInterval?
        var lastEnd: TimeInterval?
        var activeTime: TimeInterval
        var words: [LyricWord] = []
        var hasTiming = false
        var wordIndex: Int?
        var depth = 0
        var timedDepth: Int?
        var spanEnd: TimeInterval?
        var separator: Character?

        init(_ begin: TimeInterval, _ end: TimeInterval?) { self.begin = begin; self.end = end; activeTime = begin }

        func append(_ text: String) {
            for ch in text {
                if ch == "\u{1}" {
                    if !words.isEmpty { separator = "\n" }
                } else if ch.isWhitespace {
                    if !words.isEmpty && separator == nil { separator = " " }
                } else {
                    if let separator { words[words.count - 1].text.append(separator); self.separator = nil }
                    if wordIndex == nil { words.append(LyricWord(time: activeTime, text: "", end: spanEnd)); wordIndex = words.count - 1 }
                    if let wordIndex { words[wordIndex].text.append(ch) }
                }
            }
        }
        func startSpan(_ begin: TimeInterval?, _ end: TimeInterval?) {
            depth += 1
            guard timedDepth == nil, let begin else { return }
            timedDepth = depth
            hasTiming = true
            activeTime = begin; spanEnd = end; wordIndex = nil
        }
        func endSpan() {
            defer { depth -= 1 }
            guard timedDepth == depth else { return }
            timedDepth = nil
            activeTime = spanEnd ?? activeTime
            lastEnd = spanEnd
            spanEnd = nil; wordIndex = nil
        }
        func build() -> LyricLine? {
            guard !words.isEmpty else { return nil }
            let text = words.map(\.text).joined()
            guard hasTiming else { return LyricLine(id: 0, time: begin, text: text, words: []) }
            if let lineEnd = lastEnd ?? end, words.last?.end == nil, lineEnd >= activeTime {
                words[words.count - 1].end = lineEnd
            }
            return LyricLine(id: 0, time: begin, text: text, words: words)
        }
    }

    static func parse(_ text: String) -> [LyricLine] {
        guard text.utf8.count <= 2_097_152 else { return [] }
        let lower = text.lowercased()
        guard !lower.contains("<!doctype"), !lower.contains("<!entity") else { return [] }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.shouldProcessNamespaces = false
        let delegate = Delegate(); parser.delegate = delegate
        guard parser.parse(), !delegate.failed else { return [] }
        return delegate.lines.sorted { $0.time < $1.time }.enumerated().map { index, line in
            LyricLine(id: index, time: line.time, text: line.text, words: line.words)
        }
    }

    private static func time(_ raw: String?) -> TimeInterval? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.contains(":") {
            let p = s.split(separator: ":", omittingEmptySubsequences: false)
            guard p.count == 2 || p.count == 3, let sec = number(p.last!), sec < 60,
                  let min = number(p[p.count - 2]), min < 60, min == min.rounded() else { return nil }
            if p.count == 2 { return min * 60 + sec }
            guard let h = number(p[0]), h <= 9999, h == h.rounded() else { return nil }
            return h * 3600 + min * 60 + sec
        }
        if s.hasSuffix("ms"), let n = number(s.dropLast(2)) { return n / 1000 }
        if s.hasSuffix("s"), let n = number(s.dropLast()) { return n }
        return nil
    }
    private static func number(_ s: Substring) -> Double? {
        guard !s.isEmpty, s.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }),
              s.filter({ $0 == "." }).count <= 1, let v = Double(String(s)), v.isFinite else { return nil }
        return v
    }
    private static func auxiliary(_ attrs: [String: String]) -> Bool {
        let roles = (attrs["ttm:role"] ?? attrs["role"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        return roles.contains { $0 == "x-translation" || $0 == "x-roman" || $0 == "x-romanization" }
    }
    private static func local(_ name: String) -> String {
        String(name.split(separator: ":").last ?? name[...])
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var lines: [LyricLine] = []
        var failed = false
        private var inBody = false
        private var skipDepth = 0
        private var builder: Builder?
        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attrs: [String: String] = [:]) {
            if skipDepth > 0 || TTML.auxiliary(attrs) {
                skipDepth += 1
                return
            }
            let name = TTML.local(element)
            if name == "body" { inBody = true; return }
            guard inBody else { return }
            switch name {
            case "p":
                guard builder == nil, let begin = TTML.time(attrs["begin"]) else { skipDepth = 1; return }
                let end = TTML.time(attrs["end"])
                guard end.map({ $0 >= begin }) ?? (attrs["end"] == nil) else { return }
                builder = Builder(begin, end)
            case "span":
                builder?.startSpan(TTML.time(attrs["begin"]), TTML.time(attrs["end"]))
            case "br":
                builder?.append("\u{1}")
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                    qualifiedName: String?) {
            if skipDepth > 0 { skipDepth -= 1; return }
            switch TTML.local(element) {
            case "body": inBody = false
            case "span": builder?.endSpan()
            case "p":
                if let builder, let line = builder.build() {
                    guard lines.count < 20_000 else { failed = true; parser.abortParsing(); return }
                    lines.append(line)
                }
                builder = nil
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inBody, skipDepth == 0, let builder else { return }
            builder.append(string)
        }
        func parser(_ parser: XMLParser, parseErrorOccurred error: Error) { failed = true }
    }
}
