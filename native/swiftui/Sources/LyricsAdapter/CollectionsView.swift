// SPDX-License-Identifier: GPL-3.0-only
// Adapted from LyricsAdapter's collection header, sidebar and selection bar.
// See NOTICES.md for the upstream version, sources and layout changes.
import SwiftUI

struct CollectionSidebar: View {
    @Environment(Player.self) private var player
    let width: CGFloat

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
        .padding(.top, 36).padding(.bottom, 102)
        .frame(width: min(232, max(160, width * 0.19)))
        .background(.white.opacity(0.03))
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
                            if let track = songs.first { Cover(track: track) }
                            else { Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.white.opacity(0.07)) }
                        }
                        .frame(width: edge, height: edge).clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.catalog.title(shelf))
                                .font(.system(size: 14, weight: active ? .semibold : .medium))
                            Text("\(songs.count) 首").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .background(.white.opacity(active ? 0.13 : 0), in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityAddTraits(active ? .isSelected : [])
                .id(shelf)
            }
        } header: {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary).padding(.horizontal, 8)
        }
    }
}

struct CollectionHeading: View {
    @Environment(Player.self) private var player
    let songs: [Track]
    let size: CGSize
    private var landscape: Bool { size.width > size.height }

    var body: some View {
        if landscape {
            let edge = min(88, max(52, min(size.width * 0.076, size.height * 0.11)))
            HStack(spacing: 20) {
                details
                Spacer(minLength: 0)
                if songs.count >= 4 {
                    HStack(spacing: -edge * 0.30) {
                        ForEach(0..<4, id: \.self) { index in
                            Cover(track: songs[index]).frame(width: edge, height: edge)
                                .clipShape(.rect(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.15)))
                                .shadow(color: .black.opacity(0.25), radius: 7, y: 5)
                                .rotationEffect(.degrees([-9.0, -3, 4, 10][index]))
                                .offset(y: index == 1 || index == 2 ? -edge * 0.05 : 0)
                        }
                    }
                    .padding(.trailing, 6)
                } else if let first = songs.first {
                    Cover(track: first).frame(width: edge, height: edge).clipShape(.rect(cornerRadius: 12))
                }
            }
            .padding(.top, min(22, max(10, size.height * 0.02)))
            .padding(.bottom, min(30, max(14, size.height * 0.03)))
            .padding(.horizontal, 16)
        } else {
            let edge = min(220, max(112, size.width * 0.26))
            HStack(alignment: .bottom, spacing: min(32, max(16, size.width * 0.04))) {
                if let first = songs.first {
                    Group {
                        if songs.count >= 4 {
                            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                                ForEach(0..<2, id: \.self) { row in
                                    GridRow {
                                        ForEach(0..<2, id: \.self) { col in
                                            Cover(track: songs[row * 2 + col]).frame(width: edge / 2, height: edge / 2)
                                        }
                                    }
                                }
                            }
                        } else {
                            Cover(track: first)
                        }
                    }
                    .frame(width: edge, height: edge).clipShape(.rect(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.3), radius: 15, y: 10)
                }
                details
                Spacer(minLength: 0)
            }
            .padding(.top, 20).padding(.bottom, 24).padding(.horizontal, 16)
        }
    }

    private var details: some View {
        let title = player.catalog.title(player.shelf)
        let label = Text(title).font(.system(size: landscape
            ? min(34, max(22, min(size.width * 0.032, size.height * 0.046)))
            : min(32, max(24, size.width * 0.0675)), weight: .bold)).lineLimit(2)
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
                    HStack(spacing: 6) { label; Image(systemName: "chevron.down") }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(title)，切换音乐来源")
            }
            if !songs.isEmpty {
                Text(duration.isEmpty ? "\(songs.count) 首歌曲" : "\(songs.count) 首歌曲 · \(duration)")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }

    private var duration: String {
        guard songs.allSatisfy({ $0.duration > 0 }) else { return "" }
        let total = songs.reduce(0) { $0 + $1.duration }
        guard total.isFinite, total / 60 < Double(Int.max) else { return "—" }
        guard total.isFinite, total >= 0, total < Double(Int.max) else { return "" }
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

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(player.catalog.shelves, id: \.self) { shelf in
                    VStack(spacing: 6) {
                        Image(systemName: shelf.playlistID == nil ? "internaldrive" : "music.note.list")
                            .font(.title)
                        Text(player.catalog.title(shelf)).lineLimit(1)
                        Text("\(player.catalog.tracks(shelf).count) 首").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 104, height: 90)
                    .background(.white.opacity(choice == shelf ? 0.17 : 0), in: .rect(cornerRadius: 12))
                }
            }
            Text("松开 ⌘ 确认 · Shift 反向 · Esc 取消").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16).playerGlass(radius: 22)
    }
}
