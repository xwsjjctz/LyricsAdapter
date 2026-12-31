// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers

struct TagCopySheet: View {
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var ready = false
    @State private var errorMessage = ""
    @State private var export: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("编辑歌曲信息").font(.title3.bold())
            Form {
                TextField("标题", text: $title)
                TextField("歌手", text: $artist)
                TextField("专辑", text: $album)
            }
            .disabled(!ready || export != nil)
            Text("仅导出新副本，不修改原件或覆盖已有文件。").font(.callout).foregroundStyle(.secondary)
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
            HStack {
                if export != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { export?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("导出副本…", action: choose).keyboardShortcut(.defaultAction)
                    .disabled(!ready || export != nil)
            }
        }
        .frame(minWidth: 260, idealWidth: 330, maxWidth: 420).padding(20)
        .task {
            let fields = await AudioTagEditor.fields(at: track.url)
            guard !Task.isCancelled else { return }
            title = fields["TITLE"] ?? track.title
            artist = fields["ARTIST"] ?? (track.artist == "未知歌手" ? "" : track.artist)
            album = fields["ALBUM"] ?? track.album
            ready = true
        }
        .onDisappear { export?.cancel() }
    }

    private func choose() {
        let panel = NSSavePanel()
        let ext = track.url.pathExtension
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue = track.url.deletingPathExtension().lastPathComponent + " 副本." + ext
        guard panel.runModal() == .OK, let target = panel.url else { return }
        errorMessage = ""
        export = Task {
            defer { export = nil }
            do {
                try await AudioTagEditor.exportCopy(of: track.url, to: target, title: title, artist: artist, album: album)
                dismiss()
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}
