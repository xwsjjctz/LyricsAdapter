// SPDX-License-Identifier: GPL-3.0-only
// Electron-aligned command palette semantics adapted from
// src/components/palette/usePaletteItems.ts and src/hooks/useGlobalSearch.ts.
import SwiftUI

struct CommandPaletteView: View {
    static let defaultShortcutGlyphs: [String: String] = [
        "importMusic": "⌘I",
        "toggleFocusMode": "⌘↩",
        "togglePlaybackMode": "Tab",
        "toggleMute": "M",
        "gotoSettings": "⌘,"
    ]

    private static let baseLibraryLimit = 6
    private static let baseOnlineLimit = 8
    private static let moreStep = 20
    private static let onlineDebounceMilliseconds = 220

    @Environment(Player.self) private var player
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var selection = 0
    @State private var morePages = 0
    @State private var onlineHits: [OnlineHit] = []
    @State private var onlineLoading = false
    @State private var onlineHasMore = false
    @State private var onlineShownQuery = ""
    @State private var addedKeys: Set<String> = []
    @State private var addedEntries: [RemoteSong] = []

    let mode: Panel
    let maxHeight: CGFloat
    let shortcutLabel: (String) -> String

    init(mode: Panel, maxHeight: CGFloat,
         shortcutLabel: @escaping (String) -> String = { CommandPaletteView.defaultShortcutGlyphs[$0] ?? $0 }) {
        self.mode = mode
        self.maxHeight = maxHeight
        self.shortcutLabel = shortcutLabel
    }

    private struct OnlineHit: Identifiable, Sendable {
        let key: String
        let plugin: PluginInfo
        let song: PluginSong
        var id: String { key }
    }

    private struct OnlineRequestKey: Equatable {
        let active: Bool
        let query: String
        let limit: Int
    }

    private struct PaletteAction {
        let id: String
        let group: String
        let name: String
        let icon: String
        let detail: String
        let keepOpen: Bool
        let keywords: [String]
        let run: () -> Void

        init(_ id: String, _ group: String, _ name: String, _ icon: String, _ detail: String = "",
             keepOpen: Bool = false, keywords: [String] = [], run: @escaping () -> Void) {
            self.id = id
            self.group = group
            self.name = name
            self.icon = icon
            self.detail = detail
            self.keepOpen = keepOpen
            self.keywords = keywords
            self.run = run
        }
    }

    private struct PaletteRow: Identifiable {
        enum Content {
            case source(icon: String, name: String, count: String)
            case playlist(Shelf)
            case track(Track)
            case online(OnlineHit, added: Bool, add: () -> Void, download: (PluginQuality) -> Void)
            case showMore
            case command(icon: String, name: String, detail: String)
        }

        let id: String
        let section: String
        let keepOpen: Bool
        let content: Content
        let run: () -> Void
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var libraryLimit: Int { Self.baseLibraryLimit + morePages * Self.moreStep }
    private var onlineLimit: Int { Self.baseOnlineLimit + morePages * Self.moreStep }

    private var onlineRequestKey: OnlineRequestKey {
        OnlineRequestKey(active: mode == .music && !trimmedQuery.isEmpty,
                         query: trimmedQuery,
                         limit: onlineLimit)
    }

    private func tr(_ key: String, fallback: String) -> String {
        let value = L10n.string(key, language: player.language)
        return value == key ? fallback : value
    }

    private func sourceActions(group: String) -> [PaletteAction] {
        [
            PaletteAction("source.local", group, tr("palette.command.switchToLocal", fallback: "切换到本地"),
                          "internaldrive", "\(player.local.count)", keywords: ["local", "本地"]) {
                player.browse(.source(.local))
            },
            PaletteAction("source.online", group, tr("palette.command.switchToOnline", fallback: "切换到在线"),
                          "clock.arrow.circlepath", "\(player.catalog.online.tracks.count)", keywords: ["online", "recent", "在线"]) {
                player.browse(.source(.online))
            }
        ]
    }

    private var manageTitle: String {
        tr("palette.command.managePlaylists", fallback: "管理歌单显示")
    }

    private var commands: [PaletteAction] {
        let pageGroup = tr("palette.group.pages", fallback: "页面")
        let libraryGroup = tr("palette.group.library", fallback: "曲库")
        let playbackGroup = tr("palette.group.playback", fallback: "播放")
        let appearanceGroup = tr("palette.group.appearance", fallback: "外观")
        let settingsGroup = tr("palette.group.settings", fallback: "设置")

        var items = [
            PaletteAction("view.toggleList", pageGroup,
                          player.preferences.list
                              ? tr("menu.switchWall", fallback: "切换到瀑布流")
                              : tr("menu.switchList", fallback: "切换到旧版列表"),
                          player.preferences.list ? "square.grid.2x2" : "list.bullet",
                          keywords: ["list", "wall", "grid", "列表", "瀑布流"]) {
                player.preferences.list.toggle()
                player.focus = false
            }
        ]
        items += sourceActions(group: libraryGroup)
        items += [
            PaletteAction("playlist.manage", libraryGroup, manageTitle, "eye", "›", keepOpen: true,
                          keywords: ["playlist", "hide", "show", "隐藏", "显示", "歌单"]) {
                player.panel = .managePlaylists
            },
            PaletteAction("library.onlineSearch", libraryGroup,
                          tr("menu.onlineSearch", fallback: "在线搜索"), "magnifyingglass",
                          keywords: ["search", "online", "搜索"]) { player.panel = .online },
            PaletteAction("library.importFiles", libraryGroup,
                          tr("menu.importFiles", fallback: "导入文件"), "plus.rectangle.on.rectangle",
                          shortcutLabel("importMusic"), keywords: ["import", "add", "files", "导入"]) {
                player.chooseFiles()
            },
            PaletteAction("library.importFolder", libraryGroup,
                          tr("menu.importFolder", fallback: "导入文件夹"), "folder.badge.plus",
                          keywords: ["import", "folder", "文件夹"]) { player.chooseFiles(directory: true) }
        ]
        if player.canManage {
            items.append(PaletteAction("library.select", libraryGroup,
                                       tr("library.selectMultiple", fallback: "选择多首歌曲"), "checklist",
                                       keywords: ["select", "batch", "多选"]) {
                player.focus = false
                player.selecting = true
            })
        }
        if !player.tracks.isEmpty {
            items.append(PaletteAction("playback.playAll", playbackGroup,
                                       tr("library.playAll", fallback: "播放全部"), "play.fill",
                                       keywords: ["play", "all", "播放"]) { player.playAll(shuffle: false) })
            items.append(PaletteAction("playback.shuffle", playbackGroup,
                                       tr("library.shuffleAll", fallback: "随机播放"), "shuffle",
                                       keywords: ["shuffle", "random", "随机"]) { player.playAll(shuffle: true) })
        }
        if player.current != nil {
            items += [
                PaletteAction("playback.locate", playbackGroup,
                              tr("menu.locateCurrent", fallback: "定位到当前播放"), "location.fill",
                              keywords: ["locate", "current", "定位"]) { player.locate() },
                PaletteAction("playback.focus", playbackGroup,
                              player.focus
                                  ? tr("menu.exitFocus", fallback: "退出专注模式")
                                  : tr("menu.enterFocus", fallback: "进入专注模式"),
                              "arrow.up.left.and.arrow.down.right", shortcutLabel("toggleFocusMode"),
                              keywords: ["focus", "lyrics", "immersive", "专注", "歌词"]) {
                    player.focus.toggle()
                },
                PaletteAction("playback.mode", playbackGroup,
                              tr("palette.command.togglePlayMode", fallback: "切换播放顺序"),
                              "repeat",
                              shortcutLabel("togglePlaybackMode"), keepOpen: true,
                              keywords: ["repeat", "shuffle", "mode", "顺序", "循环"]) {
                    player.preferences.mode = player.preferences.mode.next
                },
                PaletteAction("playback.mute", playbackGroup,
                              tr("palette.command.toggleMute", fallback: "静音切换"), "speaker.slash",
                              shortcutLabel("toggleMute"), keepOpen: true,
                              keywords: ["mute", "volume", "静音", "音量"]) {
                    player.preferences.muted.toggle()
                }
            ]
        }
        let light = player.preferences.lightAppearance == true
        items += [
            PaletteAction("appearance.theme", appearanceGroup,
                          tr("settings.appearance.toggle", fallback: "黑白切换"),
                          light ? "moon" : "sun.max",
                          light ? tr("settings.appearance.light", fallback: "浅色")
                                : tr("settings.appearance.dark", fallback: "深色"),
                          keepOpen: true,
                          keywords: ["深色", "浅色", "白天", "夜间", "dark", "light", "theme", "night", "day"]) {
                player.preferences.lightAppearance = !light
                player.save()
            },
            PaletteAction("settings.open", settingsGroup,
                          tr("settings.title", fallback: "设置"), "gearshape", shortcutLabel("gotoSettings"),
                          keywords: ["settings", "preferences", "general", "设置", "偏好", "通用"]) { player.panel = .settings },
            PaletteAction("settings.about", settingsGroup,
                          tr("settings.about", fallback: "关于"), "info.circle",
                          keywords: ["about", "credits", "关于"]) { player.panel = .credits }
        ]
        guard !trimmedQuery.isEmpty else { return items }
        return items.filter { item in
            item.name.localizedStandardContains(trimmedQuery)
                || item.keywords.contains { $0.localizedStandardContains(trimmedQuery) }
        }
    }

    private var rows: [PaletteRow] {
        if mode == .managePlaylists {
            return player.catalog.playlistShelves.compactMap { shelf in
                let name = player.catalog.title(shelf)
                guard trimmedQuery.isEmpty || Self.playlistMatches(name, query: trimmedQuery) else { return nil }
                let hidden = player.preferences.hiddenPlaylists?.contains(shelf) == true
                let detail = hidden ? tr("palette.state.hidden", fallback: "已隐藏")
                                    : tr("palette.state.shown", fallback: "显示中")
                return PaletteRow(id: "visibility:\(shelf)", section: manageTitle, keepOpen: true,
                                  content: .command(icon: hidden ? "eye.slash" : "eye", name: name, detail: detail)) {
                    player.togglePlaylistVisibility(shelf)
                }
            }
        }
        if mode == .commands {
            return commands.map { action in
                PaletteRow(id: "command:\(action.id)", section: action.group, keepOpen: action.keepOpen,
                           content: .command(icon: action.icon, name: action.name, detail: action.detail),
                           run: action.run)
            }
        }

        let librarySection = tr("palette.section.library", fallback: "音乐库")
        let playlistSection = tr("palette.section.playlists", fallback: "歌单")
        let localSection = tr("library.local", fallback: "本地")
        let cloudSection = tr("library.cloud", fallback: "云端")
        let onlineSection = tr("palette.section.online", fallback: "在线音乐")

        let query = trimmedQuery
        let playlistMatches = player.visiblePlaylistShelves.filter {
            query.isEmpty || Self.playlistMatches(player.catalog.title($0), query: query)
        }
        func playlistRow(_ shelf: Shelf) -> PaletteRow {
            PaletteRow(id: "playlist:\(shelf)", section: playlistSection, keepOpen: false,
                       content: .playlist(shelf)) { player.browse(shelf) }
        }
        if query.isEmpty {
            let sources = sourceActions(group: librarySection).map { action in
                PaletteRow(id: action.id, section: librarySection, keepOpen: false,
                           content: .source(icon: action.icon, name: action.name, count: action.detail),
                           run: action.run)
            }
            return sources + playlistMatches.map(playlistRow)
        }
        let localMatches = player.catalog.local.filter { $0.matches(query) }
        let cloudMatches = player.catalog.cloudShelves.flatMap { shelf in
            player.catalog.tracks(shelf).filter { $0.matches(query) }.map { (shelf, $0) }
        }

        let localShown = Array(localMatches.prefix(libraryLimit))
        let cloudShown = Array(cloudMatches.prefix(libraryLimit))
        let playlistShown = Array(playlistMatches.prefix(libraryLimit))

        var result: [PaletteRow] = []
        result += localShown.map { track in
            PaletteRow(id: "local:\(track.id)", section: localSection, keepOpen: false,
                       content: .track(track)) {
                playLibraryTrack(track)
            }
        }
        result += cloudShown.map { shelf, track in
            PaletteRow(id: "cloud:\(shelf):\(track.id)", section: cloudSection, keepOpen: false,
                       content: .track(track)) {
                playLibraryTrack(track, shelf: shelf)
            }
        }
        result += playlistShown.map(playlistRow)
        result += onlineHits.map { hit in
            PaletteRow(id: "online:\(hit.key)", section: onlineSection, keepOpen: false,
                       content: .online(hit, added: addedKeys.contains(hit.key),
                                        add: { addOnlineSong(hit) },
                                        download: { quality in downloadOnlineSong(hit, quality: quality) })) {
                playOnlineSong(hit)
            }
        }

        let hasMore = localMatches.count > localShown.count
            || cloudMatches.count > cloudShown.count
            || playlistMatches.count > playlistShown.count
            || onlineHasMore
        if let last = result.last, hasMore, !onlineLoading {
            result.append(PaletteRow(id: "show-more", section: last.section, keepOpen: true,
                                     content: .showMore) {
                morePages += 1
            })
        }
        return result
    }

    var body: some View {
        let items = rows
        let onlineSection = tr("palette.section.online", fallback: "在线音乐")
        let showOnlineSpinnerRow = mode == .music && !trimmedQuery.isEmpty && onlineLoading && onlineHits.isEmpty
        let headers = items.indices.filter { $0 == 0 || items[$0 - 1].section != items[$0].section }.count
        let extraOnlineHeader = showOnlineSpinnerRow && !items.contains { $0.section == onlineSection } ? 1 : 0
        let listHeight: Int
        if items.isEmpty && !showOnlineSpinnerRow {
            listHeight = 56
        } else {
            listHeight = 12 + 28 * (headers + extraOnlineHeader) + 44 * items.count + (showOnlineSpinnerRow ? 36 : 0)
        }

        return VStack(alignment: .leading, spacing: 0) {
            header
            searchField
            if items.isEmpty && !showOnlineSpinnerRow {
                Text(tr("palette.noResults", fallback: "没有匹配结果")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultList(items: items, onlineSection: onlineSection, showOnlineSpinnerRow: showOnlineSpinnerRow)
            }
        }
        .frame(height: min(maxHeight, 84 + CGFloat(listHeight)), alignment: .top)
        .onAppear { searching = true }
        .onChange(of: mode) {
            query = ""
            morePages = 0
            selection = 0
            resetOnlineState()
            searching = true
        }
        .onChange(of: query) {
            morePages = 0
            selection = 0
        }
        .task(id: onlineRequestKey) {
            await performOnlineSearch(onlineRequestKey)
        }
        .onKeyPress(keys: [.downArrow, .upArrow]) { key in
            guard !items.isEmpty else { return .ignored }
            let count = items.count
            selection = (selection + count + (key.key == .downArrow ? 1 : -1)) % count
            return .handled
        }
    }

    private var header: some View {
        HStack {
            if mode == .managePlaylists {
                Button { player.panel = .commands } label: {
                    Label(tr("palette.commands", fallback: "功能"), systemImage: "chevron.left")
                }
                .buttonStyle(.plain).focusable(false)
                Spacer()
                Text("Esc").font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                PaletteModeControl(labels: [tr("palette.library", fallback: "音乐库"), tr("palette.commands", fallback: "功能")],
                                   selected: mode == .music ? 0 : 1) { player.panel = $0 == 0 ? .music : .commands }
                    .fixedSize()
                    .accessibilityLabel(tr("palette.modeLabel", fallback: "搜索模式"))
                Spacer()
                Text(tr("palette.switchMode", fallback: "⇥ 切换模式")).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .frame(height: 22).padding(.leading, 12).padding(.trailing, 16).padding(.top, 10)
    }

    private var searchPrompt: String {
        switch mode {
        case .managePlaylists: tr("palette.searchPlaylists", fallback: "搜索歌单")
        case .music: tr("palette.searchAll", fallback: "搜索歌曲、歌手、专辑或歌单")
        default: tr("palette.searchCommands", fallback: "搜索功能")
        }
    }

    private var searchField: some View {
        let isEnglish = L10n.resolvedLanguage(for: player.language) == .en
        return HStack(spacing: 10) {
            Image(playerSymbol: mode == .commands ? "bolt" : "magnifyingglass", size: 16, weight: .medium)
                .foregroundStyle(.secondary).frame(width: 20, height: 20)
            TextField(searchPrompt, text: $query)
                .font(.system(size: 17)).textFieldStyle(.plain).focused($searching)
                .onSubmit {
                    let currentRows = rows
                    if currentRows.indices.contains(selection) {
                        activate(currentRows[selection])
                    }
                }
            if mode == .music && !trimmedQuery.isEmpty && onlineLoading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(isEnglish ? "Searching online music" : "正在搜索在线音乐")
            }
        }
        .padding(.horizontal, 18).frame(height: 52)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func resultList(items: [PaletteRow], onlineSection: String, showOnlineSpinnerRow: Bool) -> some View {
        let isEnglish = L10n.resolvedLanguage(for: player.language) == .en
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, row in
                        if index == 0 || items[index - 1].section != row.section {
                            sectionHeader(row.section, loading: row.section == onlineSection && onlineLoading)
                        }
                        rowButton(row, index: index)
                            .id(row.id)
                    }
                    if showOnlineSpinnerRow {
                        if !items.contains(where: { $0.section == onlineSection }) {
                            sectionHeader(onlineSection, loading: true)
                        }
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(isEnglish ? "Searching online music…" : "正在搜索在线音乐…")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 16).frame(height: 36)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: selection) {
                guard items.indices.contains(selection) else { return }
                proxy.scrollTo(items[selection].id)
            }
        }
    }

    private func sectionHeader(_ title: String, loading: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            if loading {
                ProgressView().controlSize(.mini)
            }
            Spacer()
        }
        .padding(.horizontal, 16).frame(height: 28)
    }

    @ViewBuilder
    private func rowButton(_ row: PaletteRow, index: Int) -> some View {
        let isSelected = selection == index
        switch row.content {
        case let .online(hit, added, add, download):
            HStack(spacing: 6) {
                Button { activate(row) } label: {
                    HStack(spacing: 10) {
                        onlineCover(hit.song.coverURL)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(hit.song.songname)
                                .font(.system(size: 13, weight: .medium)).frame(height: 17)
                            Text(Self.onlineSubtitle(hit))
                                .font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 15)
                        }
                        .lineLimit(1)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)

                Button(action: add) {
                    Image(playerSymbol: added ? "checkmark" : "plus", size: 13, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityLabel(
                    L10n.resolvedLanguage(for: player.language) == .en
                        ? (added ? "Added to Online Library" : "Add to Online Library")
                        : (added ? "已添加到在线曲库" : "添加到在线曲库")
                )
            }
            .padding(.horizontal, 10).frame(height: 40)
            .background(Color.accentColor.opacity(isSelected ? 0.22 : 0), in: .rect(cornerRadius: 10))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .contentShape(Rectangle())
            .onHover { if $0 { selection = index } }
            .contextMenu {
                let isEnglish = L10n.resolvedLanguage(for: player.language) == .en
                Button(isEnglish ? "Download Standard (128k)" : "下载标准音质 (128k)") { download(.k128) }
                Button(isEnglish ? "Download High (320k)" : "下载高品质 (320k)") { download(.k320) }
                Button(isEnglish ? "Download Lossless (FLAC)" : "下载无损音质 (FLAC)") { download(.flac) }
            }

        default:
            Button { activate(row) } label: {
                rowContent(row.content)
                    .padding(.horizontal, 10).frame(height: 40)
                    .background(Color.accentColor.opacity(isSelected ? 0.22 : 0), in: .rect(cornerRadius: 10))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .onHover { if $0 { selection = index } }
        }
    }

    @ViewBuilder
    private func rowContent(_ content: PaletteRow.Content) -> some View {
        HStack(spacing: 10) {
            switch content {
            case let .source(icon, name, count):
                iconBadge(icon)
                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                Text(count).font(.system(size: 11)).foregroundStyle(.tertiary)
            case let .playlist(shelf):
                ShelfArtwork(shelf: shelf).frame(width: 28, height: 28).clipShape(.rect(cornerRadius: 6, style: .continuous))
                Text(player.catalog.title(shelf)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                Text("\(player.catalog.count(shelf))").font(.system(size: 11)).foregroundStyle(.tertiary)
            case let .track(track):
                Cover(track: track, pixels: 128).frame(width: 28, height: 28)
                    .clipShape(.rect(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text(track.title).font(.system(size: 13, weight: .medium)).frame(height: 17)
                    let subtitle = [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 15)
                    }
                }
                .lineLimit(1)
                Spacer()
            case .showMore:
                iconBadge("chevron.down")
                Text(tr("palette.showMore", fallback: "显示更多")).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
            case let .command(icon, name, detail):
                iconBadge(icon)
                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                if !detail.isEmpty {
                    if Int(detail) != nil {
                        Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary)
                    } else {
                        Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).frame(height: 18)
                            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 5))
                    }
                }
            case .online:
                EmptyView()
            }
        }
    }

    private func iconBadge(_ symbol: String) -> some View {
        Image(playerSymbol: symbol, size: 15)
            .foregroundStyle(.secondary).frame(width: 28, height: 28)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 6, style: .continuous))
    }

    private func onlineCover(_ url: URL?) -> some View {
        RemoteCover(url: url).frame(width: 28, height: 28).clipShape(.rect(cornerRadius: 6, style: .continuous))
    }

    private func activate(_ row: PaletteRow) {
        if !row.keepOpen { player.panel = nil }
        row.run()
    }

    private func playLibraryTrack(_ track: Track, shelf: Shelf = .source(.local)) {
        if player.shelf != shelf || !player.tracks.contains(where: { $0.id == track.id }) {
            player.browse(shelf)
            player.setFilter(GroupFilter())
        }
        player.panel = nil
        player.play(track)
    }

    private func playOnlineSong(_ hit: OnlineHit) {
        let list = RemotePlaylist.online([hit.song], from: hit.plugin.id)
        guard let track = list.tracks.first else { return }
        player.showRemote(list, library: .online)
        player.play(track)
    }

    private func addOnlineSong(_ hit: OnlineHit) {
        guard !addedKeys.contains(hit.key), let entry = Self.remoteSong(for: hit) else { return }
        addedKeys.insert(hit.key)
        addedEntries.append(entry)
        // Preserve the open palette and focus state because showRemote also browses to the online shelf.
        let activePanel = player.panel
        let wasFocused = player.focus
        player.showRemote(RemotePlaylist(addedEntries), library: .online)
        player.panel = activePanel
        player.focus = wasFocused
    }

    private func downloadOnlineSong(_ hit: OnlineHit, quality: PluginQuality) {
        let list = RemotePlaylist.online([hit.song], from: hit.plugin.id)
        guard let track = list.tracks.first else { return }
        player.showRemote(list, library: .online)
        player.download(track, quality: quality)
    }

    private func resetOnlineState() {
        onlineHits = []
        onlineLoading = false
        onlineHasMore = false
        onlineShownQuery = ""
    }

    @MainActor
    private func performOnlineSearch(_ request: OnlineRequestKey) async {
        guard request.active else {
            resetOnlineState()
            return
        }
        let extending = onlineShownQuery == request.query
        if !extending {
            onlineShownQuery = ""
            onlineHits = []
            onlineHasMore = false
        }
        onlineLoading = true
        if !extending {
            try? await Task.sleep(for: .milliseconds(Self.onlineDebounceMilliseconds))
            guard !Task.isCancelled else { return }
        }

        let plugins: [PluginInfo]
        do {
            plugins = try await PluginService.shared.list().filter { $0.canSearch && $0.canStream }
        } catch {
            if !Task.isCancelled {
                onlineLoading = false
                onlineHasMore = false
            }
            return
        }
        guard !Task.isCancelled else { return }
        guard !plugins.isEmpty else {
            onlineHits = []
            onlineLoading = false
            onlineHasMore = false
            return
        }

        let queryText = request.query
        let pluginLimit = min(100, request.limit)
        let indexedResults = await withTaskGroup(of: (Int, PluginInfo, [PluginSong]).self,
                                                 returning: [(Int, PluginInfo, [PluginSong])].self) { group in
            for (index, plugin) in plugins.enumerated() {
                group.addTask {
                    let songs = (try? await PluginService.shared.search(pluginID: plugin.id,
                                                                        query: queryText,
                                                                        limit: pluginLimit)) ?? []
                    return (index, plugin, songs)
                }
            }
            var collected: [(Int, PluginInfo, [PluginSong])] = []
            for await result in group {
                collected.append(result)
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        guard !Task.isCancelled else { return }

        var hits: [OnlineHit] = []
        var seenKeys: Set<String> = []
        var more = false
        for (_, plugin, songs) in indexedResults {
            if pluginLimit < 100 && songs.count >= pluginLimit { more = true }
            for song in songs {
                let key = "\(plugin.id):\(song.songmid)"
                guard seenKeys.insert(key).inserted else { continue }
                hits.append(OnlineHit(key: key, plugin: plugin, song: song))
            }
        }
        onlineHits = hits
        onlineHasMore = more
        onlineLoading = false
        onlineShownQuery = queryText
    }

    private static func playlistMatches(_ name: String, query: String) -> Bool {
        if name.localizedStandardContains(query) { return true }
        guard query.first?.isASCII == true,
              let pinyin = name.applyingTransform(.toLatin, reverse: false) else { return false }
        let syllables = pinyin.split(separator: " ")
        return syllables.joined().localizedStandardContains(query)
            || String(syllables.compactMap(\.first)).localizedStandardContains(query)
    }

    private static func onlineSubtitle(_ hit: OnlineHit) -> String {
        let artists = hit.song.singer.map(\.name).joined(separator: " / ")
        return [artists, hit.plugin.name].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func remoteSong(for hit: OnlineHit, using service: PluginService = .shared) -> RemoteSong? {
        let song = hit.song, pluginID = hit.plugin.id
        let mid = song.songmid, media = song.mediaMid
        return RemoteSong(library: .online, key: pluginID + "/" + mid, title: song.songname,
                          artist: song.singer.map(\.name).joined(separator: " / "),
                          album: song.albumname ?? "", duration: song.interval ?? 0,
                          artworkURL: song.coverURL) { quality in
            let stream = try await service.resolveStream(pluginID: pluginID, songmid: mid,
                                                         quality: quality, mediaMid: media)
            return StreamRequest(url: stream.url, headers: stream.headers, quality: stream.quality,
                                 lyrics: { try await service.lyrics(pluginID: pluginID, songmid: mid).fields })
        }
    }
}

// Match the native Electron panel's small AppKit segments and leave first
// responder with the search field when switching modes.
private struct PaletteModeControl: NSViewRepresentable {
    let labels: [String]
    let selected: Int
    let select: (Int) -> Void

    final class Coordinator: NSObject {
        var select: ((Int) -> Void)?
        @objc func changed(_ control: NSSegmentedControl) { select?(control.selectedSegment) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: context.coordinator,
                                         action: #selector(Coordinator.changed(_:)))
        control.controlSize = .small
        control.refusesFirstResponder = true
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.select = select
        for (index, label) in labels.enumerated() { control.setLabel(label, forSegment: index) }
        control.selectedSegment = selected
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: nsView.intrinsicContentSize.width, height: 22)
    }
}
