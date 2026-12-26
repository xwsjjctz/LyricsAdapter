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
                LazyVStack(alignment: .leading, spacing: 2) {
                    section("音乐库", shelves: player.catalog.libraryShelves)
                    PlaylistFailures()
                    let playlists = player.visiblePlaylistShelves
                    if !playlists.isEmpty {
                        section("歌单", shelves: playlists, headerInset: 20)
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

    private func section(_ title: String, shelves: [Shelf], headerInset: CGFloat = 0) -> some View {
        Section {
            ForEach(shelves, id: \.self) { shelf in
                let active = player.shelf == shelf
                let edge = min(38, max(32, width * 0.032))
                Button {
                    if !active { player.browse(shelf) }
                } label: {
                    HStack(spacing: 10) {
                        ShelfArtwork(shelf: shelf)
                            .frame(width: edge, height: edge).clipShape(.rect(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.catalog.title(shelf))
                                .font(.system(size: 14, weight: active ? .semibold : .medium))
                            Text(player.catalog.subtitle(shelf)).font(.system(size: 12)).monospacedDigit().foregroundStyle(colors.secondary)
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
            // Section modifiers in a lazy stack can propagate to every row.
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colors.secondary).padding(.horizontal, 8)
                .padding(.top, headerInset).padding(.bottom, 4)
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
            } else {
                ShelfArtwork(shelf: player.shelf)
                    .frame(width: edge, height: edge)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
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
                IconMenu {
                    player.visibleShelves.map { shelf in
                        IconMenuEntry(title: "\(player.catalog.title(shelf))  \(player.catalog.subtitle(shelf))",
                                      image: ShelfArtwork.menuImage(shelf, catalog: player.catalog),
                                      selected: player.shelf == shelf) { player.browse(shelf) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        label
                        Image(systemName: "chevron.down").resizable().fontWeight(.medium)
                            .frame(width: 11, height: 6.5)
                            .foregroundStyle(colors.secondary).frame(width: 22)
                    }
                    .contentShape(Rectangle())
                }
                .focusable(false)
                .accessibilityLabel("\(title)，切换音乐来源")
                .task(id: player.playlistRevision) {
                    // Warm all thumbnails so restoring a hidden playlist also restores its menu icon.
                    for shelf in player.catalog.shelves {
                        guard !Task.isCancelled else { return }
                        if case let .provider(id) = shelf, let url = player.catalog.providers[id]?.info.coverURL {
                            _ = await Artwork.shared.cover(url)
                        } else if let track = player.catalog.tracks(shelf).first {
                            _ = await Artwork.shared.image(for: track, pixels: 128)
                        }
                    }
                }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let choice: Shelf
    let size: CGSize

    private func tr(_ key: String, fallback: String) -> String {
        let value = L10n.string(key, language: player.language)
        return value == key ? fallback : value
    }

    private func shelfTitle(_ shelf: Shelf) -> String {
        switch shelf {
        case .source(.local): return tr("library.local", fallback: "本地")
        case .source(.online): return tr("library.online", fallback: "在线")
        default: return player.catalog.title(shelf)
        }
    }

    private func songCountLabel(_ count: Int) -> String {
        if L10n.resolvedLanguage(for: player.language) == .en {
            return count == 1 ? "1 song" : "\(count) songs"
        }
        return "\(count) 首"
    }

    var body: some View {
        let shelves = player.visibleShelves
        // Same artwork bounds as playlistSwitcher.mm, based on the shorter edge.
        let iconSize = min(96, max(56, min(size.width, size.height) * 0.12)).rounded()
        let wellPad: CGFloat = iconSize >= 84 ? 10 : 8
        let wellSize = iconSize + wellPad * 2
        let iconRadius: CGFloat = 16
        let wellRadius = iconRadius + 4
        let tileSpacing: CGFloat = iconSize < 78 ? 6 : 8
        let hPadding: CGFloat = 18
        let outerMargin = min(28, max(14, size.width * 0.035))
        let maxDockWidth = min(1120, max(wellSize + hPadding * 2 + 12, size.width - outerMargin * 2))
        let innerWidth = CGFloat(shelves.count) * wellSize
            + CGFloat(max(0, shelves.count - 1)) * tileSpacing + 12
        let viewportWidth = min(innerWidth, maxDockWidth - hPadding * 2)
        let selectedShelf = shelves.contains(choice) ? choice : (shelves.first ?? choice)
        let selectedCount = player.catalog.count(selectedShelf)
        let dockRadius: CGFloat = 32
        let liftOffset = min(36, max(12, size.height * 0.045))
        let spring: Animation? = reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.15)

        return VStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: tileSpacing) {
                        ForEach(shelves, id: \.self) { shelf in
                            let selected = choice == shelf
                            let title = shelfTitle(shelf)
                            VStack(spacing: 6) {
                                ZStack {
                                    if selected {
                                        RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
                                            .fill(Color.white.opacity(0.18))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
                                                    .inset(by: 0.5)
                                                    .strokeBorder(
                                                        LinearGradient(
                                                            colors: [.white.opacity(0.42), .white.opacity(0.14)],
                                                            startPoint: .top,
                                                            endPoint: .bottom
                                                        ),
                                                        lineWidth: 0.9
                                                    )
                                            }
                                            .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                                    }
                                    tileArtwork(shelf: shelf,
                                                iconSize: iconSize, iconRadius: iconRadius)
                                }
                                .frame(width: wellSize, height: wellSize)

                                Text(title)
                                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .opacity(selected ? 1.0 : 0.78)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: wellSize)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: wellRadius, style: .continuous))
                            .onTapGesture {
                                player.cycleChoice = nil
                                player.browse(shelf)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(title), \(songCountLabel(player.catalog.count(shelf)))")
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                            .id(shelf)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .frame(minWidth: viewportWidth)
                }
                .scrollIndicators(.never)
                .frame(width: viewportWidth, height: wellSize + 34)
                .animation(spring, value: choice)
                .onChange(of: choice, initial: true) {
                    if let spring {
                        withAnimation(spring) { proxy.scrollTo(choice, anchor: .center) }
                    } else {
                        proxy.scrollTo(choice, anchor: .center)
                    }
                }
                .onChange(of: shelves.count) {
                    proxy.scrollTo(choice, anchor: .center)
                }
            }

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text(shelfTitle(selectedShelf))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(songCountLabel(selectedCount))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.10), in: Capsule())
                }
                Text(tr("switcher.hint", fallback: "松开 ⌘ 确认 · Shift 反向 · Esc 取消"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, hPadding)
        .padding(.vertical, 16)
        .playerGlass(radius: dockRadius, style: .switcher)
        .overlay {
            RoundedRectangle(cornerRadius: dockRadius, style: .continuous)
                .inset(by: 0.5)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.42), location: 0),
                            .init(color: .white.opacity(0.16), location: 0.35),
                            .init(color: .white.opacity(0.06), location: 0.72),
                            .init(color: .white.opacity(0.18), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
        }
        .padding(.horizontal, outerMargin)
        .offset(y: -liftOffset)
    }

    @ViewBuilder
    private func tileArtwork(shelf: Shelf, iconSize: CGFloat, iconRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: iconRadius, style: .continuous)
        ShelfArtwork(shelf: shelf)
            .frame(width: iconSize, height: iconSize)
            .clipShape(shape)
            .overlay {
                shape.inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.28), .white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
            }
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
}

struct PlaylistFailures: View {
    @Environment(Player.self) private var player

    var body: some View {
        if !player.playlistFailures.isEmpty {
            VStack(spacing: 6) {
                Text(player.playlistFailures.joined(separator: "、") + " 歌单加载失败")
                    .font(.caption).foregroundStyle(.secondary)
                Button("重试") {
                    NotificationCenter.default.post(name: PluginService.playlistsChanged, object: PluginService.shared)
                }
            }
        }
    }
}

struct ShelfArtwork: View {
    @Environment(Player.self) private var player
    let shelf: Shelf

    static let placeholder = Artwork.bundled("default").flatMap { NSImage(contentsOf: $0) }
        ?? NSApplication.shared.applicationIconImage ?? NSImage()

    static func menuImage(_ shelf: Shelf, catalog: Catalog) -> NSImage {
        if case let .provider(id) = shelf, let url = catalog.providers[id]?.info.coverURL,
           let image = Artwork.shared.cachedCover(url) {
            return NSImage(cgImage: image, size: .zero)
        }
        if let track = catalog.tracks(shelf).first,
           let image = Artwork.shared.cached(track, pixels: 128) ?? Artwork.shared.cached(track, pixels: 512) {
            return NSImage(cgImage: image, size: .zero)
        }
        return placeholder
    }

    var body: some View {
        if case let .provider(id) = shelf, let url = player.catalog.providers[id]?.info.coverURL {
            RemoteCover(url: url)
        } else if let first = player.catalog.tracks(shelf).first {
            Cover(track: first, pixels: 128)
        } else {
            Image(nsImage: Self.placeholder).resizable().scaledToFill()
        }
    }
}

struct RemoteCover: View {
    let url: URL?
    @State private var loaded: (URL, CGImage)?

    var body: some View {
        Group {
            if let url, let image = loaded?.0 == url ? loaded?.1 : Artwork.shared.cachedCover(url) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(nsImage: ShelfArtwork.placeholder).resizable().scaledToFill()
            }
        }
        .task(id: url) {
            guard let url, let image = await Artwork.shared.cover(url), !Task.isCancelled else { return }
            loaded = (url, image)
        }
    }
}
