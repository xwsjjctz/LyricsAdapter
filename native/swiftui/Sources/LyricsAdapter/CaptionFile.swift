// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AVFoundation

struct CaptionChoice: Codable {
    var url: URL?
    var advanceMS = 0
}

struct CaptionFile {
    let source: String
    var lines: [LyricLine] = []
    var plain = ""
    private static let limit = 2_097_152

    func timeline(duration: Double) -> [LyricLine] {
        Lyrics.timeline(lines, plain: plain, duration: duration)
    }

    // Resolve the entire timeline outside the UI actor, including the plain
    // text fallback. A cancelled request must never publish the previous song.
    static func prepared(for track: Track, preferred: URL?) async -> (source: String, lines: [LyricLine]) {
        let result = await load(for: track, preferred: preferred)
        return (result.source, Task.isCancelled ? [] : result.timeline(duration: track.duration))
    }

    private static func words(_ fields: [String: String]) -> CaptionFile? {
        if let ttml = fields["TTML"] {
            let lines = TTML.parse(ttml)
            if !lines.isEmpty { return CaptionFile(source: "TTML", lines: lines) }
        }
        for key in ["QRC", "YRC"] {
            guard let value = fields[key] else { continue }
            let lines = Lyrics.wordLines(value, qrc: key == "QRC")
            if !lines.isEmpty { return CaptionFile(source: key, lines: lines) }
        }
        return nil
    }

    static func online(_ fields: [String: String], duration: Double) async -> (source: String, lines: [LyricLine]) {
        let raw = fields["LYRICS"] ?? ""
        let file = words(fields) ?? CaptionFile(source: raw.isEmpty ? "暂无歌词" : "在线歌词",
                                                lines: Lyrics.parse(raw), plain: raw)
        return (file.source, file.timeline(duration: duration))
    }

    private static func parse(_ url: URL) -> CaptionFile? {
        guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let count = info.fileSize, count <= limit,
              let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        let ext = url.pathExtension.lowercased()
        let lines: [LyricLine]
        switch ext {
        case "ttml": lines = TTML.parse(text)
        case "qrc", "yrc": lines = Lyrics.wordLines(text, qrc: ext == "qrc")
        default: lines = Lyrics.parse(text)
        }
        if !lines.isEmpty { return CaptionFile(source: url.lastPathComponent, lines: lines) }
        guard ext == "txt" || ext == "lrc" else { return nil }
        return CaptionFile(source: url.lastPathComponent, plain: text)
    }

    static func load(for track: Track, preferred: URL? = nil) async -> CaptionFile {
        guard track.url.isFileURL else { return CaptionFile(source: "暂无歌词") }
        if let preferred, let supplied = parse(preferred) { return supplied }
        let url = track.url
        for ext in ["ttml", "qrc", "yrc"] {
            if let sidecar = parse(url.deletingPathExtension().appendingPathExtension(ext)) { return sidecar }
        }
        let fields = await AudioTagEditor.fields(at: url)
        if let result = words(fields) { return result }
        var fallback = parse(url.deletingPathExtension().appendingPathExtension("lrc"))
        if let fallback, !fallback.lines.isEmpty { return fallback }
        for key in ["LYRICS", "LYRIC", "UNSYNCEDLYRICS", "SYNCEDLYRICS", "LRC", "UNSYNCHRONIZEDLYRICS",
                    "SYNCHRONIZEDLYRICS", "COMMENT", "DESCRIPTION"] {
            guard let value = fields[key] else { continue }
            let lines = Lyrics.parse(value)
            if !lines.isEmpty { return CaptionFile(source: key, lines: lines) }
            if fallback == nil, key != "COMMENT", key != "DESCRIPTION" { fallback = CaptionFile(source: key, plain: value) }
        }
        if let raw = try? await AVURLAsset(url: url).load(.lyrics),
           raw.utf8.count <= limit, !raw.isEmpty {
            let lines = Lyrics.parse(raw)
            if !lines.isEmpty { return CaptionFile(source: "内嵌歌词", lines: lines) }
            if fallback == nil { fallback = CaptionFile(source: "内嵌歌词", plain: raw) }
        }
        return fallback ?? CaptionFile(source: "暂无歌词")
    }
}
