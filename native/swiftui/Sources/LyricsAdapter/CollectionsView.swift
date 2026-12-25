// SPDX-License-Identifier: GPL-3.0-only
// Adapted from LyricsAdapter's collection header, sidebar and selection bar.
// See NOTICES.md for the upstream version, sources and layout changes.
import SwiftUI

struct CollectionSidebar: View {
    @Environment(Player.self) private var player
    @Environment(\.libraryColors) private var colors
    @State private var hovered: Shelf?
    let layout: LibraryListLayout
    private var width: CGFloat { layout.window.width }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    section("音乐库", shelves: Library.allCases.map(Shelf.source))
                    if !player.catalog.playlists.isEmpty {
                        section("歌单", shelves: player.catalog.playlists.map { .playlist($0.id) })
                            .padding(.top, 20)
                    }
                }
                .padding(.horizontal, min(14, max(8, width * 0.01))).padding(.vertical, 14)
            }
            .onChange(of: player.shelf, initial: true) { proxy.scrollTo(player.shelf) }
        }
        .scrollIndicators(.never)
        .padding(.top, layout.titleBar).padding(.bottom, 102)
        .frame(width: layout.sidebar)
        .foregroundStyle(colors.title)
        .background(colors.title.opacity(0.03))
        .overlay(alignment: .trailing) { colors.divider.frame(width: 1) }
    }

    private func section(_ title: String, shelves: [Shelf]) -> some View {
        Section {
            ForEach(shelves, id: \.self) { shelf in
                let songs = player.catalog.tracks(shelf)
                let active = player.shelf == shelf
                let edge = min(38, max(32, width * 0.032))
                Button {
                    if !active { player.browse(shelf) }
                } label: {
                    HStack(spacing: 10) {
                        Group {
                            if let track = songs.first { Cover(track: track, pixels: 128) }
                            else { Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity)
                                .foregroundStyle(colors.muted).background(colors.hover) }
                        }
                        .frame(width: edge, height: edge).clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.catalog.title(shelf))
                                .font(.system(size: 14, weight: active ? .semibold : .medium))
                            Text("\(songs.count) 首").font(.system(size: 12)).monospacedDigit().foregroundStyle(colors.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .background(active ? colors.sidebarSelection : hovered == shelf ? colors.hover : .clear,
                                in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityAddTraits(active ? .isSelected : [])
                .onHover { inside in
                    if inside { hovered = shelf }
                    else if hovered == shelf { hovered = nil }
                }
                .id(shelf)
            }
        } header: {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colors.secondary).padding(.horizontal, 8).padding(.bottom, 4)
        }
    }
}

struct CollectionHeading: View {
    @Environment(Player.self) private var player
    let songs: [Track]
    @Environment(\.libraryColors) private var colors
    let layout: LibraryListLayout
    var entering = false
    private var landscape: Bool { layout.landscape }
    private var size: CGSize { layout.window }

    var body: some View {
        let wide = layout.widePortrait
        let edge = landscape ? layout.sleeve
            : wide ? layout.portraitHeader - 48 : min(220, max(112, layout.pane * 0.26))
        let gap = landscape ? 20 : min(32, max(16, layout.pane * 0.04))
        let stack = wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 32))
            : AnyLayout(HStackLayout(alignment: landscape ? .center : .bottom, spacing: gap))
        stack {
            if landscape { heading; Spacer(minLength: 0) }
            if !songs.isEmpty {
                let covers = Array(songs.prefix(songs.count >= 4 ? 4 : 1))
                CollectionArtwork(tracks: covers, landscape: landscape)
                    .id(covers.map(\.id)).zIndex(1)
                    .frame(width: landscape && covers.count == 4 ? edge * 3.1 : edge, height: edge)
                    .padding(.trailing, landscape ? 6 : 0)
            }
            if !landscape {
                heading.padding(.bottom, 4)
                if !wide { Spacer(minLength: 0) }
            }
        }
        .padding(.top, landscape ? min(22, max(10, size.height * 0.02)) : 20)
        .padding(.bottom, landscape ? min(30, max(14, size.height * 0.03)) : 24)
        .padding(.horizontal, wide ? 24 : LibraryListLayout.gutter + LibraryListLayout.rowPadding)
    }

    private var heading: some View {
        details.modifier(BannerEntrance(landscape: landscape, title: true, incoming: entering))
    }

    private var details: some View {
        let title = player.catalog.title(player.shelf)
        let label = Text(title).font(.system(size: layout.titleSize, weight: .bold))
            .tracking(landscape ? -0.025 * layout.titleSize : 0).foregroundStyle(colors.title)
            .lineLimit(layout.widePortrait ? 3 : 2)
        return VStack(alignment: .leading, spacing: 6) {
            if landscape { label }
            else {
                Menu {
                    ForEach(player.catalog.shelves, id: \.self) { shelf in
                        Button {
                            player.browse(shelf)
                        } label: {
                            Text("\(player.catalog.title(shelf))  \(player.catalog.tracks(shelf).count) 首")
                            if player.shelf == shelf { Image(systemName: "checkmark") }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        label
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.secondary).frame(width: 22)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).focusable(false)
                .accessibilityLabel("\(title)，切换音乐来源")
            }
            if !songs.isEmpty {
                let length = duration
                Text(length.isEmpty ? "\(songs.count) 首歌曲" : "\(songs.count) 首歌曲 · \(length)")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(colors.secondary)
            }
        }
    }

    private var duration: String {
        guard songs.allSatisfy({ $0.duration > 0 }) else { return "" }
        let total = songs.reduce(0) { $0 + $1.duration }
        guard total.isFinite, total >= 0, total / 60 < Double(Int.max) else { return "" }
        let minutes = max(1, Int((total / 60).rounded()))
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
}

struct RemovalPrompt: ViewModifier {
    @Environment(Player.self) private var player
    func body(content: Content) -> some View {
        content.alert("从曲库移除？", isPresented: Binding(
            get: { !player.pendingRemoval.isEmpty },
            set: { if !$0 { player.pendingRemoval = [] } }
        ), presenting: (player.pendingRemoval, player.shelf)) { request in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { player.removeSelected(request.0, from: request.1) }
        } message: { request in
            Text(request.0.count == 1 ? "歌曲将从曲库中移除，原音频文件会保留。"
                 : "将 \(request.0.count) 首所选歌曲从曲库中移除，原音频文件会保留。")
        }
    }
}

struct SelectionBar: View {
    @Environment(Player.self) private var player

    var body: some View {
        let ids = player.selection
        let tracks = player.tracks
        let all = !tracks.isEmpty && ids.count == tracks.count
        HStack(spacing: 4) {
            Text("\(ids.count) 首已选中").monospacedDigit().padding(.trailing, 8).layoutPriority(-1)
            Button(all ? "取消全选" : "全选") { player.selection = all ? [] : Set(tracks.map(\.id)) }
                .padding(.horizontal, 10)
            Button("移除所选") { player.pendingRemoval = ids }
                .foregroundStyle(.red).disabled(ids.isEmpty).padding(.horizontal, 10)
            Button("完成") { player.endSelection() }
                .foregroundStyle(Color.accentColor).padding(.horizontal, 12).fixedSize()
        }
        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        .padding(.leading, 18).padding(.trailing, 6).frame(height: 46)
        .playerGlass(radius: 23)
        .accessibilityLabel("选择多首歌曲")
    }
}

struct ShelfSwitcher: View {
    @Environment(Player.self) private var player
    let choice: Shelf
    let size: CGSize

    var body: some View {
        let shelves = player.catalog.shelves
        let edge = min(size.width, size.height)
        let item = min(144, max(96, edge * 0.16))
        let artwork = min(96, max(56, edge * 0.12)).rounded()
        let pad = min(12, max(8, edge * 0.015)).rounded()
        let font = min(14, max(12, edge * 0.018)).rounded()
        let width = min(860, CGFloat(min(5, shelves.count)) * (item + 8) + 18,
                        size.width - 2 * min(20, max(12, size.width * 0.03))).rounded(.down)
        // The panel width was rounded down. Allow for that last fractional point.
        let columns = min(5, max(1, Int((width - 17) / (item + 8))))
        let rows = (shelves.count + columns - 1) / columns
        let height = 2 * pad + artwork + 12 + ceil(font * 1.25) + 6 + 14
        return VStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                        ForEach(shelves, id: \.self) { shelf in
                            let songs = player.catalog.tracks(shelf)
                            let selected = choice == shelf
                            VStack(spacing: 0) {
                                Group {
                                    if let first = songs.first {
                                        Cover(track: first, pixels: 256)
                                    } else {
                                        Image(systemName: symbol(shelf)).font(.system(size: artwork * 0.44))
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            .background(Color.primary.opacity(0.09))
                                    }
                                }
                                .frame(width: artwork, height: artwork).clipShape(.rect(cornerRadius: 16))
                                Text(player.catalog.title(shelf)).font(.system(size: font, weight: .semibold))
                                    .padding(.top, 12)
                                Text("\(songs.count) 首").font(.system(size: 11)).foregroundStyle(.secondary)
                                    .padding(.top, 6)
                            }
                            .lineLimit(1).padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: height)
                            .background(Color.primary.opacity(selected ? 0.14 : 0), in: .rect(cornerRadius: 20))
                            .overlay { if selected { RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.22)) } }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                player.cycleChoice = nil
                                player.browse(shelf)
                            }
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                            .id(shelf)
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(height: min(size.height - 184, CGFloat(rows) * (height + 8) - 8))
                .onChange(of: choice, initial: true) { proxy.scrollTo(choice) }
                .onChange(of: columns) { proxy.scrollTo(choice) }
            }
            Text("松开 ⌘ 确认 · Shift 反向 · Esc 取消").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 13).padding(.top, 16).padding(.bottom, 10)
        .frame(width: width)
        .playerGlass(radius: 28, style: .switcher)
        .padding(.top, 20).padding(.bottom, 112)
    }

    private func symbol(_ shelf: Shelf) -> String {
        switch shelf {
        case .source(.local): "internaldrive"
        case .source(.cloud): "cloud"
        case .source(.online): "network"
        default: "music.note.list"
        }
    }
}
