// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation

/// Normalize iTunes keys to the same names used by the MP3 and FLAC readers.
/// Artwork stays in the lazy image loader, never in the text dictionary.
enum M4AMetadata {
    private static let names = [
        "©nam": "TITLE", "©ART": "ARTIST", "©alb": "ALBUM", "aART": "ALBUMARTIST",
        "©day": "DATE", "©gen": "GENRE", "©wrt": "COMPOSER", "©lyr": "LYRICS",
        "©cmt": "COMMENT", "©pub": "PUBLISHER", "cprt": "COPYRIGHT", "©too": "ENCODER",
        "sonm": "TITLESORT", "soar": "ARTISTSORT", "soal": "ALBUMSORT",
        "soaa": "ALBUMARTISTSORT", "soco": "COMPOSERSORT", "tmpo": "BPM"
    ]

    static func fields(at url: URL, includeLyrics: Bool) async -> [String: String] {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return [:] }
        var result: [String: String] = [:]
        for item in items {
            if Task.isCancelled { return [:] }
            guard let id = item.identifier?.rawValue, let slash = id.firstIndex(of: "/") else { continue }
            // FourCC identifiers encode © as the single Latin-1 byte %A9.
            let raw = String(id[id.index(after: slash)...]).replacingOccurrences(of: "%A9", with: "©")
            let atom = raw.removingPercentEncoding ?? raw
            guard atom != "covr" else { continue }
            if atom == "trkn" || atom == "disk" {
                guard let bytes = try? await item.load(.dataValue), bytes.count >= 6 else { continue }
                let prefix = atom == "trkn" ? "TRACK" : "DISC"
                let number = Int(bytes[2]) * 256 + Int(bytes[3])
                let total = Int(bytes[4]) * 256 + Int(bytes[5])
                if number > 0 { result[prefix + "NUMBER"] = String(number) }
                if total > 0 { result[prefix + "TOTAL"] = String(total) }
                continue
            }
            let key = names[atom] ?? atom.replacingOccurrences(of: "com.apple.iTunes.", with: "", options: .anchored).uppercased()
            if !includeLyrics && (key.contains("LYRIC") || ["TTML", "QRC", "YRC", "LRC"].contains(key)) { continue }
            guard let text = try? await item.load(.stringValue), text.utf8.count <= 2_097_152,
                  !text.allSatisfy(\.isWhitespace) else { continue }
            result[key] = text
        }
        return result
    }
}
