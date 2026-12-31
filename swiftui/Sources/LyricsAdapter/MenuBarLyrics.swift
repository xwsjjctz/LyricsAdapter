// SPDX-License-Identifier: GPL-3.0-only
// Adapted from systemLyricsState.ts, menuBarLyricsService.ts and addon.mm.
import AppKit
import StatusLyricsAppKit

/// One prepared line, not a second copy of the song's timeline. All positions
/// count composed characters, including spaces introduced by normalization.
struct MenuBarLine {
    struct Presentation: Equatable {
        let text: String
        let highlighted: Int
        let playing: Bool
    }

    private struct Word {
        let start: Double
        let end: Double
        let range: Range<Int>
    }

    private struct RowText {
        private(set) var value = ""
        private(set) var length = 0
        private var pendingSpace = false

        // Trimming a prefix means a trailing space belongs to the next word.
        mutating func append(_ string: String, limit: Int) {
            for character in string {
                if character.isWhitespace || character == "\u{feff}" {
                    pendingSpace = !value.isEmpty
                    continue
                }
                let units = character.utf16.count + (pendingSpace ? 1 : 0)
                guard length + units <= limit else { break }
                if pendingSpace { value.append(" ") }
                pendingSpace = false
                value.append(character)
                length += units
            }
        }
    }

    private let characters: [Character]
    private let start: Double
    private let end: Double
    private let words: [Word]
    private static let width = 24

    init(title: String, duration: TimeInterval, lines: [LyricLine], index: Int) {
        var text = RowText()
        if lines.indices.contains(index), !lines[index].estimated {
            text.append(lines[index].text, limit: 4096)
        }
        guard !text.value.isEmpty else {
            text.append(title, limit: 512)
            characters = Array(text.value.isEmpty ? "LyricsAdapter" : text.value)
            start = 0
            end = 0
            words = []
            return
        }
        characters = Array(text.value)
        let line = lines[index]
        start = line.time
        if index + 1 < lines.count, lines[index + 1].time > line.time {
            end = lines[index + 1].time
        } else if duration.isFinite, duration > line.time {
            end = duration
        } else {
            let span = index > 0 ? line.time - lines[index - 1].time : 0
            end = line.time + (span > 0 ? span : 5)
        }

        var prefix = RowText()
        var spans: [Word] = []
        var last = 0, utf16End = 0
        for token in line.words {
            let first = last
            prefix.append(token.text, limit: 4096)
            // A word boundary may split a composed character. Advance through
            // the complete line once, not one grapheme count per isolated token.
            while utf16End < prefix.length, last < characters.count {
                utf16End += characters[last].utf16.count
                last += 1
            }
            guard first < last else { continue }
            guard token.time.isFinite, let finish = token.end, finish.isFinite, finish >= token.time else {
                spans.removeAll()
                break
            }
            spans.append(Word(start: token.time, end: finish, range: first..<last))
            if last >= characters.count { break }
        }
        words = spans
    }

    /// A gap holds the cursor on the last sung character, not the first
    /// character of the next word. The two indices differ by one there.
    private func timing(at time: Double) -> (cursor: Int, completed: Int) {
        guard end > start, time.isFinite else { return (0, 0) }
        let count = characters.count
        if words.isEmpty {
            let progress = min(1, max(0, (time - start) / (end - start)))
            let completed = Int(Double(count) * progress)
            return (min(count - 1, completed), completed)
        }
        for word in words {
            if time < word.start {
                let completed = word.range.lowerBound
                return (max(0, completed - 1), completed)
            }
            if time < word.end {
                let progress = (time - word.start) / (word.end - word.start)
                let completed = min(count, word.range.lowerBound + Int(Double(word.range.count) * progress))
                return (min(count - 1, completed), completed)
            }
        }
        return (count - 1, count)
    }

    func presentation(at time: Double, playing: Bool) -> Presentation {
        let (cursor, completed) = timing(at: time)
        let offset = max(0, min(characters.count - Self.width, cursor - Self.width * 2 / 3))
        let visible = characters.dropFirst(offset).prefix(Self.width)
        return Presentation(text: String(visible), highlighted: min(visible.count, max(0, completed - offset)), playing: playing)
    }
}

/// App-scoped, independent of the main window's visibility and SwiftUI redraws.
@MainActor final class MenuBarLyrics {
    private static let autosaveName = "com.lyricsadapter.app.menu-bar-lyrics"
    private let item: NSStatusItem
    private let view: LALyricsStatusView
    private var line: MenuBarLine?
    private var lineIndex = -1
    private var sample: Double?
    private var last: MenuBarLine.Presentation?

    init?(player: Player) {
        let item = NSStatusBar.system.statusItem(withLength: 240)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return nil
        }
        self.item = item
        item.autosaveName = Self.autosaveName
        button.title = ""
        button.image = nil
        button.setAccessibilityLabel("菜单栏歌词")
        view = LALyricsStatusView(frame: button.bounds)
        view.autoresizingMask = [.width, .height]
        view.onAction = { [weak player] action in
            switch action {
            case .previous: player?.step(-1)
            case .togglePlay: player?.toggle()
            case .next: player?.step(1)
            @unknown default: break
            }
        }
        button.addSubview(view)
        button.setAccessibilityCustomActions([
            action("上一首", .previous), action("播放或暂停", .togglePlay), action("下一首", .next)
        ])
        update(player, force: true)
    }

    private func action(_ name: String, _ intent: LAStatusAction) -> NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: name) { [weak view] in
            guard let send = view?.onAction else { return false }
            send(intent)
            return true
        }
    }

    func update(_ player: Player, force: Bool = false) {
        let index = player.clock.line
        let time = player.clock.captionTime
        // Reuse the playback clock. Sample at 50 ms boundaries, but publish
        // track, line, pause, seek and asynchronously loaded lyrics immediately.
        let bucket = floor(time * 20)
        if force || index != lineIndex {
            lineIndex = index
            line = MenuBarLine(title: player.current?.title ?? "", duration: player.current?.duration ?? 0,
                               lines: player.lyrics, index: index)
        } else if sample == bucket { return }
        sample = bucket
        guard let next = line?.presentation(at: time, playing: player.playing), next != last else { return }
        if next.text != last?.text { item.button?.setAccessibilityValue(next.text) }
        view.update(text: next.text, highlighted: UInt(next.highlighted), playing: next.playing)
        last = next
    }

    func stop() {
        view.onAction = nil
        // AppKit deletes this default on removal. Restore it for the next launch.
        let key = "NSStatusItem Preferred Position \(Self.autosaveName)"
        let position = UserDefaults.standard.object(forKey: key)
        NSStatusBar.system.removeStatusItem(item)
        if let position { UserDefaults.standard.set(position, forKey: key) }
    }
}
