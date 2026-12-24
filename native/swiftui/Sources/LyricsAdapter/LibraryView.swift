// SPDX-License-Identifier: GPL-3.0-only
// Native rewrite of the list, wall and batch interactions identified in NOTICES.md.
import SwiftUI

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
    let size: CGSize

    var body: some View {
        let page = BrowserPage(route: player.browser, list: player.preferences.list)
        let songs = player.tracks
        HStack(spacing: 0) {
            if page.list && size.width > size.height {
                CollectionSidebar(width: size.width)
                Divider()
            }
            if songs.isEmpty {
                VStack(spacing: 0) {
                    if page.list && size.width <= size.height {
                        CollectionHeading(songs: [], size: size).padding(.top, 36)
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
                        } else if player.shelf == .source(.cloud) {
                            Text("云端曲库为空").font(.title2.bold())
                            Button("连接 WebDAV") { player.panel = .settings }.buttonStyle(.borderedProminent)
                        } else if player.shelf == .source(.online) {
                            Text("在线音乐").font(.title2.bold())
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
                TrackBrowser(page: page, songs: songs, size: size).id(page)
            }
        }
    }
}

private struct TrackFields: View {
    let track: Track?
    let width: CGFloat
    let landscape: Bool

    var body: some View {
        let separateAlbum = landscape && width >= 640
        let separateArtist = landscape && width >= 880
        GeometryReader { geo in
            let available = max(0, geo.size.width - (separateArtist ? 32 : 16))
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "标题")
                    if let track, !separateArtist {
                        Text(separateAlbum || track.album.isEmpty ? track.artist : track.artist + " — " + track.album)
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: separateArtist ? available * 40 / 93 : separateAlbum ? available * 1.45 / 2.45 : geo.size.width,
                       alignment: .leading)
                if separateArtist {
                    Text(track?.artist ?? "艺术家").frame(width: available * 23 / 93, alignment: .leading)
                }
                if separateAlbum {
                    Text(track?.album ?? "专辑").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .lineLimit(1).frame(maxHeight: .infinity)
        }
    }
}

private struct TrackBrowser: View {
    @Environment(Player.self) private var player
    let page: BrowserPage
    let songs: [Track]
    let size: CGSize
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var dragToken = UUID().uuidString
    @State private var dropIndex: Int?
    @State private var offset: CGFloat = 0

    var body: some View {
        if page.list {
            let landscape = size.width > size.height
            VStack(spacing: 0) {
                if page.route.filter.grouping == .all {
                    CollectionHeading(songs: songs, size: size)
                        .onTapGesture(count: 2) { withAnimation { scroll.scrollTo(edge: .top) } }
                } else {
                    GroupBrowser()
                }
                HStack(spacing: 12) {
                    if landscape { Color.clear.frame(width: 40) }
                    TrackFields(track: nil, width: size.width, landscape: landscape)
                    Text("时长").frame(width: 52, alignment: .trailing).opacity(player.selecting ? 0 : 1)
                }
                .padding(.horizontal, 16).frame(height: 32)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { withAnimation { scroll.scrollTo(edge: .top) } }
                Divider().padding(.bottom, 4)
                songScroll
            }
            .padding(.top, 36)
            .padding(.horizontal, landscape ? min(36, max(0, size.width * 0.04 - 22)) : 0)
            .frame(maxWidth: 1200)
            .background(alignment: .top) {
                if landscape, let first = songs.first {
                    Cover(track: first, pixels: 256).scaleEffect(1.15).blur(radius: 64).opacity(0.15)
                        .frame(height: min(88, size.height * 0.11) + size.height * 0.1 + 50)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                }
            }
        } else {
            songScroll
        }
    }

    private var songScroll: some View {
        let columns = size.width < 720 ? 6 : max(8, Int((size.width / 200).rounded()) * 2)
        let unit = size.width / CGFloat(columns)
        let bands = page.list ? [] : WallBand.pack(songs.count, columns: columns)
        func locate(_ animated: Bool) {
            guard let index = songs.firstIndex(where: { $0.id == player.current?.id }) else { return }
            let target = page.list ? index : bands.last(where: { $0.id <= index })?.id ?? 0
            withAnimation(animated ? .smooth(duration: 0.4) : nil) {
                scroll.scrollTo(id: target, anchor: .center)
            }
        }
        return ScrollView {
            LazyVStack(spacing: page.list ? 5 : 0) {
                if page.list {
                    ForEach(songs.indices, id: \.self) { index in
                        entry(index: index) { row(songs[index]) }.id(index)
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
                                           edge: CGFloat(max(slot.w, slot.h)) * unit)
                                        .frame(width: CGFloat(slot.w) * unit, height: CGFloat(slot.h) * unit)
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
            .padding(.bottom, page.list ? (player.selecting ? 174 : 102) : 0)
        }
        .scrollPosition($scroll)
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y) } action: { _, y in
            offset = y
        }
        .onAppear {
            if let saved = player.scrollOffsets[page] {
                scroll.scrollTo(y: saved)
            } else {
                locate(false)
            }
        }
        .onDisappear {
            if player.catalog.shelves.contains(page.route.shelf) { player.scrollOffsets[page] = offset }
        }
        .onChange(of: player.current?.id) {
            if player.active.shelf == page.route.shelf { locate(true) }
        }
        .onChange(of: player.locateRequest) { locate(true) }
    }

    @ViewBuilder
    private func entry(index: Int, @ViewBuilder content: () -> some View) -> some View {
        let track = songs[index]
        let item = content().contextMenu {
            if player.canManage && !player.selecting { TrackMenu(track: track) }
            if track.library == .online {
                Menu("下载") {
                    Button("128kbps") { player.download(track, quality: .k128) }
                    Button("320kbps") { player.download(track, quality: .k320) }
                    Button("FLAC") { player.download(track, quality: .flac) }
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
                    player.reorder(from: from, to: index, after: page.list ? point.y >= 32 : nil)
                    return true
                } isTargeted: { inside in
                    if inside { dropIndex = index } else if dropIndex == index { dropIndex = nil }
                }
        } else {
            item
        }
    }

    private func row(_ song: Track) -> some View {
        let selected = player.selecting ? player.selection.contains(song.id) : song.id == player.current?.id
        return Button { player.activate(song) } label: {
            HStack(spacing: 12) {
                Cover(track: song, pixels: 128).frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 7))
                TrackFields(track: song, width: size.width, landscape: size.width > size.height)
                Group {
                    if player.selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3)
                    } else {
                        Text(song.duration > 0 ? song.duration.timestamp : "—").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(width: 52, alignment: .trailing)
            }
            .font(.system(size: 14)).lineLimit(1).padding(.horizontal, 16).frame(height: 64)
            .background(Color(red: 0.95, green: 0.66, blue: 0.84).opacity(selected ? 0.22 : 0),
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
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

private struct SelectionBadge: View {
    let selected: Bool
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(selected ? 0 : 0.4)
            if selected { Rectangle().strokeBorder(.pink, lineWidth: 3) }
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title2).foregroundStyle(.white).shadow(radius: 4).padding(10)
        }.allowsHitTesting(false)
    }
}

struct TrackLabel: View {
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(track.title).font(.system(size: 13, weight: .semibold))
            Text(track.artist).font(.system(size: 11)).foregroundStyle(.secondary)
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
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let selected = player.current?.id == track.id
        let big = columns >= 4 && rows >= 3
        let detail = columns > 2 || rows > 2 || selected || hovering
        return Button {
            player.activate(track)
        } label: {
            Cover(track: track, pixels: edge * displayScale <= 512 ? 512 : 896)
                .scaleEffect(hovering ? 1.04 : 1)
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: 0.35),
                                           .init(color: .black.opacity(0.18), location: 0.58),
                                           .init(color: .black.opacity(0.72), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .opacity(detail ? 1 : 0.6)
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
                    .shadow(color: .black.opacity(0.45), radius: 3)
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

private struct TrackMenu: View {
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        if Importer.formats.contains(track.url.pathExtension.lowercased()) {
            Button("编辑歌曲信息…") { player.editing = track }
        }
        Button("选择多首歌曲") { player.select(track) }
        Divider()
        Button("从曲库移除", role: .destructive) { player.pendingRemoval = [track.id] }
    }
}
