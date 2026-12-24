// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

private struct DetailPanel<Content: View>: View {
    @Environment(Player.self) private var player
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.bold())
                Spacer()
                IconButton(symbol: "xmark", label: "关闭") { player.panel = nil }
            }.padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }
    }
}

struct CreditsView: View {
    var body: some View {
        DetailPanel(title: "来源与许可证") {
            Text("LyricsAdapter · SwiftUI").font(.title2.bold())
            Text("改编自 xwsjjctz 与 LyricsAdapter 贡献者的开源项目。本项目代码按 GNU GPL 第 3 版提供，不附带担保。")
            Link("上游参考版本 70a7380", destination: URL(string: "https://github.com/xwsjjctz/LyricsAdapter/tree/70a7380")!)
            Text("从桌面版移植海报墙、曲库扫描、专注动画、歌词时序、音乐源协议和部分测试。窗口与播放采用 macOS 原生实现。")
            Link("GRDB.swift 7.12.1 · MIT", destination: URL(string: "https://github.com/groue/GRDB.swift/tree/v7.12.1")!)
            Link("MelismaKit 1.2.0 · AGPLv3", destination: URL(string: "https://github.com/kmgcc/melismakit/tree/v1.2.0")!)
            Text("Metal 歌词与流光由 MelismaKit 提供，包含对 AMLL 的原生改写。组合程序适用 AGPLv3 的网络交互条款。许可、声明与对应源码随应用提供。")
            Text("应用图标由 xwsjjctz / LyricsAdapter 贡献者提供。原图经缩放转为 ICNS，裁剪版转为 WebP 作为占位封面。")
            Link("图标许可 · CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            Divider()
            if let archive = Bundle.main.url(forResource: "CorrespondingSource", withExtension: "zip") {
                Button("在访达中查看声明、许可与对应源码") {
                    NSWorkspace.shared.activateFileViewerSelecting([archive])
                }
                Text("同目录包含 NOTICES.md、LICENSE、AppIcon-LICENSE、GRDB-LICENSE、MelismaKit-LICENSE 和 MelismaKit-NOTICE。").font(.caption)
            } else {
                Text("源码运行版：详见原生项目根目录的 NOTICES.md、LICENSE 和 AppAssets/LICENSE。")
            }
        }.textSelection(.enabled)
    }
}
