// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import XCTest
@testable import LyricsAdapter

final class ShortcutsTests: XCTestCase {
    private func keyEvent(keyCode: UInt16, characters: String = "",
                          modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    func testWindowPresetsFitWorkAreaAndPreserveCenter() {
        let area = CGRect(x: 0, y: 30, width: 1728, height: 970)
        let original = CGRect(x: 100, y: 100, width: 1200, height: 800)
        let portrait = WindowPreset.toggled(from: original.size).frame(from: original, in: area)
        XCTAssertEqual(portrait, CGRect(x: 508, y: 100, width: 385, height: 800))
        XCTAssertEqual(WindowPreset.toggled(from: portrait.size).frame(from: portrait, in: area), original)
        let small = CGRect(x: -1024, y: 0, width: 1024, height: 768)
        XCTAssertEqual(WindowPreset.landscape.frame(from: portrait, in: small), small)
    }

    func testWindowAnimationKeepsCenterAndEasesAtBothEnds() {
        let wide = CGRect(x: 100, y: 100, width: 1200, height: 800)
        let narrow = CGRect(x: 508, y: 100, width: 385, height: 800)
        let frames = (0...40).map {
            WindowPreset.interpolatedFrame(from: wide, to: narrow, progress: Double($0) / 40)
        }
        XCTAssertEqual(frames.first, wide)
        XCTAssertEqual(frames.last, narrow)
        XCTAssertTrue(frames.allSatisfy { floor($0.midX) == 700 && $0.midY == 500 })
        let steps = zip(frames, frames.dropFirst()).map { $0.width - $1.width }
        XCTAssertTrue(steps.allSatisfy { $0 >= 0 })
        XCTAssertLessThan(steps[0], steps[20])
        XCTAssertLessThan(steps[39], steps[20])
        XCTAssertEqual(WindowPreset.interpolatedFrame(from: frames[10], to: wide, progress: 0), frames[10])
        XCTAssertEqual(WindowPreset.interpolatedFrame(from: frames[10], to: wide, progress: 1.1), wide)
    }

    func testDefaultBindingsAndDisplayStrings() {
        XCTAssertEqual(ShortcutAction.toggleLibraryLayout.defaultBinding.displayString, "⌘L")
        XCTAssertEqual(ShortcutAction.toggleWindowOrientation.defaultBinding.displayString, "⇧⌘O")
        XCTAssertEqual(ShortcutAction.toggleCommandPalette.defaultBinding.displayString, "⌘K")
        XCTAssertEqual(ShortcutAction.seekForward30s.defaultBinding.displayString, "⌥→")
        XCTAssertEqual(ShortcutAction.toggleFocusMode.defaultBinding.displayString, "⌘↩")
        XCTAssertEqual(ShortcutAction.playPause.defaultBinding.displayString, "Space")
        XCTAssertEqual(ShortcutAction.gotoSettings.defaultBinding.displayString, "⌘,")
        XCTAssertEqual(ShortcutAction.cyclePlaylists.defaultBinding.displayString, "⌘`")
        XCTAssertEqual(
            ShortcutBinding(key: "k", command: true, option: true, shift: true, control: true).displayString,
            "⌃⌥⇧⌘K"
        )

        let defaults = ShortcutAction.allCases.map(\.defaultBinding)
        XCTAssertEqual(Set(defaults).count, defaults.count)
    }

    func testKeyCodeAndNSEventMatching() throws {
        let space = try keyEvent(keyCode: 49, characters: " ", modifiers: [.numericPad])
        XCTAssertTrue(ShortcutAction.playPause.defaultBinding.matches(space))
        XCTAssertFalse(ShortcutAction.playPause.defaultBinding.matches(
            try keyEvent(keyCode: 49, characters: " ", modifiers: [.command])
        ))

        let optRight = try keyEvent(keyCode: 124, characters: "", modifiers: [.option, .capsLock])
        XCTAssertTrue(ShortcutAction.seekForward30s.defaultBinding.matches(optRight))
        XCTAssertFalse(ShortcutAction.seekForward5s.defaultBinding.matches(optRight))

        let cmdL = try keyEvent(keyCode: 37, characters: "l", modifiers: [.command])
        XCTAssertTrue(ShortcutAction.toggleLibraryLayout.defaultBinding.matches(cmdL))

        let cmdComma = try keyEvent(keyCode: 43, characters: ",", modifiers: [.command])
        XCTAssertTrue(ShortcutAction.gotoSettings.defaultBinding.matches(cmdComma))

        let cmdGrave = try keyEvent(keyCode: 50, characters: "`", modifiers: [.command])
        XCTAssertTrue(ShortcutAction.cyclePlaylists.defaultBinding.matches(cmdGrave))

        let cmdReturn = try keyEvent(keyCode: 36, characters: "\r", modifiers: [.command])
        XCTAssertTrue(ShortcutAction.toggleFocusMode.defaultBinding.matches(cmdReturn))

        let tab = try keyEvent(keyCode: 48, characters: "\t")
        XCTAssertTrue(ShortcutAction.togglePlaybackMode.defaultBinding.matches(tab))

        let muteFallback = try keyEvent(keyCode: 46, characters: "")
        XCTAssertTrue(ShortcutAction.toggleMute.defaultBinding.matches(muteFallback))

        let cmdK = try keyEvent(keyCode: 40, characters: "K", modifiers: [.command])
        XCTAssertTrue(ShortcutAction.toggleCommandPalette.defaultBinding.matches(cmdK))

        let cgFlags = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: true))
        cgFlags.type = .flagsChanged
        cgFlags.flags = .maskCommand
        let flagsEvent = try XCTUnwrap(NSEvent(cgEvent: cgFlags))
        XCTAssertFalse(ShortcutAction.toggleCommandPalette.defaultBinding.matches(flagsEvent))
        XCTAssertNil(ShortcutBinding.capture(from: flagsEvent))

        for ignored: UInt16 in [53, 51, 117, 55, 56, 58, 59] {
            XCTAssertNil(ShortcutBinding.capture(from: try keyEvent(keyCode: ignored)))
        }
        XCTAssertEqual(
            ShortcutBinding.capture(from: try keyEvent(keyCode: 3, characters: "F", modifiers: [.command, .shift])),
            ShortcutBinding(key: "f", command: true, shift: true)
        )
    }

    func testConflictDetection() {
        var prefs = ShortcutPreferences()
        XCTAssertEqual(
            prefs.conflict(for: ShortcutBinding(key: "k", command: true), excluding: .focusSearch),
            .toggleCommandPalette
        )
        XCTAssertNil(
            prefs.conflict(for: ShortcutBinding(key: "k", command: true), excluding: .toggleCommandPalette)
        )

        let custom = ShortcutBinding(key: "p", command: true, shift: true)
        prefs.set(custom, for: .importMusic)
        XCTAssertEqual(prefs.conflict(for: custom, excluding: .gotoSettings), .importMusic)
        XCTAssertNil(prefs.conflict(for: custom, excluding: .importMusic))
    }

    func testOverrideResetAndJSONPersistence() throws {
        var prefs = ShortcutPreferences()
        XCTAssertFalse(prefs.hasCustomBindings)

        let custom = ShortcutBinding(key: "l", command: true, option: true)
        prefs.set(custom, for: .toggleCommandPalette)
        XCTAssertTrue(prefs.hasCustomBindings)
        XCTAssertEqual(prefs.overrides["toggleCommandPalette"], custom)
        XCTAssertEqual(prefs.display(for: .toggleCommandPalette), "⌥⌘L")
        XCTAssertEqual(prefs.display(forActionID: "toggleCommandPalette"), "⌥⌘L")
        XCTAssertEqual(prefs.display(forActionID: "unknownAction"), "")

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(ShortcutPreferences.self, from: data)
        XCTAssertEqual(decoded, prefs)
        XCTAssertEqual(decoded.binding(for: .toggleCommandPalette), custom)

        // Setting back to default removes override entry.
        prefs.set(ShortcutAction.toggleCommandPalette.defaultBinding, for: .toggleCommandPalette)
        XCTAssertNil(prefs.overrides["toggleCommandPalette"])
        XCTAssertFalse(prefs.hasCustomBindings)

        // Multiple overrides with single reset and resetAll.
        prefs.set(custom, for: .toggleCommandPalette)
        prefs.set(ShortcutBinding(key: "j", command: true), for: .focusSearch)
        prefs.reset(.toggleCommandPalette)
        XCTAssertEqual(prefs.binding(for: .toggleCommandPalette), ShortcutAction.toggleCommandPalette.defaultBinding)
        XCTAssertTrue(prefs.hasCustomBindings)
        prefs.resetAll()
        XCTAssertFalse(prefs.hasCustomBindings)

        // Empty JSON and unknown future keys stay backward-compatible.
        let empty = try JSONDecoder().decode(ShortcutPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, ShortcutPreferences())

        let futureJSON = Data(#"{"overrides":{"futureAction":{"key":"x","command":true}}}"#.utf8)
        let future = try JSONDecoder().decode(ShortcutPreferences.self, from: futureJSON)
        XCTAssertEqual(future.overrides["futureAction"], ShortcutBinding(key: "x", command: true))
        XCTAssertFalse(future.hasCustomBindings)
    }

    func testActionMatchingAndAllowedSet() throws {
        var prefs = ShortcutPreferences()
        let cmdK = try keyEvent(keyCode: 40, characters: "k", modifiers: [.command])
        XCTAssertEqual(prefs.action(matching: cmdK), .toggleCommandPalette)
        XCTAssertNil(prefs.action(matching: cmdK, in: [.playPause, .toggleMute]))

        let optShiftP = ShortcutBinding(key: "p", option: true, shift: true)
        prefs.set(optShiftP, for: .playPause)
        let customEvent = try keyEvent(keyCode: 35, characters: "P", modifiers: [.option, .shift])
        XCTAssertEqual(prefs.action(matching: customEvent, in: [.playPause, .toggleMute]), .playPause)
        XCTAssertNil(prefs.action(matching: try keyEvent(keyCode: 49, characters: " ")))
    }

    func testKeyboardShortcutConversion() {
        for action in ShortcutAction.allCases {
            XCTAssertNotNil(action.defaultBinding.keyboardShortcut, "Missing KeyboardShortcut for \(action.rawValue)")
        }
        XCTAssertEqual(ShortcutAction.playPause.defaultBinding.keyboardShortcut?.modifiers, [])
        XCTAssertEqual(ShortcutAction.toggleCommandPalette.defaultBinding.keyboardShortcut?.modifiers, .command)
        XCTAssertEqual(ShortcutAction.seekForward30s.defaultBinding.keyboardShortcut?.modifiers, .option)
        XCTAssertEqual(ShortcutAction.gotoSettings.defaultBinding.keyboardShortcut?.key.character, ",")
        XCTAssertEqual(ShortcutAction.cyclePlaylists.defaultBinding.keyboardShortcut?.key.character, "`")
    }
}
