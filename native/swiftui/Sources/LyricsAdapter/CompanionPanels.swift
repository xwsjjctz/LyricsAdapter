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
            Text("改编自 xwsjjctz 与 LyricsAdapter 贡献者的开源项目。程序按 GNU GPL 第 3 版提供，不附带担保。")
            Link("上游参考版本 70a7380", destination: URL(string: "https://github.com/xwsjjctz/LyricsAdapter/tree/70a7380")!)
            Text("从上游移植海报墙、曲库扫描、专注动画、歌词时序和部分测试。窗口、播放器、歌词绘制与系统控制采用 macOS 原生实现，未嵌入网页或第三方歌词引擎。")
            Text("应用图标由 xwsjjctz / LyricsAdapter 贡献者提供。原图经缩放转为 ICNS，裁剪版转为 WebP 作为占位封面。")
            Link("图标许可 · CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            Divider()
            if let archive = Bundle.main.url(forResource: "CorrespondingSource", withExtension: "zip") {
                Button("在访达中查看声明、许可与对应源码") {
                    NSWorkspace.shared.activateFileViewerSelecting([archive])
                }
                Text("同目录包含 NOTICES.md、LICENSE 和 AppIcon-LICENSE。").font(.caption)
            } else {
                Text("源码运行版：详见原生项目根目录的 NOTICES.md、LICENSE 和 AppAssets/LICENSE。")
            }
        }.textSelection(.enabled)
    }
}
