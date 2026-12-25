// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct PlayerPanel: View {
    @Environment(Player.self) private var player
    let panel: Panel
    let size: CGSize

    var body: some View {
        let maxHeight = min(560, size.height * 0.72)
        let palette = panel == .music || panel == .commands
        ZStack(alignment: .top) {
            Color.black.opacity(0.24).onTapGesture { player.panel = nil }
            Group {
                switch panel {
                case .settings: PlayerSettings(width: min(640, size.width - 32))
                case .online: OnlineSearchPanel()
                case .music, .commands: CommandPalette(mode: panel, maxHeight: maxHeight)
                case .credits: CreditsView()
                }
            }
            .scrollIndicators(.never)
            .frame(width: min(640, size.width - 32), height: palette ? nil : maxHeight)
            .playerGlass(radius: 22, style: .panel)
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
    let maxHeight: CGFloat

    private struct Action {
        let group: String
        let name: String
        let icon: String
        let shortcut: String
        let keepOpen: Bool
        let keywords: [String]
        let run: () -> Void

        init(_ group: String, _ name: String, _ icon: String, _ shortcut: String = "",
             keepOpen: Bool = false, keywords: [String] = [], run: @escaping () -> Void) {
            self.group = group
            self.name = name
            self.icon = icon
            self.shortcut = shortcut
            self.keepOpen = keepOpen
            self.keywords = keywords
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
        let light = player.preferences.lightAppearance == true
        items += [
            Action("外观", "黑白切换", light ? "moon.fill" : "sun.max", light ? "浅色" : "深色",
                   keepOpen: true, keywords: ["深色", "浅色", "白天", "夜间", "dark", "light", "theme", "night", "day"]) {
                player.preferences.lightAppearance = !light
                player.save()
            },
            Action("设置", "设置", "gearshape", "⌘,") { player.panel = .settings },
            Action("设置", "关于", "info.circle") { player.panel = .credits }
        ]
        return items.filter { item in
            query.isEmpty || item.name.localizedStandardContains(query)
                || item.keywords.contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        let songs = mode == .music ? player.catalog.tracks(player.shelf).filter { $0.matches(query) } : []
        let actions = mode == .commands ? commands : []
        let count = songs.count + actions.count
        let headers = mode == .music ? 1 : actions.indices.filter { $0 == 0 || actions[$0 - 1].group != actions[$0].group }.count
        let listHeight = count == 0 ? 56 : 12 + 28 * headers + 44 * count
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("模式", selection: Binding(get: { mode }, set: { player.panel = $0 })) {
                    Text("音乐库").tag(Panel.music)
                    Text("功能").tag(Panel.commands)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 116)
                Spacer()
                Text("⇥ 切换模式").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(height: 22).padding(.leading, 12).padding(.trailing, 16).padding(.top, 10)
            HStack(spacing: 10) {
                Image(systemName: mode == .music ? "magnifyingglass" : "bolt").foregroundStyle(.secondary)
                TextField(mode == .music ? "搜索歌曲、歌手或专辑" : "搜索功能", text: $query)
                    .font(.system(size: 17)).textFieldStyle(.plain).focused($searching)
                    .onSubmit { choose(selection, songs, actions) }
            }
            .padding(.horizontal, 18).frame(height: 52)
            .overlay(alignment: .bottom) { Divider() }
            if count == 0 {
                Text("没有匹配结果").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(0..<count, id: \.self) { index in
                                let section = mode == .music ? songs[index].library.rawValue : actions[index].group
                                if index == 0 || (mode == .music ? songs[index - 1].library.rawValue : actions[index - 1].group) != section {
                                    Text(section).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 16).frame(height: 28)
                                }
                                Button { choose(index, songs, actions) } label: {
                                    HStack(spacing: 10) {
                                        if mode == .music {
                                            let track = songs[index]
                                            Cover(track: track, pixels: 128).frame(width: 28, height: 28)
                                                .clipShape(.rect(cornerRadius: 6))
                                            TrackLabel(track: track)
                                            Spacer()
                                        } else {
                                            let command = actions[index]
                                            Image(systemName: command.icon).font(.system(size: 15))
                                                .foregroundStyle(.secondary).frame(width: 28, height: 28)
                                                .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 6))
                                            Text(command.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                            Spacer()
                                            Text(command.shortcut).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 10).frame(height: 40)
                                    .background(Color.accentColor.opacity(selection == index ? 0.22 : 0),
                                                in: .rect(cornerRadius: 8))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).focusable(false)
                                .onHover { if $0 { selection = index } }
                                .id(index)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onChange(of: selection) { proxy.scrollTo(selection) }
                }
            }
        }
        .frame(height: min(maxHeight, 84 + CGFloat(listHeight)), alignment: .top)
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

struct SettingsCard<Rows: View>: View {
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: rows()) { items in
                ForEach(items) { item in
                    if item.id != items.first?.id {
                        Color.primary.opacity(0.08).frame(height: 1).padding(.leading, 12)
                    }
                    item.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
        }
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 12))
    }
}

private struct PlayerSettings: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduced
    let width: CGFloat
    @State private var section = SettingsSection.general
    @State private var locked = false
    @State private var scrolled = false
    @State private var position = ScrollPosition(edge: .top)
    @State private var headings = [SettingsSection: CGFloat]()
    @State private var webdav = WebDAVSettings()

    var body: some View {
        @Bindable var player = player
        return VStack(spacing: 0) {
            SettingsHeader(width: width, selected: section, unsaved: webdav.hasDraft, select: select) {
                player.panel = nil
            }
            // Recreate just the header when removing its icons. AppKit
            // otherwise measures the previous intrinsic widths on this pass.
            .id(width < 520)
            .frame(width: width, height: 50)
            .overlay(alignment: .bottom) { if scrolled { Divider() } }
            // Keep all sections mounted: navigation must not discard a draft or
            // cancel a running connection, plugin installation or update check.
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    group(.general) {
                        SettingsCard {
                            HStack {
                                Text("菜单栏歌词")
                                Spacer()
                                Toggle("菜单栏歌词", isOn: $player.preferences.menuLyrics).labelsHidden()
                            }
                            Button { player.panel = .credits } label: {
                                HStack {
                                    Text("关于")
                                    Spacer()
                                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                                    Text("LyricsAdapter v\(version ?? "…")").foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            NativeUpdatesView()
                        }
                    }
                    group(.plugins) { PluginSettingsView() }
                    group(.cloud) { WebDAVSettingsView(settings: webdav, onConnect: player.connectCloud) }
                    group(.experimental) { focusSettings }
                }
                .font(.system(size: 13)).toggleStyle(.switch)
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 22)
                .coordinateSpace(name: "settingsContent")
            }
            .scrollPosition($position)
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating { locked = false }
            }
            .onScrollGeometryChange(for: CGPoint.self) { geometry in
                CGPoint(x: geometry.contentOffset.y, y: geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { _, metrics in
                scrolled = metrics.x >= 1
                if !locked || position.isPositionedByUser {
                    locked = false
                    section = SettingsSection.visible(at: metrics.x, bottom: metrics.y, headings: headings)
                }
            }
        }
    }

    private func group(_ id: SettingsSection, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(id.title).font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("settingsContent")).minY }) { top in
            headings[id] = top
            if locked && section == id { position.scrollTo(y: max(0, top - 12)) }
        }
    }

    private func select(_ id: SettingsSection) {
        section = id
        locked = true
        withAnimation(reduced ? nil : .easeInOut(duration: 0.25)) {
            position.scrollTo(y: max(0, (headings[id] ?? 0) - 12))
        }
    }

    private var focusSettings: some View {
        @Bindable var player = player
        return VStack(alignment: .leading, spacing: 10) {
            Text("专注模式").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            SettingsCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("播放栏展开动画")
                        Text("关闭后，专注模式改为从底部滑入和滑出。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Toggle("播放栏展开动画", isOn: Binding(
                        get: { player.preferences.glassExpansion ?? true },
                        set: { player.preferences.glassExpansion = $0 }
                    )).labelsHidden()
                }
                HStack {
                    Text("动态流光背景")
                    Spacer()
                    Toggle("动态流光背景", isOn: Binding(
                        get: { player.preferences.flowingBackdrop ?? false },
                        set: { player.preferences.flowingBackdrop = $0 }
                    )).labelsHidden()
                }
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
        }
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        opacity: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Slider(value: Binding(get: { value.wrappedValue }, set: { next in
                value.wrappedValue = opacity ? (next * 100).rounded() / 100 : next.rounded()
            }), in: range).labelsHidden().tint(Color.accentColor)
                .frame(width: 132).accessibilityLabel(label)
            Text(opacity ? String(format: "%.2f", value.wrappedValue) : "\(Int(value.wrappedValue))px")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}
