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
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    player.terminate()
                }
                .onDisappear { player.save() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        .commands { PlayerCommands(player: player) }

        MenuBarExtra(isInserted: Binding(get: { player.preferences.menuLyrics }, set: { enabled in
            if player.preferences.menuLyrics != enabled { player.preferences.menuLyrics = enabled }
        })) {
            MenuActions(player: player)
        } label: {
            MenuCaption(player: player)
        }
    }
}

private struct MenuCaption: View {
    let player: Player

    var body: some View {
        let index = player.clock.line
        Text(player.lyrics.indices.contains(index) ? player.lyrics[index].text : player.current?.title ?? "LyricsAdapter")
            .lineLimit(1)
    }
}

private struct MenuActions: View {
    let player: Player

    var body: some View {
        if let track = player.current {
            Text(track.title + " · " + track.artist)
            Button(player.playing ? "暂停" : "播放") { player.toggle() }
            Button("上一首") { player.step(-1) }
            Button("下一首") { player.step(1) }
        }
        Divider()
        Button("退出 LyricsAdapter") { NSApp.terminate(nil) }
    }
}

@MainActor
private struct PlayerCommands: Commands {
    @Bindable var player: Player

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { player.panel = .settings }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("导入文件…") { player.chooseFiles() }.keyboardShortcut("i")
            Button("导入文件夹…") { player.chooseFiles(directory: true) }
            Button("搜索音乐…") { player.panel = .music }.keyboardShortcut("f")
            Button("在线搜索…") { player.panel = .online }
            Button("命令面板…") { player.panel = .commands }.keyboardShortcut("k")
            Divider()
            ForEach(Library.allCases, id: \.self) { library in
                Button(library.rawValue) {
                    player.browse(.source(library))
                }
            }
        }
        CommandMenu("播放") {
            Button(player.playing ? "暂停" : "播放") { player.toggle() }.keyboardShortcut(.space, modifiers: [])
            Button("上一首") { player.step(-1) }.keyboardShortcut(.leftArrow)
            Button("下一首") { player.step(1) }.keyboardShortcut(.rightArrow)
            Divider()
            Button(player.focus ? "退出专注模式" : "进入专注模式") {
                player.focus.toggle()
                player.panel = nil
            }.keyboardShortcut(.return).disabled(player.current == nil)
            Button("定位到当前播放") { player.locate() }
            Button(player.preferences.list ? "切换到瀑布流" : "切换到旧版列表") {
                player.preferences.list.toggle()
                player.focus = false
            }
            Picker("播放模式", selection: $player.preferences.mode) {
                ForEach(PlayMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        CommandGroup(replacing: .help) {
            Button("来源、许可证与对应源码") { player.panel = .credits }
        }
        CommandGroup(after: .windowSize) {
            Button("竖屏") { NSApp.mainWindow?.setContentSize(NSSize(width: 385, height: 800)) }
            Button("横屏") { NSApp.mainWindow?.setContentSize(NSSize(width: 1200, height: 800)) }
        }
    }
}

LyricsAdapterApp.main()
