import SwiftUI

@MainActor
struct LyricsAdapterApp: App {
    @State private var player = Player()

    var body: some Scene {
        Window("LyricsAdapter", id: "player") {
            PlayerWindow()
                .environment(player)
                .preferredColorScheme(player.preferences.lightAppearance == true ? .light : .dark)
                .frame(minWidth: 360, minHeight: 600)
                .onAppear {
                    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
                    NSApp.activate(ignoringOtherApps: true)
                    L10n.currentLanguage = player.language
                    L10n.startMainMenuLocalizationObserver()
                    DispatchQueue.main.async { L10n.localizeMainMenu(language: player.language) }
                    player.installMenuBarLyrics()
                    DispatchQueue.main.async {
                        UpgradeHandoff.report(ready: player.profileReady)
                        guard player.profileReady else { return }
                        ElectronImport.offer(to: player)
                        AppUpdater.shared.checkInBackgroundIfNeeded()
                    }
                }
                .onDisappear { player.save() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        .commands { PlayerCommands(player: player) }
    }
}

private extension View {
    @ViewBuilder func optionalShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if let shortcut { keyboardShortcut(shortcut) }
        else { self }
    }
}

@MainActor
private struct PlayerCommands: Commands {
    @Bindable var player: Player

    private func tr(_ key: String) -> String { L10n.string(key, language: player.language) }
    private func key(_ action: ShortcutAction) -> KeyboardShortcut? {
        player.shortcuts.binding(for: action).keyboardShortcut
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if ElectronAssistant.current != nil {
                Button(L10n.resolvedLanguage(for: player.language) == .en
                    ? "Import from Electron…" : "从 Electron 导入账户和插件…") {
                    ElectronImport.offer(to: player, manual: true)
                }
            }
            if Bundle.main.object(forInfoDictionaryKey: "LARecoverySHA256") != nil {
                Button(L10n.resolvedLanguage(for: player.language) == .en
                    ? "Restore Electron player…" : "恢复 Electron 播放器…") {
                    do { try UpgradeHandoff.restore() }
                    catch { player.message = "无法启动恢复程序，请检查应用是否完整。" }
                }
            }
            Button(tr("menu.checkUpdates")) { AppUpdater.shared.checkForUpdates() }
                .disabled(!AppUpdater.shared.canCheckForUpdates || AppUpdater.shared.phase == .checking)
        }
        CommandGroup(replacing: .appSettings) {
            Button(tr("menu.settings")) { player.panel = .settings }
                .optionalShortcut(key(.gotoSettings))
        }
        CommandGroup(replacing: .newItem) {
            Button(tr("menu.importFiles")) { player.chooseFiles() }
                .optionalShortcut(key(.importMusic))
            Button(tr("menu.importFolder")) { player.chooseFiles(directory: true) }
            Button(tr("menu.searchMusic")) { player.panel = .music }
                .optionalShortcut(key(.focusSearch))
            Button(tr("menu.onlineSearch")) { player.panel = .online }
            Button(tr("menu.commandPalette")) { player.panel = .music }
                .optionalShortcut(key(.toggleCommandPalette))
            Divider()
            ForEach(player.visibleShelves, id: \.self) { shelf in
                if case let .source(library) = shelf {
                    Button(libraryTitle(library)) { player.browse(shelf) }
                } else {
                    Button(player.catalog.title(shelf)) { player.browse(shelf) }
                }
            }
        }
        CommandMenu(tr("menu.playback")) {
            Button(player.playing ? tr("menu.pause") : tr("menu.play")) { player.toggle() }
                .optionalShortcut(key(.playPause))
            Button(tr("menu.previous")) { player.step(-1) }
                .optionalShortcut(key(.skipBackward))
            Button(tr("menu.next")) { player.step(1) }
                .optionalShortcut(key(.skipForward))
            Divider()
            Button(player.focus ? tr("menu.exitFocus") : tr("menu.enterFocus")) {
                player.focus.toggle()
                player.panel = nil
            }
            .optionalShortcut(key(.toggleFocusMode))
            .disabled(player.current == nil)
            Button(tr("menu.locateCurrent")) { player.locate() }
            Button(player.preferences.list ? tr("menu.switchWall") : tr("menu.switchList")) {
                player.toggleLibraryLayout()
            }
            .optionalShortcut(key(.toggleLibraryLayout))
            Picker(tr("menu.playMode"), selection: $player.preferences.mode) {
                ForEach(PlayMode.allCases, id: \.self) { Text(modeTitle($0)).tag($0) }
            }
        }
        CommandGroup(replacing: .help) {
            Button(tr("menu.credits")) { player.panel = .credits }
        }
        CommandGroup(after: .windowSize) {
            Button(tr("menu.landscape")) { WindowPreset.apply(.landscape) }
            Button(tr("menu.portrait")) { WindowPreset.apply(.portrait) }
            Button(tr("shortcut.toggleWindowOrientation")) { WindowPreset.apply() }
                .optionalShortcut(key(.toggleWindowOrientation))
        }
    }

    private func libraryTitle(_ library: Library) -> String {
        switch library {
        case .local: tr("library.local")
        case .cloud: tr("library.cloud")
        case .online: tr("library.online")
        case .retired: library.rawValue
        }
    }

    private func modeTitle(_ mode: PlayMode) -> String {
        switch mode {
        case .order: tr("mode.order")
        case .shuffle: tr("mode.shuffle")
        case .repeatOne: tr("mode.repeatOne")
        }
    }
}

// Release smoke check only. A mismatched archive fails before extraction.
if CommandLine.arguments.dropFirst().first == "--verify-electron-assistant" {
    guard CommandLine.arguments.count == 3, let assistant = ElectronAssistant.current,
          let result = try? assistant.unpackAndRead(URL(fileURLWithPath: CommandLine.arguments[2]), verifyOnly: true),
          result.version == 1, result.plugins.isEmpty, result.cloud.isEmpty,
          result.drive == nil, result.tokens == nil, result.dav == nil else { exit(1) }
    exit(0)
}
LyricsAdapterApp.main()
