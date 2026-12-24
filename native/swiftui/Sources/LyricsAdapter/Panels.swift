import SwiftUI

struct PlayerPanel: View {
    @Environment(Player.self) private var player
    let panel: Panel
    let size: CGSize

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.24).onTapGesture { player.panel = nil }
            Group {
                switch panel {
                case .settings: PlayerSettings()
                case .online: OnlineSearchPanel()
                case .music, .commands: CommandPalette(mode: panel)
                case .credits: CreditsView()
                }
            }
            .scrollIndicators(.never)
            .frame(width: min(640, size.width - 36), height: min(560, size.height * 0.72))
            .playerGlass(radius: 22)
            .shadow(color: .black.opacity(0.26), radius: 24, y: 12)
            .padding(.top, size.height * 0.14)
        }
    }
}

private struct CommandPalette: View {
    @Environment(Player.self) private var player
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var selection = 0
    let mode: Panel

    private struct Action {
        let group: String
        let name: String
        let icon: String
        let shortcut: String
        let keepOpen: Bool
        let run: () -> Void

        init(_ group: String, _ name: String, _ icon: String, _ shortcut: String = "",
             keepOpen: Bool = false, run: @escaping () -> Void) {
            self.group = group
            self.name = name
            self.icon = icon
            self.shortcut = shortcut
            self.keepOpen = keepOpen
            self.run = run
        }
    }

    private var commands: [Action] {
        var items = [
            Action("页面", player.preferences.list ? "切换到瀑布流" : "切换到旧版列表",
                   player.preferences.list ? "square.grid.2x2" : "list.bullet") {
                player.preferences.list.toggle()
                player.focus = false
            },
            Action("曲库", "切换到本地", "internaldrive", "\(player.local.count)") { player.browse(.source(.local)) },
            Action("曲库", "切换到云端", "cloud", "\(player.catalog.cloud.tracks.count)") { player.browse(.source(.cloud)) },
            Action("曲库", "切换到在线", "network", "\(player.catalog.online.tracks.count)") { player.browse(.source(.online)) },
            Action("曲库", "在线搜索", "magnifyingglass") { player.panel = .online },
            Action("曲库", "导入文件", "plus.square.on.square", "⌘I") { player.chooseFiles() },
            Action("曲库", "导入文件夹", "folder.badge.plus") { player.chooseFiles(directory: true) }
        ]
        if player.canManage {
            items.append(Action("曲库", "选择多首歌曲", "checklist") {
                player.focus = false
                player.selecting = true
            })
        }
        if !player.tracks.isEmpty {
            items.append(Action("播放", "播放全部", "play.fill") { player.playAll(shuffle: false) })
            items.append(Action("播放", "随机播放", "shuffle") { player.playAll(shuffle: true) })
        }
        if player.current != nil {
            items += [
                Action("播放", "定位到当前播放", "scope") { player.locate() },
                Action("播放", player.focus ? "退出专注模式" : "进入专注模式", "viewfinder", "⌘↩") { player.focus.toggle() },
                Action("播放", "切换播放顺序", player.preferences.mode.symbol, "Tab", keepOpen: true) {
                    player.preferences.mode = player.preferences.mode.next
                },
                Action("播放", "静音切换", "speaker.slash", "M", keepOpen: true) { player.preferences.muted.toggle() },
            ]
        }
        items += [
            Action("设置", "设置", "gearshape", "⌘,") { player.panel = .settings },
            Action("设置", "关于", "info.circle") { player.panel = .credits }
        ]
        return items.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        let songs = mode == .music ? player.catalog.tracks(player.shelf).filter { $0.matches(query) } : []
        let actions = mode == .commands ? commands : []
        let count = songs.count + actions.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("模式", selection: Binding(get: { mode }, set: { player.panel = $0 })) {
                    Text("音乐库").tag(Panel.music)
                    Text("功能").tag(Panel.commands)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 116)
                Spacer()
                Text("⇥ 切换模式").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.top, 12)
            HStack(spacing: 12) {
                Image(systemName: mode == .music ? "magnifyingglass" : "bolt").foregroundStyle(.secondary)
                TextField(mode == .music ? "搜索歌曲、歌手或专辑" : "搜索功能", text: $query)
                    .font(.system(size: 18)).textFieldStyle(.plain).focused($searching)
                    .onSubmit { choose(selection, songs, actions) }
            }
            .padding(18)
            Divider()
            if count == 0 {
                ContentUnavailableView("没有匹配结果", systemImage: "magnifyingglass")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(0..<count, id: \.self) { index in
                                let section = mode == .music ? songs[index].library.rawValue : actions[index].group
                                if index == 0 || (mode == .music ? songs[index - 1].library.rawValue : actions[index - 1].group) != section {
                                    Text(section).font(.caption).foregroundStyle(.secondary)
                                        .padding(.horizontal, 9).frame(height: 25)
                                }
                                Button { choose(index, songs, actions) } label: {
                                    HStack(spacing: 12) {
                                        if mode == .music {
                                            let track = songs[index]
                                            Cover(track: track).frame(width: 30, height: 30)
                                                .clipShape(.rect(cornerRadius: 6))
                                            TrackLabel(track: track)
                                            Spacer()
                                        } else {
                                            let command = actions[index]
                                            Image(systemName: command.icon).frame(width: 30)
                                            Text(command.name)
                                            Spacer()
                                            Text(command.shortcut).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 10).frame(height: 42)
                                    .background(.white.opacity(selection == index ? 0.14 : 0),
                                                in: .rect(cornerRadius: 10))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).focusable(false)
                                .onHover { if $0 { selection = index } }
                                .id(index)
                            }
                        }
                        .padding(7)
                    }
                    .onChange(of: selection) { proxy.scrollTo(selection) }
                }
            }
        }
        .onAppear { searching = true }
        .onChange(of: mode) { query = ""; selection = 0; searching = true }
        .onChange(of: query) { selection = 0 }
        .onKeyPress(keys: [.downArrow, .upArrow]) { key in
            guard count > 0 else { return .ignored }
            selection = (selection + count + (key.key == .downArrow ? 1 : -1)) % count
            return .handled
        }
    }

    private func choose(_ index: Int, _ songs: [Track], _ actions: [Action]) {
        if songs.indices.contains(index) {
            let song = songs[index]
            if !player.tracks.contains(where: { $0.id == song.id }) {
                player.browse(.source(song.library))
                player.setFilter(GroupFilter())
            }
            player.panel = nil
            player.play(song)
        } else if actions.indices.contains(index) {
            let action = actions[index]
            if !action.keepOpen { player.panel = nil }
            action.run()
        }
    }
}

private struct PlayerSettings: View {
    @Environment(Player.self) private var player

    var body: some View {
        @Bindable var player = player
        return VStack(spacing: 0) {
            HStack {
                Text("设置").font(.title3.bold())
                Spacer()
                IconButton(symbol: "xmark", label: "关闭设置") { player.panel = nil }
            }.padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Toggle("菜单栏歌词", isOn: $player.preferences.menuLyrics)
                    Divider()
                    WebDAVSettingsView(onConnect: player.connectCloud)
                    Divider()
                    PluginSettingsView()
                    Divider()
                    NativeUpdatesView()
                    Divider()
                    Label("实验性功能", systemImage: "flask").font(.headline)
                    Toggle("播放栏展开动画", isOn: Binding(
                        get: { player.preferences.glassExpansion ?? true },
                        set: { player.preferences.glassExpansion = $0 }
                    ))
                    Toggle("动态流光背景", isOn: Binding(
                        get: { player.preferences.flowingBackdrop ?? false },
                        set: { player.preferences.flowingBackdrop = $0 }
                    ))
                    slider("专注模式背景不透明度", Binding(
                        get: { player.preferences.backdropOpacity ?? 1 },
                        set: { player.preferences.backdropOpacity = $0 }
                    ), 0...1, opacity: true)
                    if player.preferences.flowingBackdrop != true {
                        slider("Focus Mode 背景模糊", $player.preferences.blur, 40...80)
                    }
                    slider("Focus Mode 滚动歌词字号", $player.preferences.lyricSize, 24...40)
                    slider("滚动歌词行间距", $player.preferences.lineGap, 12...48)
                }
                .toggleStyle(.switch).padding(22)
            }
        }
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        opacity: Bool = false) -> some View {
        HStack {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text(opacity ? String(format: "%.2f", value.wrappedValue) : "\(Int(value.wrappedValue))px")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Slider(value: Binding(get: { value.wrappedValue }, set: { next in
                value.wrappedValue = opacity ? (next * 100).rounded() / 100 : next.rounded()
            }), in: range).labelsHidden().tint(.pink)
                .frame(maxWidth: 100).accessibilityLabel(label)
        }
    }
}
