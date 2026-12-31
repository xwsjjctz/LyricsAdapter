// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

enum ShortcutScope: String, CaseIterable, Sendable {
    case player = "播放"
    case navigation = "导航"
    case global = "通用"

    var localizationKey: String {
        switch self {
        case .player: return "shortcut.scope.player"
        case .navigation: return "shortcut.scope.navigation"
        case .global: return "shortcut.scope.global"
        }
    }

    var title: String { title(for: L10n.currentLanguageSnapshot()) }

    func title(for language: AppLanguage) -> String {
        L10n.string(localizationKey, language: language)
    }
}

enum ShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case playPause
    case skipBackward
    case skipForward
    case seekBackward5s
    case seekForward5s
    case seekBackward30s
    case seekForward30s
    case volumeUp
    case volumeDown
    case volumeUp10
    case volumeDown10
    case toggleMute
    case togglePlaybackMode
    case toggleFocusMode
    case toggleLibraryLayout
    case toggleWindowOrientation
    case toggleCommandPalette
    case focusSearch
    case importMusic
    case gotoSettings
    case cyclePlaylists

    var id: String { rawValue }

    var title: String { title(for: L10n.currentLanguageSnapshot()) }

    func title(for language: AppLanguage) -> String {
        L10n.string("shortcut.\(rawValue)", language: language)
    }

    var scope: ShortcutScope {
        switch self {
        case .playPause, .skipBackward, .skipForward,
             .seekBackward5s, .seekForward5s, .seekBackward30s, .seekForward30s,
             .volumeUp, .volumeDown, .volumeUp10, .volumeDown10,
             .toggleMute, .togglePlaybackMode:
            return .player
        case .toggleFocusMode, .toggleLibraryLayout, .toggleWindowOrientation, .focusSearch, .gotoSettings, .cyclePlaylists:
            return .navigation
        case .toggleCommandPalette, .importMusic:
            return .global
        }
    }

    var defaultBinding: ShortcutBinding {
        switch self {
        case .playPause: return ShortcutBinding(key: "space")
        case .skipBackward: return ShortcutBinding(key: "left", command: true)
        case .skipForward: return ShortcutBinding(key: "right", command: true)
        case .seekBackward5s: return ShortcutBinding(key: "left")
        case .seekForward5s: return ShortcutBinding(key: "right")
        case .seekBackward30s: return ShortcutBinding(key: "left", option: true)
        case .seekForward30s: return ShortcutBinding(key: "right", option: true)
        case .volumeUp: return ShortcutBinding(key: "up")
        case .volumeDown: return ShortcutBinding(key: "down")
        case .volumeUp10: return ShortcutBinding(key: "up", option: true)
        case .volumeDown10: return ShortcutBinding(key: "down", option: true)
        case .toggleMute: return ShortcutBinding(key: "m")
        case .togglePlaybackMode: return ShortcutBinding(key: "tab")
        case .toggleFocusMode: return ShortcutBinding(key: "return", command: true)
        case .toggleLibraryLayout: return ShortcutBinding(key: "l", command: true)
        case .toggleWindowOrientation: return ShortcutBinding(key: "o", command: true, shift: true)
        case .toggleCommandPalette: return ShortcutBinding(key: "k", command: true)
        case .focusSearch: return ShortcutBinding(key: "f", command: true)
        case .importMusic: return ShortcutBinding(key: "i", command: true)
        case .gotoSettings: return ShortcutBinding(key: ",", command: true)
        case .cyclePlaylists: return ShortcutBinding(key: "grave", command: true)
        }
    }
}

struct ShortcutBinding: Codable, Equatable, Hashable, Sendable {
    var key: String
    var command: Bool
    var option: Bool
    var shift: Bool
    var control: Bool

    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    init(key: String, command: Bool = false, option: Bool = false,
         shift: Bool = false, control: Bool = false) {
        self.key = Self.normalizeKey(key)
        self.command = command
        self.option = option
        self.shift = shift
        self.control = control
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.key = Self.normalizeKey(try container.decode(String.self, forKey: .key))
        self.command = try container.decodeIfPresent(Bool.self, forKey: .command) ?? false
        self.option = try container.decodeIfPresent(Bool.self, forKey: .option) ?? false
        self.shift = try container.decodeIfPresent(Bool.self, forKey: .shift) ?? false
        self.control = try container.decodeIfPresent(Bool.self, forKey: .control) ?? false
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if option { flags.insert(.option) }
        if shift { flags.insert(.shift) }
        if control { flags.insert(.control) }
        return flags
    }

    var displayString: String {
        var result = ""
        if control { result += "⌃" }
        if option { result += "⌥" }
        if shift { result += "⇧" }
        if command { result += "⌘" }
        result += Self.displayKey(key)
        return result
    }

    var keyboardShortcut: KeyboardShortcut? {
        guard let equivalent = Self.keyEquivalent(for: key) else { return nil }
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if option { modifiers.insert(.option) }
        if shift { modifiers.insert(.shift) }
        if control { modifiers.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: modifiers)
    }

    func matches(keyCode: UInt16, charactersIgnoringModifiers: String?,
                 modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.intersection(Self.relevantModifiers) == modifierFlags else { return false }
        guard let token = Self.keyToken(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers
        ) else { return false }
        return token == key
    }

    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        return matches(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags
        )
    }

    static func capture(from event: NSEvent) -> ShortcutBinding? {
        guard event.type == .keyDown else { return nil }
        if ignoredKeyCodes.contains(event.keyCode) { return nil }
        guard let token = keyToken(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        ) else { return nil }
        let flags = event.modifierFlags.intersection(relevantModifiers)
        return ShortcutBinding(
            key: token,
            command: flags.contains(.command),
            option: flags.contains(.option),
            shift: flags.contains(.shift),
            control: flags.contains(.control)
        )
    }

    // Escape, Delete, ForwardDelete and bare modifier keyCodes.
    private static let ignoredKeyCodes: Set<UInt16> = [
        53, 51, 117,
        54, 55, 56, 57, 58, 59, 60, 61, 62, 63
    ]

    private static let specialKeyCodes: [UInt16: String] = [
        49: "space",
        48: "tab",
        36: "return",
        76: "return",
        50: "grave",
        123: "left",
        124: "right",
        125: "down",
        126: "up",
        43: ",",
        47: "."
    ]

    private static let ansiFallbackKeyCodes: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p",
        37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 44: "/", 45: "n", 46: "m"
    ]

    static func keyToken(keyCode: UInt16, charactersIgnoringModifiers: String?) -> String? {
        if let special = specialKeyCodes[keyCode] {
            return special
        }
        if let chars = charactersIgnoringModifiers, !chars.isEmpty {
            let normalized = normalizeKey(chars)
            if normalized.count == 1, let scalar = normalized.unicodeScalars.first,
               scalar.isASCII, scalar.value >= 0x21, scalar.value <= 0x7E {
                return normalized
            }
            if ["space", "tab", "return", "grave"].contains(normalized) {
                return normalized
            }
        }
        return ansiFallbackKeyCodes[keyCode]
    }

    private static func normalizeKey(_ raw: String) -> String {
        if raw == " " { return "space" }
        if raw == "\t" { return "tab" }
        if raw == "\r" || raw == "\n" { return "return" }
        if raw == "`" { return "grave" }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "", "spacebar": return lowered.isEmpty ? "" : "space"
        case "backquote": return "grave"
        case "enter": return "return"
        case "arrowleft": return "left"
        case "arrowright": return "right"
        case "arrowup": return "up"
        case "arrowdown": return "down"
        case "comma": return ","
        case "period": return "."
        case "`": return "grave"
        default: return lowered
        }
    }

    private static func displayKey(_ token: String) -> String {
        switch token {
        case "space": return "Space"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        case "return": return "↩"
        case "tab": return "⇥"
        case "grave": return "`"
        default: return token.uppercased()
        }
    }

    private static func keyEquivalent(for token: String) -> KeyEquivalent? {
        switch token {
        case "space": return .space
        case "tab": return .tab
        case "return": return .return
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "up": return .upArrow
        case "down": return .downArrow
        case "grave": return KeyEquivalent("`")
        default:
            guard token.count == 1, let character = token.first else { return nil }
            return KeyEquivalent(character)
        }
    }
}

struct ShortcutPreferences: Codable, Equatable, Sendable {
    var overrides: [String: ShortcutBinding] = [:]

    enum CodingKeys: String, CodingKey {
        case overrides
    }

    init(overrides: [String: ShortcutBinding] = [:]) {
        self.overrides = overrides
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.overrides = try container.decodeIfPresent([String: ShortcutBinding].self, forKey: .overrides) ?? [:]
    }

    func binding(for action: ShortcutAction) -> ShortcutBinding {
        overrides[action.rawValue] ?? action.defaultBinding
    }

    func display(for action: ShortcutAction) -> String {
        binding(for: action).displayString
    }

    func display(forActionID id: String) -> String {
        guard let action = ShortcutAction(rawValue: id) else { return "" }
        return display(for: action)
    }

    func conflict(for binding: ShortcutBinding, excluding action: ShortcutAction) -> ShortcutAction? {
        ShortcutAction.allCases.first { candidate in
            candidate != action && self.binding(for: candidate) == binding
        }
    }

    mutating func set(_ binding: ShortcutBinding, for action: ShortcutAction) {
        if binding == action.defaultBinding {
            overrides.removeValue(forKey: action.rawValue)
        } else {
            overrides[action.rawValue] = binding
        }
    }

    mutating func reset(_ action: ShortcutAction) {
        overrides.removeValue(forKey: action.rawValue)
    }

    mutating func resetAll() {
        overrides.removeAll()
    }

    var hasCustomBindings: Bool {
        ShortcutAction.allCases.contains { binding(for: $0) != $0.defaultBinding }
    }

    func action(matching event: NSEvent, in allowed: Set<ShortcutAction>? = nil) -> ShortcutAction? {
        guard event.type == .keyDown else { return nil }
        let candidates = allowed.map { set in ShortcutAction.allCases.filter { set.contains($0) } }
            ?? ShortcutAction.allCases
        return candidates.first { binding(for: $0).matches(event) }
    }
}

struct ShortcutSettingsView: View {
    @Binding var preferences: ShortcutPreferences
    var wide: Bool = false
    var language: AppLanguage = .system
    var onRecordingChanged: (Bool) -> Void

    @State private var recording: ShortcutAction?
    @State private var pendingConflict: PendingConflict?
    @State private var monitor: Any?

    private struct PendingConflict: Equatable {
        let action: ShortcutAction
        let binding: ShortcutBinding
        let existing: ShortcutAction
    }

    init(
        preferences: Binding<ShortcutPreferences>,
        wide: Bool = false,
        language: AppLanguage = .system,
        onRecordingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self._preferences = preferences
        self.wide = wide
        self.language = language
        self.onRecordingChanged = onRecordingChanged
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(L10n.string("shortcut.hint", language: language))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L10n.string("shortcut.resetAll", language: language)) {
                    stopRecording()
                    pendingConflict = nil
                    preferences.resetAll()
                }
                .controlSize(.small)
                .disabled(!preferences.hasCustomBindings)
            }

            if let conflict = pendingConflict {
                conflictBanner(conflict)
            }

            ForEach(ShortcutScope.allCases, id: \.self) { scope in
                let actions = ShortcutAction.allCases.filter { $0.scope == scope }
                VStack(alignment: .leading, spacing: 8) {
                    Text(scope.title(for: language))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if wide {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)
                            ],
                            spacing: 8
                        ) {
                            ForEach(actions) { action in
                                shortcutCard(for: action)
                            }
                        }
                    } else {
                        SettingsCard {
                            ForEach(actions) { action in
                                shortcutRow(for: action)
                            }
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func shortcutCard(for action: ShortcutAction) -> some View {
        let current = preferences.binding(for: action)
        let isCustom = current != action.defaultBinding
        let isRecording = recording == action
        let actionTitle = action.title(for: language)
        let label = isRecording ? L10n.string("shortcut.recording", language: language) : current.displayString

        return HStack(spacing: 6) {
            Text(actionTitle)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if isCustom {
                Button {
                    if pendingConflict?.action == action || pendingConflict?.existing == action {
                        pendingConflict = nil
                    }
                    preferences.reset(action)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.format("shortcut.resetSingle", language: language, actionTitle))
            }
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(action)
                }
            } label: {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 64, minHeight: 22)
                    .background(
                        isRecording ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08),
                        in: .rect(cornerRadius: 6)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(
                                isRecording ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.12),
                                lineWidth: 1
                            )
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                isRecording
                    ? L10n.format("shortcut.recordAccessibility", language: language, actionTitle)
                    : L10n.format("shortcut.editAccessibility", language: language, actionTitle, current.displayString)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 10))
    }

    private func shortcutRow(for action: ShortcutAction) -> some View {
        let current = preferences.binding(for: action)
        let isCustom = current != action.defaultBinding
        let isRecording = recording == action
        let actionTitle = action.title(for: language)
        let label = isRecording ? L10n.string("shortcut.recording", language: language) : current.displayString

        return HStack(spacing: 10) {
            Text(actionTitle)
                .font(.system(size: 13))
            Spacer(minLength: 8)
            if isCustom {
                Button {
                    if pendingConflict?.action == action || pendingConflict?.existing == action {
                        pendingConflict = nil
                    }
                    preferences.reset(action)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.format("shortcut.resetSingle", language: language, actionTitle))
            }
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(action)
                }
            } label: {
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 84, minHeight: 24)
                    .background(
                        isRecording ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08),
                        in: .rect(cornerRadius: 6)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(
                                isRecording ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.12),
                                lineWidth: 1
                            )
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                isRecording
                    ? L10n.format("shortcut.recordAccessibility", language: language, actionTitle)
                    : L10n.format("shortcut.editAccessibility", language: language, actionTitle, current.displayString)
            )
        }
    }

    private func conflictBanner(_ conflict: PendingConflict) -> some View {
        let canReplace = conflict.existing.defaultBinding != conflict.binding
            && preferences.conflict(for: conflict.existing.defaultBinding, excluding: conflict.existing) == nil
        let targetCurrent = preferences.binding(for: conflict.action)

        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(L10n.format(
                "shortcut.conflict",
                language: language,
                conflict.binding.displayString,
                conflict.existing.title(for: language)
            ))
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L10n.string("shortcut.swap", language: language)) {
                preferences.set(targetCurrent, for: conflict.existing)
                preferences.set(conflict.binding, for: conflict.action)
                pendingConflict = nil
            }
            .controlSize(.small)
            if canReplace {
                Button(L10n.string("shortcut.replace", language: language)) {
                    preferences.reset(conflict.existing)
                    preferences.set(conflict.binding, for: conflict.action)
                    pendingConflict = nil
                }
                .controlSize(.small)
            }
            Button(L10n.string("common.cancel", language: language)) {
                pendingConflict = nil
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
        }
    }

    private func startRecording(_ action: ShortcutAction) {
        pendingConflict = nil
        let wasRecording = recording != nil
        recording = action
        if !wasRecording {
            onRecordingChanged(true)
        }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleRecordedEvent(event) ? nil : event
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if recording != nil {
            recording = nil
            onRecordingChanged(false)
        }
    }

    private func handleRecordedEvent(_ event: NSEvent) -> Bool {
        guard let target = recording else { return false }
        if event.keyCode == 53 {
            stopRecording()
            return true
        }
        if let captured = ShortcutBinding.capture(from: event) {
            if let existing = preferences.conflict(for: captured, excluding: target) {
                pendingConflict = PendingConflict(action: target, binding: captured, existing: existing)
                stopRecording()
            } else {
                preferences.set(captured, for: target)
                pendingConflict = nil
                stopRecording()
            }
            return true
        }
        return true
    }
}
