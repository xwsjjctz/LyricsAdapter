# LyricsAdapter for macOS

以 [LyricsAdapter](https://github.com/xwsjjctz/LyricsAdapter) 桌面版为基准的 SwiftUI 原生实现。播放、歌词、海报墙与系统控制不依赖 Electron、浏览器或网络服务。当前可使用本地音乐，完整产品的迁移尚未结束。

## 运行和构建

在 macOS 15 或更新系统上，使用 Swift 6、macOS 15 或更新的 SDK 和 Xcode 命令行工具。进入本文件所在的目录：

```sh
./Build.command                  # 构建 Release、打包并打开 LyricsAdapter.app
./Build.command --package-only   # 构建并打包，不启动
xcrun swift run                  # 或直接从 SwiftPM 运行
```

也可以用 Xcode 打开 `Package.swift`。在 macOS 26 或以上使用相应 SDK 和 Swift 6.2 或以上构建时，播放条使用系统玻璃材质；低版本使用常规材质。打包脚本使用本机临时签名，不涉及安装、公证或发布。

## 本地播放

- 首次启动为空曲库。拖入 MP3、FLAC 或文件夹，也可按 **⌘I** 选择文件，或在 **⌘K** 功能面板中选择“导入文件夹”。扫描按自然顺序先列出当前目录的文件，再进入子目录；不遍历隐藏项或符号链接。单次最多 20,000 个新文件、50,000 个目录。
- 导入后保持暂停。点击海报或列表曲目播放，按空格暂停或继续。**⌘K** 可在瀑布流和列表间切换。浏览分类不改变播放队列。可拖动重排，或右键进入多选；移除只更新曲库索引，不删除文件。
- 点击播放条封面、左上角蓝色按钮或按 **⌘↩** 进出专注模式。点击歌词从该句开始播放；手动滚动停止约 3 秒后恢复跟随。横屏移动鼠标、竖屏移至底部可显示控制条。拖动窗口边缘或使用“窗口”菜单切换横竖屏。
- **⌘← / ⌘→** 上一首、下一首；**← / →** 跳转 5 秒，按住 **⌥** 跳转 30 秒。**↑ / ↓** 调节音量，**M** 静音，**Tab** 切换播放模式。**⌘F** 搜索曲库，**⌘,** 打开设置，**Esc** 退出当前操作。

## 歌词和数据

优先保留旧会话中已指定的歌词文件，再查找同名 UTF-8 TTML、明文 QRC、YRC，尝试 FLAC 内嵌 QRC/YRC、同名 LRC、FLAC 行歌词与系统内嵌歌词。支持常用 TTML 子集、增强 LRC、逐字时间和无时间戳文本按时长均分。单个旁载歌词文件及 FLAC 文本字段上限为 2 MiB。只按需读图像和歌词，不改写音频、标签、封面或歌词。

会话位于 `~/Library/Application Support/LyricsAdapterSwiftUI/session.json`，包含本地路径、曲库、偏好和进度。首次启动且新存档不存在时，会尝试读取旧的 `LyricsAdapterSwiftUIDemo/session.json`，保留真实本地曲目和进度，**不覆盖旧存档**。重启保持暂停。无法解码存档时会提示并停止保存，避免覆盖。原版 Electron 的 `~/.la` 不参与迁移。如要备份，请先退出应用。

## 验证

```sh
xcrun swift build
xcrun swift test

# 可选：只读扫描你选择的真实音乐目录。请选择有可播放曲目的目录。
LYRICSADAPTER_AUDIO_DIR="/path/to/music" xcrun swift test
```

普通测试使用临时目录，不需要音乐库。目录扫描测试仅创建空的目录项，不生成音频。真实曲库测试默认跳过；显式提供路径后，逐首核对导入、开头一段 PCM 解码、歌词时序和 FLAC 标签，抽取曲目静音播放、跳播、切歌、暂停恢复和移除。它使用独立临时会话，不向曲库写入内容。该测试不是逐首完整播放或听感评价。

## 迁移范围

当前有本地播放、海报墙与列表、搜索、基础设置、系统播放控制、菜单栏歌词和专注模式。专注动画按桌面版时序实现；歌词由 SwiftUI TextRenderer 绘制，背景使用 Core Image 或 MeshGradient，未嵌入 AMLL。字形、弹簧、流光和玻璃合成与网页实现可能不同。云端 / WebDAV、在线来源与歌单、歌词匹配及翻译、插件、下载、标签写入等还未迁移。当前结果不能用于认定整机内存已降低 50%。

## 许可与迁出

程序：[GNU GPL 第 3 版](LICENSE)。图标与衍生占位封面：[CC BY 4.0](AppAssets/LICENSE)。上游代码、测试和资源的具体来源及修改记录见 [NOTICES.md](NOTICES.md)。

“帮助 → 来源、许可证与对应源码”可定位应用内的 `Contents/Resources/CorrespondingSource.zip`。解压到空目录即可独立构建。迁出时保留隐藏的 `.gitignore`、可执行构建脚本、源码、测试、资源和许可文件；无需复制 `.build/`、应用包、个人音乐或存档。
