// SPDX-License-Identifier: GPL-3.0-only
// Port of legacy/electron/test/hooks/usePlayback.test.tsx and legacy/electron/test/e2e/electron.focus-memory.spec.ts
// (forward/backward lyric clicks). Read-only, opt-in real tracks replace WAV fixtures.
import AVFoundation
import Foundation
import MelismaKit
import XCTest
@testable import LyricsAdapter

final class PlaybackTests: XCTestCase {
    private func workspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor
    func testNewLibraryIsEmptyAndBadSessionIsNotOverwritten() throws {
        let folder = try workspace()
        let file = folder.appending(path: "session.json")
        let player = Player(sessionURL: file)
        XCTAssertNil(player.current)
        XCTAssertTrue(player.tracks.isEmpty)
        player.toggle()
        XCTAssertFalse(player.playing)
        player.terminate()
        let bad = Data("not a session".utf8)
        try bad.write(to: file)
        let protected = Player(sessionURL: file)
        XCTAssertNotNil(protected.message)
        protected.terminate()
        XCTAssertEqual(try Data(contentsOf: file), bad)
    }

    @MainActor
    func testMigratesLocalPositionWhenOldBrowserSourceHasRetired() throws {
        let dir = try workspace()
        let old = dir.appending(path: "old.json")
        let new = dir.appending(path: "new.json")
        let missing = dir.appending(path: "removed.m4a")
        let preferences = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences()))
        let original = try JSONSerialization.data(withJSONObject: [
            "local": [["title": "A", "artist": "B", "album": "", "duration": 187.0,
                       "url": missing.absoluteString]],
            "activeID": missing.path, "time": 12.345, "preferences": preferences,
            "library": "试听曲库", "shelf": ["source": ["_0": "试听曲库"]]
        ])
        try original.write(to: old)
        let player = Player(sessionURL: new, previousURL: old)
        XCTAssertNil(player.message)
        XCTAssertEqual(player.current?.id, missing.path)
        XCTAssertEqual(player.shelf, .source(.local))
        XCTAssertEqual(player.clock.time, 12.345, accuracy: 0.0001)
        XCTAssertFalse(player.playing)
        player.seek(8.5)
        player.terminate()
        XCTAssertEqual(try Data(contentsOf: old), original)
        let reopened = Player(sessionURL: new, previousURL: old)
        defer { reopened.terminate() }
        XCTAssertEqual(reopened.current?.id, missing.path)
        XCTAssertEqual(reopened.clock.time, 8.5, accuracy: 0.0001)
        XCTAssertFalse(reopened.playing)
    }

    @MainActor
    func testImportArtworkCaptionsPlaybackAndResume() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRICSADAPTER_AUDIO_DIR"], !path.isEmpty else {
            throw XCTSkip("Set LYRICSADAPTER_AUDIO_DIR to a read-only local music directory.")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let files = Importer.scan([dir]).files
        XCTAssertFalse(files.isEmpty)
        let folder = try workspace()
        let session = folder.appending(path: "session.json")
        let player = Player(sessionURL: session)
        player.preferences.muted = true
        defer { player.terminate() }
        player.add([dir])
        try await waitUntil { player.importStatus == nil }
        XCTAssertEqual(player.local.count, files.count)
        XCTAssertFalse(player.playing)
        XCTAssertTrue(Importer.scan([dir] + files, excluding: Set(player.local.map(\.id))).files.isEmpty)

        var lyricCount = 0, wordCount = 0, artworkCount = 0, qrcCount = 0
        var chosen: Track?
        var decoded = 0, mappedLines = 0, completeMetadata = 0
        let config = MelismaFocus.configuration(layout: FocusLayout(size: CGSize(width: 1200, height: 800)),
                                               preferences: player.preferences, reduceMotion: false)
        for song in player.local {
            try autoreleasepool {
                let file = try AVAudioFile(forReading: song.url)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
                try file.read(into: buffer, frameCount: buffer.frameCapacity)
                XCTAssertGreaterThan(buffer.frameLength, 0)
                if buffer.frameLength > 0 { decoded += 1 }
            }
            let captions = await CaptionFile.load(for: song)
            let lines = captions.timeline(duration: song.duration)
            if !lines.isEmpty { lyricCount += 1 }
            let metadata = await AudioTagEditor.fields(at: song.url)
            if let title = metadata["TITLE"] { XCTAssertTrue(title == song.title) }
            if let artist = metadata["ARTIST"] { XCTAssertTrue(artist == song.artist) }
            if let album = metadata["ALBUM"] { XCTAssertTrue(album == song.album) }
            if metadata["TITLE"] != nil && metadata["ARTIST"] != nil && metadata["ALBUM"] != nil {
                completeMetadata += 1
            }
            if song.url.pathExtension.lowercased() == "flac" {
                if metadata["QRC"] != nil { qrcCount += 1 }
                if FLACTags.picture(at: song.url) != nil { artworkCount += 1 }
            }
            if lines.contains(where: { !$0.words.isEmpty }) {
                wordCount += 1
                let document = MelismaFocus.document(lines, duration: song.duration)
                let cues = LyricsCueSheet(document: document, configuration: config)
                XCTAssertEqual(cues.groups.count, lines.count)
                for (i, group) in cues.sourceGroups.enumerated() {
                    let index = try XCTUnwrap(group.sourceID.flatMap(Int.init))
                    guard lines.indices.contains(index) else { return XCTFail("Unknown source line") }
                    XCTAssertEqual(try XCTUnwrap(cues.seekTime(forGroup: i)), lines[index].time, accuracy: 0.001)
                    mappedLines += 1
                }
                if chosen == nil && lines.count > 3 { chosen = song }
            }
            XCTAssertTrue(zip(lines, lines.dropFirst()).allSatisfy { $0.time <= $1.time })
            XCTAssertTrue(lines.allSatisfy { line in
                line.end > line.time && line.words.allSatisfy { ($0.end ?? 0) > $0.time }
            })
        }
        print("Local scan: \(files.count) audio, \(artworkCount) FLAC pictures, \(lyricCount) lyrics, \(qrcCount) QRC tags, \(wordCount) word-synced, \(mappedLines) mapped lines, \(decoded) decoded at start.")
        XCTAssertEqual(decoded, files.count)
        let placeholders = player.local.map {
            Track(url: $0.url, title: $0.url.deletingPathExtension().lastPathComponent, artist: "未知歌手",
                  album: "", duration: $0.duration)
        }
        let repaired = await Importer.metadataRepairs(in: placeholders)
        XCTAssertTrue(placeholders.map { repaired[$0] ?? $0 } == player.local)
        print("Local labels: \(completeMetadata) complete tag sets, \(repaired.count) restored from placeholders.")
        let track = try XCTUnwrap(chosen ?? player.local.first)
        player.play(track)
        try await waitUntil { player.playing && player.clock.time > 0.05 && !player.captionSource.isEmpty }
        player.seek(3.75)
        XCTAssertEqual(player.clock.time, 3.75, accuracy: 0.01)
        player.seek(8.5)
        XCTAssertFalse(player.clock.lastSeekWasLyricTap)
        XCTAssertEqual(player.clock.time, 8.5, accuracy: 0.01)
        if let first = player.lyrics.first,
           let future = player.lyrics.first(where: { $0.time > first.time + 6 && $0.time < track.duration - 1 }) {
            player.focus = true
            player.seekLyric(future)
            XCTAssertTrue(player.clock.lastSeekWasLyricTap)
            try await waitUntil { player.clock.time > future.time + 0.05 }
            player.seekLyric(first)
            XCTAssertTrue(player.clock.lastSeekWasLyricTap)
            XCTAssertEqual(player.clock.time, first.time, accuracy: 0.01)
            XCTAssertTrue(player.playing)
            player.focus = false
        }
        if player.local.count > 1 {
            player.step(1)
            XCTAssertEqual(player.clock.time, 0)
            player.play(track)
            try await waitUntil { player.playing && player.clock.time > 0.05 }
            XCTAssertEqual(player.current?.id, track.id)
            if chosen != nil {
                try await waitUntil { !player.lyrics.isEmpty }
                XCTAssertTrue(player.lyrics.contains { !$0.words.isEmpty })
            }
        }
        player.seek(8.5)
        player.pause()
        let position = player.clock.time
        XCTAssertEqual(position, 8.5, accuracy: 0.2)
        player.save()
        let snapshot = try Data(contentsOf: session)
        let restored = Player(sessionURL: folder.appending(path: "new.json"), previousURL: session)
        defer { restored.terminate() }
        XCTAssertEqual(restored.current?.id, track.id)
        XCTAssertEqual(restored.clock.time, position, accuracy: 0.01)
        XCTAssertFalse(restored.playing)
        restored.removeSelected(Set(restored.tracks.map(\.id)), from: .source(.local))
        XCTAssertNil(restored.current)
        XCTAssertTrue(restored.tracks.isEmpty)
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try Data(contentsOf: session), snapshot)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime - start < 90 else {
                XCTFail("Timed out waiting for import, captions or audio clock.")
                throw CocoaError(.fileReadUnknown)
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
}
