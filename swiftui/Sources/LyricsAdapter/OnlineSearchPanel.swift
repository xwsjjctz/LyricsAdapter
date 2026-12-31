// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension RemoteSong {
    static func online(_ song: PluginSong, from pluginID: String,
                       using service: PluginService = .shared) -> RemoteSong? {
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

extension RemotePlaylist {
    static func online(_ songs: [PluginSong], from pluginID: String,
                       using service: PluginService = .shared) -> Self {
        Self(songs.compactMap { RemoteSong.online($0, from: pluginID, using: service) })
    }
}

struct OnlineQualityPicker: View {
    @Environment(Player.self) private var player

    var body: some View {
        let english = L10n.resolvedLanguage(for: player.language) == .en
        Picker(english ? "Online audio quality" : "在线音质", selection: Binding(
            get: { player.preferences.onlineQuality ?? .k320 },
            set: { value in
                player.preferences.onlineQuality = value == .k320 ? nil : value
                player.save()
            }
        )) {
            Text("128 kbps").tag(PluginQuality.k128)
            Text("320 kbps").tag(PluginQuality.k320)
            Text("FLAC").tag(PluginQuality.flac)
            Text("M4A").tag(PluginQuality.m4a)
        }
        .pickerStyle(.menu)
    }
}

/// Search is explicit. Resolving an audio URL is deferred until play or download.
struct OnlineSearchPanel: View {
    @Environment(Player.self) private var player
    @State private var results: [RemoteSong] = []
    @State private var query = ""
    @State private var source = ""
    @State private var plugins: [PluginInfo] = []
    @State private var status = "正在读取音乐源…"
    @State private var task: Task<Void, Never>?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("在线搜索").font(.title3.bold())
                Spacer()
                IconButton(symbol: "xmark", label: "关闭在线搜索") { player.panel = nil }
            }
            Divider()
            if !plugins.isEmpty {
                Picker("音乐源", selection: $source) {
                    ForEach(plugins) { Text(verbatim: $0.name).tag($0.id) }
                }.disabled(task != nil)
                OnlineQualityPicker()
                HStack {
                    TextField("搜索歌曲、歌手或专辑", text: $query).focused($typing)
                        .onSubmit(search).disabled(task != nil)
                    if let task {
                        ProgressView().controlSize(.small)
                        Button("取消") { task.cancel() }
                    } else {
                        Button("搜索", action: search).buttonStyle(.borderedProminent)
                            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            if plugins.isEmpty { Button("管理音乐源插件") { player.panel = .settings } }
            if results.isEmpty {
                Spacer()
            } else {
                List(results, id: \.track.id) { entry in
                    Button {
                        player.addOnlineSong(entry, playNow: true)
                    } label: {
                        HStack {
                            Text(entry.track.title)
                            Spacer()
                            Text(entry.track.artist).foregroundStyle(.secondary)
                        }.lineLimit(1).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("添加到在线曲库") { player.addOnlineSong(entry, playNow: false) }
                        Menu("下载") {
                            ForEach([PluginQuality.k128, .k320, .flac, .m4a], id: \.self) { quality in
                                Button(quality == .flac || quality == .m4a ? quality.rawValue.uppercased() : "\(quality.rawValue)kbps") {
                                    player.download(entry.track, quality: quality, from: RemotePlaylist([entry]))
                                }
                            }
                        }.disabled(player.downloadProgress != nil)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onChange(of: source) { results = [] }
        .padding(20)
        .task {
            do {
                plugins = try await PluginService.shared.list().filter { $0.canSearch && $0.canStream }
                source = plugins.first?.id ?? ""
                status = plugins.isEmpty ? "请先安装并启用支持搜索和播放的音乐源插件。" : ""
                typing = true
            } catch { status = error.localizedDescription }
        }
        .onDisappear { task?.cancel() }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = source
        guard task == nil, !text.isEmpty, !id.isEmpty else { return }
        status = ""
        results = []
        task = Task {
            defer { task = nil }
            do {
                let songs = try await PluginService.shared.search(pluginID: id, query: text)
                try Task.checkCancellation()
                guard !songs.isEmpty else { status = "没有找到歌曲"; return }
                var seen = Set<String>()
                results = songs.filter { seen.insert($0.songmid).inserted }
                    .compactMap { RemoteSong.online($0, from: id) }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
