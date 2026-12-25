# LyricsAdapter for macOS

以 [LyricsAdapter](https://github.com/xwsjjctz/LyricsAdapter) 桌面版为基准的 SwiftUI 原生播放器。无需 Electron、浏览器或父仓库；本地播放无需 Node 或网络服务。完整产品的迁移尚未结束。

## 运行和构建

要求 macOS 15+、Swift 6.1+ 和相应 Xcode 命令行工具。在本目录运行：

```sh
./Build.command                  # 构建 Release、打包并打开 LyricsAdapter.app
./Build.command --package-only   # 构建并打包，不启动
xcrun swift run                  # 或直接从 SwiftPM 运行
```

可用 Xcode 打开 `Package.swift`。从 Git 检出时，SwiftPM 首次构建下载锁定的 GRDB.swift 7.12.1 与 MelismaKit 1.2.0。应用内的 `CorrespondingSource.zip` 已含这两项依赖所需的源码和资源，解压到空目录后可离线构建。打包脚本使用本机临时签名，不安装、不公证、不发布。在 macOS 26 或以上使用相应 SDK 和 Swift 6.2 或以上构建时启用系统玻璃，低版本使用常规材质。播放条、音量浮层、搜索、设置和歌单切换直接使用 AppKit 的 `NSGlassEffectView`，不加载 Electron 的 `.node` 模块。开启系统“降低透明度”时使用不透明底色。

系统控件的外观还取决于可执行文件的链接 SDK 版本。`Package.swift` 从 `SDKROOT` 读取所用 macOS SDK，避免 Swift Build 将最低部署版本误作 SDK 版本。若新系统中设置分段仍是矩形，可用 `xcrun vtool -show-build LyricsAdapter.app/Contents/MacOS/LyricsAdapter` 核对 `minos` 为 15.0、`sdk` 为实际构建 SDK。

## 本地播放

- 首次启动为空曲库。拖入 MP3、FLAC 或文件夹，也可按 **⌘I** 选文件，或在 **⌘K** 命令面板中选择“导入文件夹”。扫描按自然顺序先列出当前目录的文件，再进入子目录；跳过隐藏项和符号链接。单次最多 20,000 个新文件、50,000 个目录。
- 首次导入与重启保持暂停。点击海报或列表曲目播放，按空格暂停或继续。按 **⌘K** 打开命令面板，切换瀑布流和列表，或选择“黑白切换”切换深浅色。切换时按视口顶部曲目对齐两种布局，封面跟随曲目移动；列表页头四张封面在横屏展开，竖屏拼成方格。开启系统“减少动态效果”后仍保留曲目定位。列表根据侧栏以外的可用宽度显示艺术家、专辑列；窄窗下歌手和专辑移到歌名下方。浏览来源、分类或搜索不会替换正在播放的队列。可拖动重排本地曲目，右键进入多选；移除只更新索引，不删除文件。
- 打开已有曲库时，会在后台只读检查标签不完整的本地 MP3 和 FLAC，按字段补齐歌名、歌手和专辑。旧版用文件名和“未知歌手”代替的记录不必重新导入。补全结果保存在原生曲库，找不到文件或标签时保留原记录，不改写音频。
- 右键本地曲目 → **编辑歌曲信息** → **导出副本**。仅编辑标题、歌手、专辑，须明确选择一个同格式、尚不存在的新文件。原件只读，其他字段、封面和音频数据原样复制。不安全的 ID3 扩展头、标签级去同步、页脚等会拒绝导出。
- 点击播放条封面、左上角蓝色按钮或按 **⌘↩** 进出专注模式。点击歌词从该句播放；手动滚动停止约 3 秒后恢复跟随。横屏移动鼠标、竖屏移至底部可显示控制条。竖屏按住进度条或音量条时轨道加粗；拖动进度时预览时间，松开后跳播，音量则实时变化。
- macOS 27 的蓝色专注按钮与系统红绿灯等间距，失焦时变灰；悬停显示箭头，进入全屏后隐藏。
- 菜单栏歌词随应用常驻，不再需要设置开关。无曲目时显示 LyricsAdapter，前奏和无同步歌词时显示歌名。已唱部分标黄，暂停保留进度。鼠标移入歌词可直接点击上一首、播放或暂停、下一首；移出恢复歌词。隐藏或最小化窗口不影响歌词更新。
- **⌘← / ⌘→** 上一首、下一首；**← / →** 跳转 5 秒，按住 **⌥** 跳转 30 秒。**↑ / ↓** 音量，**M** 静音，**Tab** 播放模式。**⌘F** 搜索当前曲库，**⌘,** 设置，**Esc** 退出当前操作。

## 云端、在线与更新

- **设置 → 云端 → WebDAV**：使用 HTTPS 目录地址与 Basic 认证（仅回环可用 HTTP）。只读递归扫描 MP3 / FLAC，逐级 PROPFIND，拒绝目录重定向。上限 20,000 首、4,096 个目录；单次响应 8 MiB、累计 64 MiB。成功后将连接信息保存到本机钥匙串，只有用户主动操作才读取。下次用“使用已存连接”重新扫描。清除连接不删除远端文件。
- **设置 → 插件 → 安装本地插件**：仅支持受信任的本地 JSON `.laplugin`、API v1 的 `createPlugin` 匿名搜索、音源及歌词子集。安装或替换需确认并单独启用。校验摘要不能证明作者身份。**独立 Node 进程不是安全沙箱，只安装可信插件。** 启用调用需要已安装支持 `--permission` 的 Node.js（建议 24；查找 /opt/homebrew/bin、/usr/local/bin 和 /usr/bin），程序不下载插件或 Node。每次请求独立运行，30 秒超时；普通本地播放不启动 Node。
- 从菜单或 **⌘K → 在线搜索** 使用已启用的音乐源。在线播放时按需解析地址、加载公开 HTTPS 封面和插件歌词。右键在线曲目选下载音质，选择未被占用的路径；支持 MP3 / FLAC 下载后导入。播放用 AVPlayer 和按需 Range 读取，要求 206 及有效 Content-Range；自有分段缓存最多 4 × 256 KiB，另有一个在途分段和系统缓冲。下载可取消，不覆盖已有文件。
- **设置 → 通用 → 检查更新**：从应用包启动，手动检查官方 GitHub Releases。仅匹配 `LyricsAdapter-SwiftUI-<version>-mac-<arm64|x64|universal>.dmg`，有合适版本时打开官方发布页，不将 Electron 包作为原生更新。未配置自动安装或签名发布渠道。

## 歌词和数据

优先保留旧会话已指定的歌词文件，再查找同名 UTF-8 TTML、明文 QRC、YRC，尝试 FLAC / MP3 内嵌 QRC 或 YRC、同名 LRC、内嵌行歌词与系统歌词。支持常用 TTML 子集、增强 LRC、逐字时间和无时间戳文本按时长均分。无时间戳文本的均分仅用于专注模式。菜单栏通过 `StatusLyricsAppKit` 直接使用 AppKit，按逐字时间或相邻行时间推进，长句按 24 个组合字符滚动，不启动 Node。默认使用 MelismaKit 的 Metal 歌词，静态背景为 Core Image；可在**设置 → 实验性 → 专注模式**中选择动态流光。无 Metal、缺着色器资源或设置环境变量 `LA_DISABLE_MELISMA=1` 时回退到 SwiftUI TextRenderer 和 MeshGradient。MelismaKit 1.2.0 无行间距接口，调整默认行距时仅歌词回退。

原生数据在 `~/Library/Application Support/LyricsAdapterSwiftUI/`。本地曲库、歌单引用、偏好和进度存于 `library.sqlite`，插件独立存于 `Plugins/`。首次没有数据库时，先读取同目录 `session.json`；若该文件不存在，才尝试旧的 `LyricsAdapterSwiftUIDemo/session.json`。不覆盖旧存档，无法读取、损坏或未知的存档会提示并停止保存。原版 Electron 的 `~/.la` 不参与迁移。远端列表、认证头、在线结果与临时播放地址不入库；远程播放后重启恢复上次本地位置并保持暂停。备份前请退出应用。

## 验证

```sh
xcrun swift build
xcrun swift test
# 可选：只读访问明确指定的真实音乐目录
LYRICSADAPTER_AUDIO_DIR="/path/to/music" xcrun swift test
```

普通测试使用临时目录、内存凭据、离线响应、静音测试夹具与自写匿名插件。真实曲库测试逐首核对导入、开头一段 PCM 解码、歌词时序、逐字歌词映射、MP3 / FLAC 标签与旧版占位记录的补全结果，抽样静音播放、跳播、切歌、暂停恢复和移除。标签导出只在测试目录的副本上进行。可选回环验收设置 `LYRICSADAPTER_LOOPBACK_PORT`，仅连接 127.0.0.1 上临时搭建的 Depth 1、Range 音频服务，测试凭据为 loopback / loopback。不要指向生产服务。

## 迁移边界

尚未完整支持真实平台的登录、通用 activate 插件、歌单同步、翻译、自动匹配歌词、插件在线安装更新、WebDAV 元数据与地址续期、下载后补写标签、签名自动更新。字形动效、背景与玻璃合成仍需和桌面版在前台逐项对照。曲库虽然改为 SQLite，当前仍载入全部本地曲目索引。测试不能证明全曲听感等价或整机内存已降低 50%。

## 许可与迁出

本项目代码：[GPLv3](LICENSE)。GRDB.swift 为 MIT，MelismaKit 为 AGPLv3，组合及对应源码义务、修改和来源详见 [NOTICES.md](NOTICES.md)。图标与占位封面：[CC BY 4.0](AppAssets/LICENSE)。

“帮助 → 来源、许可证与对应源码”可定位 `Contents/Resources/CorrespondingSource.zip`。迁出时保留构建脚本的可执行位、隐藏的 `.gitignore`、清单、锁文件、`Packaging/`、源码、测试、资源和许可；若从分发源码迁出，请同时保留 `Vendor/`。不需要复制 `.build/`、应用包、个人音乐或存档。
