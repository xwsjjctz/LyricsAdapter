// SPDX-License-Identifier: GPL-3.0-only
// Native rewrite of the list, wall and batch interactions identified in NOTICES.md.
import SwiftUI
import Combine

private extension Player {
    func activate(_ track: Track) {
        if selecting {
            select(track)
        } else {
            play(track)
        }
    }
}

struct LibraryView: View {
    @Environment(Player.self) private var player
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var listViewport = LibraryViewport()
    @State private var wallViewport = LibraryViewport()
    @State private var displayed: BrowserPage?
    @State private var swap: Swap?
    @State private var covers = LibraryCoverFrames()
    @State private var flight: LibraryFlight.Run?
    @State private var wallResize: WallResize?
    @State private var visible = false
    let size: CGSize

    private struct Swap: Identifiable {
        var id = UUID()
        let from: BrowserPage
        let to: BrowserPage
        let anchor: Track.ID?
        let animate: Bool
    }

    private func viewport(_ page: BrowserPage) -> LibraryViewport { page.list ? listViewport : wallViewport }

    var body: some View {
        let requested = BrowserPage(route: player.browser, list: player.preferences.list)
        let colors = LibraryColors(dark: scheme == .dark)
        let layoutSize = wallResize?.target ?? size
        // The outgoing scroller stays in its original position only until the
        // shared artwork has landed. Wall is always the upper layer.
        let pages = swap.map { $0.animate ? [$0.from, $0.to] : [$0.to] } ?? [displayed ?? requested]
        ZStack {
            ForEach(pages, id: \.self) { page in
                layer(page, colors: colors, size: layoutSize)
                    .frame(width: layoutSize.width, height: layoutSize.height)
                    .scaleEffect(wallResize?.scale(in: size) ?? 1)
                    .opacity(swap?.animate == true && flight == nil && swap?.to == page ? 0 : 1)
                    .zIndex(page.list ? 0 : 1)
                    .allowsHitTesting(page == requested && wallResize == nil)
                    .accessibilityHidden(page != requested)
                    .transition(.identity)
            }
            if wallResize == nil {
                LocateCurrentButton(page: requested, viewport: viewport(requested), layout: LibraryListLayout(window: size))
                    .zIndex(2)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay { if let wallResize { ResizingWallCovers(resize: wallResize) } }
        .clipped()
        .coordinateSpace(name: "library")
        .environment(\.measuringLibraryCovers, swap?.animate == true && flight == nil)
        .onPreferenceChange(LibraryCoverFrames.self) { frames in
            if swap?.animate == true && flight == nil { covers = frames }
        }
        .modifier(LibraryFlightTimeline(run: flight))
        .environment(\.libraryColors, colors)
        .background { MelismaVisibility(visible: $visible).allowsHitTesting(false) }
        .onChange(of: requested, initial: true) { previous, next in
            displayed = next
            if let change = swap, change.animate, next == change.from || next == change.to {
                // Keep the scrollers mounted and their original anchor intact.
                // A second toggle during measurement simply restores the source.
                guard let flight else { finish(); return }
                self.flight = flight.reversed(at: CACurrentMediaTime())
                swap?.id = UUID()
                return
            }
            finish()
            guard previous.list != next.list, previous.route.shelf == next.route.shelf else { return }
            let source = viewport(previous)
            let songs = player.catalog.tracks(previous.route)
            guard !songs.isEmpty else { return }
            let tiles = source.visible(songs, list: previous.list)
            let anchor = (tiles.first { $0.rect.midY >= source.frame.minY } ?? tiles.first)?.id
            swap = Swap(from: previous, to: next, anchor: anchor,
                        animate: visible && !reduceMotion && !player.focus)
        }
        .onReceive(NotificationCenter.default.publisher(for: WindowPreset.willResize)) { note in
            guard !requested.list, visible, !reduceMotion, !player.focus, player.panel == nil,
                  swap == nil, let target = note.object as? CGSize else { return }
            if abs(target.width - size.width) < 1 { wallResize = nil; return }
            wallResize = WallResize(target: target, songs: player.catalog.tracks(requested.route),
                                    viewport: wallViewport, preferred: player.current?.id)
        }
        .onChange(of: size) {
            if flight != nil { finish() }
            if let target = wallResize?.target, abs(target.width - size.width) < 1 { wallResize = nil }
        }
        .task(id: wallResize?.id) {
            // AppKit can clamp or interrupt a requested window frame.
            guard let id = wallResize?.id else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled, wallResize?.id == id { wallResize = nil }
        }
        .onChange(of: visible && !reduceMotion && !player.focus) { finish() }
        .onChange(of: player.panel) { if player.panel != nil { finish() } }
        .onChange(of: player.locateRequest) { finish() }
        .onChange(of: player.local.count) { finish() }
        .task(id: swap?.id) { if let swap { await animate(swap) } }
    }

    private func finish() {
        wallResize = nil
        swap = nil
        flight = nil
        covers = LibraryCoverFrames()
    }

    @MainActor private func animate(_ change: Swap) async {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { event in
            guard event.window?.isMainWindow == true, swap?.id == change.id else { return event }
            if event.type == .scrollWheel {
                // A trackpad may keep sending inertia from before the shortcut.
                if !event.momentumPhase.isEmpty { return nil }
                if event.scrollingDeltaY == 0 { return event }
            }
            finish()
            return event
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if swap?.id == change.id { finish() }
        }
        guard change.animate else {
            // Keep the incoming anchor alive until the scroller has appeared.
            try? await Task.sleep(for: .milliseconds(change.to.list ? 70 : 40))
            return
        }
        if flight == nil {
            guard let plan = await prepareFlight(change), swap?.id == change.id else { return }
            flight = LibraryFlight.Run(start: plan, toList: change.to.list, began: CACurrentMediaTime())
        }
        guard let flight else { return }
        let remaining = flight.began + flight.duration - CACurrentMediaTime()
        if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
    }

    @MainActor private func prepareFlight(_ change: Swap) async -> LibraryFlight? {
        let list = change.to.list ? change.to : change.from
        let wall = change.to.list ? change.from : change.to
        let rows = player.catalog.tracks(list.route)
        let posters = player.catalog.tracks(wall.route)
        // Lazy stacks may omit some preferences while hidden. Check settled
        // scroll geometry on each pass instead of waiting out the timeout.
        var frames = LibraryCoverFrames()
        let deadline = CACurrentMediaTime() + 0.2
        repeat {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, swap?.id == change.id else { return nil }
            let next = covers.visible(wallFrame: wallViewport.frame, listFrame: listViewport.frame)
                .fillingGaps(wall: wallViewport.visible(posters, list: false),
                             rows: listViewport.visible(rows, list: true))
            if next == frames, next.wall.contains(where: { $0.id == change.anchor }),
               next.rows.contains(where: { $0.id == change.anchor }) { break }
            frames = next
        } while CACurrentMediaTime() < deadline
        return LibraryFlight(wall: frames.wall, rows: frames.rows,
                             top: listViewport.frame.minY, toList: change.to.list)
    }

    private func layer(_ page: BrowserPage, colors: LibraryColors, size: CGSize) -> some View {
        let layout = LibraryListLayout(window: size)
        let songs = wallResize?.songs ?? player.catalog.tracks(page.route)
        return HStack(spacing: 0) {
            if page.list && layout.landscape {
                CollectionSidebar(layout: layout).libraryCue(.sidebar)
            }
            if songs.isEmpty {
                VStack(spacing: 0) {
                    if page.list && size.width <= size.height {
                        CollectionHeading(songs: [], layout: layout).padding(.top, layout.titleBar)
                    }
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list").font(.system(size: 46)).foregroundStyle(.secondary)
                        if player.shelf == .source(.local) {
                            Text("还没有导入曲目").font(.title2.bold())
                            Text("导入本地音频文件后，它们会出现在这里").foregroundStyle(.secondary)
                            HStack {
                                Button("导入文件") { player.chooseFiles() }.buttonStyle(.borderedProminent)
                                Button("导入文件夹") { player.chooseFiles(directory: true) }
                            }
                        } else if case let .provider(id) = player.shelf, player.loadingSongs == id {
                            ProgressView("正在加载歌单…")
                        } else if case let .provider(id) = player.shelf, player.failedSongs == id {
                            Text("无法加载歌单，请检查网络或登录状态")
                            Button("重试") { player.retryPlaylistSongs() }
                        } else if player.shelf == .source(.online) {
                            Text("在线音乐").font(.title2.bold())
                            if !page.list || !layout.landscape { PlaylistFailures() }
                            Button("在线搜索") { player.panel = .online }.buttonStyle(.borderedProminent)
                        } else {
                            Text("此歌单还没有曲目").font(.title2.bold())
                        }
                    }
                    .multilineTextAlignment(.center).padding(20)
                    Spacer()
                }
                .frame(maxWidth: .infinity).padding(.bottom, 102)
            } else {
                TrackBrowser(page: page, songs: songs, size: size, viewport: viewport(page),
                             anchor: swap?.to == page ? swap?.anchor : nil)
            }
        }
        .background { if page.list { colors.surface.libraryCue(.surface) } }
    }
}

private struct TrackFields: View {
    @Environment(\.libraryColors) private var colors
    let track: Track?
    let layout: LibraryListLayout
    var current = false

    private var secondary: Color {
        if track == nil { return colors.muted }
        return current ? .white.opacity(0.8) : colors.secondary
    }

    var body: some View {
        GeometryReader { geo in
            let gaps: CGFloat = layout.separateArtist ? 32 : layout.separateAlbum ? 16 : 0
            let width = max(0, geo.size.width - gaps)
            let titleWidth = width * (layout.separateArtist ? 40 / 93 : layout.separateAlbum ? 1.45 / 2.45 : 1)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(track?.title ?? "标题")
                        .foregroundStyle(track == nil ? colors.muted : current ? .white : colors.title)
                        .frame(height: track == nil ? 16 : 20, alignment: .leading)
                    if let track, !layout.separateArtist {
                        let parts = layout.separateAlbum ? [track.artist] : [track.artist, track.album]
                        Text(parts.filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.system(size: 12, weight: .medium)).frame(height: 16)
                    }
                }
                .frame(width: titleWidth, alignment: .leading)
                if layout.separateArtist {
                    Text(track?.artist ?? "艺术家").frame(width: width * 23 / 93, alignment: .leading)
                }
                if layout.separateAlbum {
                    Text(track?.album ?? "专辑").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .foregroundStyle(secondary).lineLimit(1).frame(maxHeight: .infinity)
        }
    }
}

private struct NowPlayingBars: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        let animate = visible && player.playing && !player.focus && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { tick in
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = tick.date.timeIntervalSinceReferenceDate + Double(i) * 0.3
                    let scale = 0.8 - 0.45 * cos(phase * .pi / 0.9)
                    RoundedRectangle(cornerRadius: 1.5).fill(.white)
                        .frame(width: 3.5, height: [9, 16, 11][i])
                        .scaleEffect(x: 1, y: animate ? scale : 1, anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
        .background { MelismaVisibility(visible: $visible) }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct TrackBrowser: View {
    @Environment(Player.self) private var player
    let page: BrowserPage
    let songs: [Track]
    let size: CGSize
    let viewport: LibraryViewport
    let anchor: Track.ID?
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var dragToken = UUID().uuidString
    @State private var dropIndex: Int?
    @State private var bannerEntering = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @Environment(\.libraryColors) private var colors
    private var layout: LibraryListLayout { LibraryListLayout(window: size) }

    var body: some View {
        if page.list {
            let banner = page.route.filter.grouping == .all
            let split = banner && layout.widePortrait
            let axis = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            axis {
                if banner {
                    heading.frame(width: split ? layout.portraitHeader : nil).zIndex(1)
                } else { GroupBrowser() }
                songList.modifier(BannerEntrance(landscape: layout.landscape, title: false, incoming: bannerEntering))
            }
            // The title swaps sides. Drive its entrance from the persistent
            // browser so the new view doesn't miss the orientation change.
            .onChange(of: layout.landscape) { bannerEntering = banner && !reduced }
            .task(id: bannerEntering) {
                guard bannerEntering else { return }
                try? await Task.sleep(for: .milliseconds(16))
                if !Task.isCancelled { bannerEntering = false }
            }
            .padding(.top, layout.titleBar)
            .padding(.horizontal, banner ? layout.inset : 0)
            .frame(maxWidth: banner && layout.landscape ? LibraryListLayout.maxListWidth : .infinity)
            .frame(maxWidth: .infinity)
            .background(alignment: .top) {
                if banner, layout.landscape, let first = songs.first {
                    CollectionTint(track: first).frame(height: layout.sleeve + size.height * 0.1 + 50)
                }
            }
        } else {
            songScroll
        }
    }

    private var heading: some View {
        CollectionHeading(songs: songs, layout: layout, entering: bannerEntering)
            .libraryCue(.header)
            .onTapGesture(count: 2) { withAnimation { scroll.scrollTo(edge: .top) } }
    }

    private var songList: some View {
        VStack(spacing: 0) {
            HStack(spacing: layout.columnGap) {
                if !layout.narrow {
                    TrackFields(track: nil, layout: layout)
                        .padding(.leading, layout.landscape ? LibraryListLayout.titleOffset : 0)
                    Text("时长").frame(width: layout.durationWidth, alignment: .trailing)
                        .opacity(player.selecting ? 0 : 1)
                }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(colors.muted)
            .padding(.horizontal, LibraryListLayout.rowPadding)
            .frame(maxWidth: .infinity).frame(height: layout.narrow ? 12 : 33)
            .overlay(alignment: .bottom) { colors.divider.frame(height: 1) }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { withAnimation { scroll.scrollTo(edge: .top) } }
            .padding(.horizontal, LibraryListLayout.gutter).padding(.bottom, 4)
            .libraryCue(.header)
            songScroll
        }
    }

    private var songScroll: some View {
        let columns = WallBand.columns(for: size.width)
        let unit = size.width / CGFloat(columns)
        let bands = page.list ? [] : viewport.bands(songs.count, columns: columns)
        func locate(_ animated: Bool, onlyIfOutside: Bool = false) {
            guard let id = player.current?.id, let index = viewport.index(of: id, in: songs) else { return }
            let metrics = viewport.metrics
            let tile = page.list ? nil : WallBand.bounds(of: index, in: bands, unit: unit)
            if onlyIfOutside, let tile, tile.overlaps(metrics.offset...(metrics.offset + metrics.height)) { return }
            viewport.resizeAnchor = nil
            withAnimation(animated ? .smooth(duration: 0.4) : nil) {
                if let tile {
                    let height = metrics.height > 0 ? metrics.height : size.height
                    scroll.scrollTo(y: max(0, (tile.lowerBound + tile.upperBound - height) / 2))
                } else {
                    scroll.scrollTo(id: index, anchor: .center)
                }
            }
        }
        return ScrollView {
            LazyVStack(spacing: 0) {
                if page.list {
                    ForEach(songs.indices, id: \.self) { index in
                        entry(index: index) {
                            TrackRow(song: songs[index],
                                     previous: index > 0 ? songs[index - 1] : nil,
                                     next: index + 1 < songs.count ? songs[index + 1] : nil,
                                     layout: layout).libraryCue(.row(songs[index].id))
                        }
                    }
                } else {
                    ForEach(bands) { band in
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            ForEach(band.slots.indices, id: \.self) { index in
                                let slot = band.slots[index]
                                let song = songs[band.id + index]
                                entry(index: band.id + index) {
                                    Poster(track: song, columns: slot.w, rows: slot.h,
                                           edge: CGFloat(max(slot.w, slot.h)) * unit, viewport: viewport)
                                        .frame(width: CGFloat(slot.w) * unit, height: CGFloat(slot.h) * unit)
                                        .libraryCue(.poster(song.id))
                                }
                                .offset(x: CGFloat(slot.x) * unit, y: CGFloat(slot.y) * unit)
                                .zIndex(player.current?.id == song.id ? 1 : 0)
                            }
                        }
                        .frame(width: size.width, height: CGFloat(band.height) * unit)
                        .id(band.id)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, page.list ? LibraryListLayout.gutter : 0)
            .padding(.bottom, page.list ? (player.selecting ? 174 : 102) : 0)
        }
        .scrollPosition($scroll)
        .scrollIndicators(.never)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("library")) }) { viewport.frame = $0 }
        .onScrollGeometryChange(for: LibraryViewport.Metrics.self) { geo in
            .init(offset: max(0, geo.contentOffset.y), width: geo.containerSize.width,
                  height: geo.containerSize.height, content: geo.contentSize.height)
        } action: { old, position in
            viewport.metrics = position
            guard old.width > 0, old.height > 0, position.width > 0, position.height > 0,
                  old.width != position.width || old.height != position.height else { return }
            if let target = viewport.resizedOffset(from: old, to: position, songs: songs,
                                                   list: page.list, preferred: player.current?.id),
               abs(position.offset - target) > 0.5 {
                withTransaction(Transaction(animation: nil)) { scroll.scrollTo(y: target) }
            }
        }
        .onScrollPhaseChange { _, phase in
            viewport.scrolling = phase != .idle
            if phase == .tracking || phase == .interacting || phase == .decelerating {
                viewport.resizeAnchor = nil
            }
        }
        .overlay(alignment: .trailing) {
            if page.list { SongScrollThumb(state: viewport, scroll: $scroll) }
        }
        .onHover { viewport.hovered = $0 }
        .onAppear {
            viewport.resizeAnchor = nil
            viewport.clickedPoster = nil
            if let anchor, let index = songs.firstIndex(where: { $0.id == anchor }) {
                if page.list { scroll.scrollTo(id: index, anchor: .top) }
                else if let y = WallBand.top(of: index, in: bands, unit: unit) { scroll.scrollTo(y: y) }
            } else if let saved = player.scrollOffsets[page] {
                scroll.scrollTo(y: saved)
            } else {
                locate(false)
            }
        }
        .onDisappear {
            if player.catalog.shelves.contains(page.route.shelf) { player.scrollOffsets[page] = viewport.metrics.offset }
        }
        .onChange(of: player.current?.id) { _, id in
            viewport.resizeAnchor = nil
            defer { viewport.clickedPoster = nil }
            // A click already names an on-screen tile, even if the same
            // track also appears in a different band of a legacy playlist.
            if !page.list, let id, viewport.clickedPoster == id { return }
            if player.active.shelf == page.route.shelf { locate(true, onlyIfOutside: true) }
        }
        .onChange(of: songs.count) { viewport.resizeAnchor = nil }
        .onChange(of: player.locateRequest) { locate(true) }
    }

    @ViewBuilder
    private func entry(index: Int, @ViewBuilder content: () -> some View) -> some View {
        let track = songs[index]
        let item = content().contextMenu {
            if player.canManage && !player.selecting { TrackMenu(track: track) }
            if player.current?.id == track.id, let audio = player.m4aAudio,
               !audio.codec.isEmpty || !audio.tags.isEmpty {
                Menu(L10n.resolvedLanguage(for: player.language) == .en ? "Audio Details" : "音频信息") {
                    if !audio.codec.isEmpty { Text(verbatim: audio.format) }
                    ForEach(audio.tags.keys.sorted(), id: \.self) { key in
                        Text(verbatim: "\(key)  \(audio.tags[key] ?? "")")
                    }
                }
            }
            if track.library == .online {
                Menu("下载") {
                    Button("128kbps") { player.download(track, quality: .k128) }
                    Button("320kbps") { player.download(track, quality: .k320) }
                    Button("FLAC") { player.download(track, quality: .flac) }
                    Button("M4A") { player.download(track, quality: .m4a) }
                }.disabled(player.downloadProgress != nil)
            }
        }
        if player.canReorder {
            // A drag exposes only a per-view nonce and an index, never a file path.
            item.draggable("\(dragToken):\(index)")
                .overlay {
                    if dropIndex == index { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
                }
                .dropDestination(for: String.self) { values, point in
                    guard let value = values.first, value.hasPrefix(dragToken + ":"),
                          let from = Int(value.dropFirst(dragToken.count + 1)) else { return false }
                    player.reorder(from: from, to: index, after: page.list ? point.y >= LibraryListLayout.rowHeight / 2 : nil)
                    return true
                } isTargeted: { inside in
                    if inside { dropIndex = index } else if dropIndex == index { dropIndex = nil }
                }
        } else {
            item
        }
    }

}

// A pointer entering a new row should not invalidate the scrolling hierarchy.
private struct TrackRow: View {
    @Environment(Player.self) private var player
    @Environment(\.libraryColors) private var colors
    @State private var hovered = false
    let song: Track
    let previous: Track?
    let next: Track?
    let layout: LibraryListLayout

    private func marked(_ song: Track) -> Bool {
        player.selecting ? player.selection.contains(song.id) : song.id == player.current?.id
    }

    var body: some View {
        let selected = marked(song)
        let current = selected && !player.selecting
        let divider = !selected && !hovered && !(next.map(marked) ?? false)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { player.activate(song) } label: {
            HStack(spacing: layout.columnGap) {
                HStack(spacing: LibraryListLayout.coverGap) {
                    ListThumbnail(track: song)
                        .overlay { if current { NowPlayingBars() } }
                        .clipShape(shape)
                        .libraryCue(.thumbnail(song.id))
                    TrackFields(track: song, layout: layout, current: current)
                }
                Group {
                    if player.selecting {
                        TrackSelectionMark(selected: selected)
                    } else {
                        Text(song.duration.timestamp).monospacedDigit()
                            .foregroundStyle(current ? Color.white.opacity(0.8) : colors.muted)
                    }
                }
                .frame(width: layout.durationWidth, alignment: .trailing)
            }
            .font(.system(size: 14, weight: .medium)).lineLimit(1)
            .padding(.horizontal, LibraryListLayout.rowPadding)
            .frame(height: LibraryListLayout.rowHeight)
            .background(current ? colors.accent : hovered ? colors.hover : .clear, in: shape)
            .overlay(alignment: .bottom) {
                if divider {
                    colors.divider.frame(height: 1).padding(.leading, LibraryListLayout.titleOffset)
                        .padding(.horizontal, LibraryListLayout.rowPadding)
                }
                if player.selecting && selected { shape.strokeBorder(Color(red: 241/255, green: 155/255, blue: 209/255), lineWidth: 3) }
            }
            .opacity(player.selecting && !selected ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityAddTraits(player.selecting && selected ? .isSelected : [])
        .overlay(alignment: .top) {
            // Only cover a divider, never the previous row's playing or selection highlight.
            if hovered && !selected && !(previous.map(marked) ?? false) {
                colors.surface.frame(height: 1).offset(y: -1).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
    }
}

// A fixed row needs neither a geometry reader nor a second artwork task
// when scrolling back over a cached thumbnail or a decoded wall poster.
private struct ListThumbnail: View {
    let track: Track

    var body: some View {
        Color.clear.frame(width: LibraryListLayout.cover, height: LibraryListLayout.cover)
            .overlay {
                if let image = Artwork.shared.cached(track, pixels: 128)
                    ?? Artwork.shared.cached(track, pixels: 512)
                    ?? Artwork.shared.cached(track, pixels: 896) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Cover(track: track, pixels: 128)
                }
            }
    }
}

// Match library-overlay-scrollbar: a persistent gutter, not a second inset
// when macOS is configured to show legacy scroll bars.
private struct SongScrollThumb: View {
    @Environment(\.libraryColors) private var colors
    let state: LibraryViewport
    @Binding var scroll: ScrollPosition
    @State private var hover = false
    @State private var start: CGFloat?

    var body: some View {
        let viewport = state.metrics
        let visible = viewport.range > 0 && (state.hovered || state.scrolling)
        let active = hover || start != nil
        let y = min(1, viewport.offset / max(1, viewport.range)) * viewport.travel
        VStack(spacing: 0) {
            Capsule().fill(colors.muted)
                .frame(width: active ? 9 : 6, height: viewport.thumb)
                .frame(width: LibraryListLayout.gutter)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        if start == nil { start = viewport.offset }
                        let delta = value.translation.height * viewport.range / viewport.travel
                        scroll.scrollTo(y: max(0, min(viewport.range, (start ?? 0) + delta)))
                    }
                    .onEnded { _ in start = nil })
                .offset(y: y)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(viewport.range > 0)
        .opacity(visible || active ? 1 : 0)
        .animation(.easeOut(duration: 0.18), value: visible || active)
        .accessibilityHidden(true)
    }
}

private struct GroupBrowser: View {
    @Environment(Player.self) private var player

    var body: some View {
        let filter = player.filter
        let groups = player.catalog.groups(player.shelf, by: filter.grouping)
        Menu(filter.name ?? "全部\(filter.grouping.rawValue)") {
            Button("全部") { player.showCategory(.all) }
            ForEach(groups, id: \.name) { item in
                Button("\(item.name) · \(item.count)") { player.showCategory(filter.grouping, item.name) }
            }
        }.padding(10)
    }
}

/// The list and wall share a 22 pt Material Symbols box with an 18 pt circle.
private struct TrackSelectionMark: View {
    let selected: Bool
    var body: some View {
        Image(systemName: selected ? "checkmark.circle" : "circle")
            .resizable().fontWeight(.regular)
            .frame(width: 18, height: 18)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

private struct SelectionBadge: View {
    let selected: Bool
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(selected ? 0 : 0.4)
            if selected { Rectangle().strokeBorder(.pink, lineWidth: 3) }
            TrackSelectionMark(selected: selected)
                .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 4, y: 1).padding(8)
        }.allowsHitTesting(false)
    }
}

struct TrackLabel: View {
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(track.title).font(.system(size: 13, weight: .medium)).frame(height: 17)
            Text(track.artist).font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 15)
        }
        .lineLimit(1)
    }
}

private struct Poster: View {
    @Environment(Player.self) private var player
    @State private var hovering = false
    let track: Track
    let columns: Int
    let rows: Int
    let edge: CGFloat
    let viewport: LibraryViewport
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let selected = player.current?.id == track.id
        let big = columns >= 4 && rows >= 3
        let detail = columns > 2 || rows > 2 || selected || hovering
        return Button {
            player.activate(track)
            if !player.selecting, !selected, player.current?.id == track.id {
                viewport.clickedPoster = track.id
            }
        } label: {
            Cover(track: track, pixels: edge * displayScale <= 512 ? 512 : 896, poster: true)
                .scaleEffect(hovering ? 1.04 : 1)
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.35),
                                           .init(color: .black.opacity(0.18), location: 0.58),
                                           .init(color: .black.opacity(0.72), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .opacity(detail ? 1 : 0.6)
                        .libraryCue(.label(track.id))
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(.system(size: big ? 19 : 13, weight: .heavy))
                            .lineLimit(big ? 2 : 1)
                        if detail {
                            Text(track.artist).font(.system(size: big ? 12 : 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, big ? 14 : 10).padding(.bottom, big ? 13 : 9)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3)
                    .libraryCue(.label(track.id))
                }
                .clipped()
                .overlay { if selected && !player.selecting { PulseRing(clock: player.clock) } }
                .overlay { if player.selecting { SelectionBadge(selected: player.selection.contains(track.id)) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.42)) { hovering = inside }
        }
        .accessibilityLabel("\(player.selecting ? "选择" : "播放") \(track.title) · \(track.artist)")
        .accessibilityAddTraits(player.selecting && player.selection.contains(track.id) ? .isSelected : [])
    }
}

private struct PulseRing: View {
    let clock: PlaybackClock

    var body: some View {
        let tint = Color(red: 0.97, green: 0.62, blue: 0.84)
        Rectangle().strokeBorder(tint.opacity(0.65 + clock.level * 0.35), lineWidth: 3)
            .shadow(color: tint.opacity(0.6), radius: 8 + clock.level * 22)
            .allowsHitTesting(false)
    }
}

// Resolve the song outside the view observing the scroll offset. A playlist
// lookup can materialize the entire filtered track array.
private struct LocateCurrentButton: View {
    @Environment(Player.self) private var player
    let page: BrowserPage
    let viewport: LibraryViewport
    let layout: LibraryListLayout

    private func bounds(of id: Track.ID) -> ClosedRange<CGFloat>? {
        guard page.route == player.active else { return nil }
        let songs = player.catalog.tracks(page.route)
        guard let index = viewport.index(of: id, in: songs) else { return nil }
        if page.list {
            let top = CGFloat(index) * LibraryListLayout.rowHeight
            return top...(top + LibraryListLayout.rowHeight)
        }
        let width = layout.window.width
        let columns = WallBand.columns(for: width)
        let unit = width / CGFloat(columns)
        return WallBand.bounds(of: index, in: viewport.bands(songs.count, columns: columns), unit: unit)
    }

    var body: some View {
        if let current = player.current {
            LocateVisibility(viewport: viewport, item: bounds(of: current.id),
                             inset: page.list ? layout.locateInset(banner: page.route.filter.grouping == .all) : 24)
        }
    }
}

private struct LocateVisibility: View {
    @Environment(Player.self) private var player
    let viewport: LibraryViewport
    let item: ClosedRange<CGFloat>?
    let inset: CGFloat

    private var shouldShow: Bool {
        guard let item else { return true }
        let metrics = viewport.metrics
        guard metrics.height > 0 else { return false }
        let bottomObstruction: CGFloat = player.selecting ? 144 : 86
        let bottom = metrics.offset + max(0, metrics.height - bottomObstruction)
        return !item.overlaps(metrics.offset...bottom)
    }

    var body: some View {
        LocateControl(show: shouldShow, inset: inset)
    }
}

private struct LocateControl: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let show: Bool
    let inset: CGFloat

    var body: some View {
        Group {
            if show {
                Button {
                    player.locate()
                } label: {
                    Image(systemName: "scope")
                        .resizable().frame(width: 16, height: 16)
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .playerGlass(radius: 12, style: .playback)
                .accessibilityLabel(L10n.string("menu.locateCurrent", language: player.language))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, inset)
        .padding(.bottom, player.selecting ? 168 : 110)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: show)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: player.selecting)
    }
}

private struct TrackMenu: View {
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        if AudioTagEditor.editableFormats.contains(track.url.pathExtension.lowercased()) {
            Button("编辑歌曲信息…") { player.editing = track }
        }
        Button("选择多首歌曲") { player.select(track) }
        Divider()
        Button("从曲库移除", role: .destructive) { player.pendingRemoval = [track.id] }
    }
}
