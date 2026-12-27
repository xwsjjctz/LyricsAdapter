# LyricsAdapter for macOS

[LyricsAdapter](../../README.md) 的 macOS 原生版使用 SwiftUI 和 AppKit 构建。本地播放支持离线使用，音乐源插件通过系统内置的 JavaScriptCore 运行，无需安装 Electron 或 Node.js。

![原生播放器横屏列表和歌单侧栏](../../docs/images/list.webp)

## 运行和构建

要求 macOS 15+、Swift 6.1+ 和相应 Xcode 命令行工具。在本目录运行：

```sh
./Build.command                  # 构建 Release、打包并打开 LyricsAdapter.app
./Build.command --package-only   # 构建并打包，不启动
xcrun swift run                  # 或直接从 SwiftPM 运行
```

可以用 Xcode 打开 `Package.swift`。从 Git 检出时，SwiftPM 按 `Package.resolved` 获取 GRDB.swift、MelismaKit 和 Sparkle。应用内的 `CorrespondingSource.zip` 包含 GRDB.swift 和 MelismaKit 的源码及资源，用它离线构建时会跳过 Sparkle。

本地打包默认使用临时签名，不安装、不公证、不发布。仓库的 [macOS 发布流程](../../.github/workflows/release.yml) 面向 Apple Silicon。启用签名的发布构建还会生成应用内更新所需的文件。

在 macOS 26 或以上、使用对应 SDK 和 Swift 6.2 或以上构建时，播放栏、音量浮层、搜索、设置和歌单切换器使用 AppKit 的 `NSGlassEffectView`。较早的系统使用常规材质。开启系统「降低透明度」后使用不透明底色。

系统控件的外观还取决于可执行文件的链接 SDK 版本。`Package.swift` 从 `SDKROOT` 读取所用 macOS SDK，避免 Swift Build 将最低部署版本误作 SDK 版本。若新系统中设置分段仍是矩形，可用 `xcrun vtool -show-build LyricsAdapter.app/Contents/MacOS/LyricsAdapter` 核对 `minos` 为 15.0、`sdk` 为实际构建 SDK。

## 本地播放

- 没有可恢复的曲库时，首次启动显示导入入口。拖入 MP3、FLAC、M4A 或文件夹，也可按 **⌘I** 选文件，或在 **⌘K** 命令面板中选择“导入文件夹”。扫描按自然顺序先列出当前目录的文件，再进入子目录；跳过隐藏项和符号链接。单次最多 20,000 个新文件、50,000 个目录。
- 首次导入与重启保持暂停。点击海报或列表曲目播放，按空格暂停或继续。按 **⌘K** 打开命令面板，切换瀑布流和列表，或选择“黑白切换”切换深浅色。切换时按视口顶部曲目对齐两种布局，封面跟随曲目移动；列表页头四张封面在横屏展开，竖屏拼成方格。开启系统“减少动态效果”后仍保留曲目定位。列表根据侧栏以外的可用宽度显示艺术家、专辑列；窄窗下歌手和专辑移到歌名下方。浏览来源、分类或搜索不会替换正在播放的队列。可拖动重排本地曲目，右键进入多选；移除只更新索引，不删除文件。
- 打开已有曲库时，会在后台只读检查标签不完整的本地 MP3、FLAC 和 M4A，按字段补齐歌名、歌手和专辑。旧版用文件名和“未知歌手”代替的记录不必重新导入。补全结果保存在原生曲库，找不到文件或标签时保留原记录，不改写音频。
- 右键本地曲目 → **编辑歌曲信息** → **导出副本**。仅编辑标题、歌手、专辑，须明确选择一个同格式、尚不存在的新文件。原件只读，其他字段、封面和音频数据原样复制。不安全的 ID3 扩展头、标签级去同步、页脚等会拒绝导出。
- 点击播放条封面、左上角蓝色按钮或按 **⌘↩** 进出专注模式。点击歌词从该句播放；手动滚动停止约 3 秒后恢复跟随。横屏移动鼠标、竖屏移至底部可显示控制条。竖屏按住进度条或音量条时轨道加粗；拖动进度时预览时间，松开后跳播，音量则实时变化。
- macOS 27 的蓝色专注按钮与系统红绿灯等间距，失焦时变灰；悬停显示箭头，进入全屏后隐藏。
- 菜单栏歌词随应用常驻，不再需要设置开关。无曲目时显示 LyricsAdapter，前奏和无同步歌词时显示歌名。已唱部分标黄，暂停保留进度。鼠标移入歌词可直接点击上一首、播放或暂停、下一首；移出恢复歌词。隐藏或最小化窗口不影响歌词更新。
- **⌘← / ⌘→** 上一首、下一首；**← / →** 跳转 5 秒，按住 **⌥** 跳转 30 秒。**↑ / ↓** 音量，**M** 静音，**Tab** 播放模式。**⌘F** 打开音乐库搜索，**⌘,** 设置，**Esc** 退出当前操作。

## 歌单与云端曲库

横屏列表的左侧分为音乐库和歌单。竖屏下，点击曲库标题旁的箭头即可切换。按 **⌘K → Tab → 管理歌单显示**，点歌单即可隐藏或恢复。设置保存在本机，隐藏歌单会保留当前播放队列。按 **Esc** 返回功能列表。

- **123 网盘 / WebDAV**。在「设置 → 云端」填写 HTTPS 目录地址、用户名和应用密码，点击「测试并保存」。123 网盘提供预设地址。连接信息存入本机钥匙串，之后可用「使用已存连接」重新扫描。清除连接会保留远程文件。
- **Google Drive**。保存 OAuth Client ID 和可选的 Client Secret，在浏览器中完成授权。选择音乐文件夹或填写文件夹 ID，点击「扫描并同步曲库」。

WebDAV 以只读方式递归扫描 MP3、FLAC 和 M4A，使用 Basic 认证，仅回环地址允许 HTTP。请填写最终目录地址，扫描不会跟随目录重定向。上限为 20,000 首、4,096 个目录，单次响应最多 8 MiB，累计最多 64 MiB。

## 插件与在线音乐

在「设置 → 插件」从官方插件源安装，也可选择本地 `.laplugin` 文件。确认来源后开启插件。插件可以发起 HTTPS 请求并访问自己的配置与钥匙串密钥，请仅安装可信插件。

QQ 音乐和网易云音乐可从「登录 / Cookie」入口扫码或验证 Cookie。登录后，启用且支持歌单的音源会加载个人歌单。按 **⌘K** 搜索在线歌曲，右键可选择下载音质和保存位置。下载可以取消，已有文件会保留。在线播放使用 AVPlayer，按需请求音频分段。

## 更新

在「设置 → 通用」查看版本和检查更新。签名发布包通过 Sparkle 自动检查更新，也可选择自动下载。0.x 和带预发布后缀的版本接收预发布及正式更新，正式版只接收正式更新。本地临时签名构建通过 GitHub Releases 手动检查。

签名发布需要 GitHub Actions 的 `SPARKLE_PUBLIC_ED_KEY` 和 `SPARKLE_ED_PRIVATE_KEY`。发布流程先构建独立的迁移助手，再把助手 ZIP 的 SHA-256 和 Sparkle 公钥写入主应用。公证后，流程用空数据检查两个签名应用能否通信，并对主应用 ZIP 签名和验签。Release 公开后才更新 `sparkle-feed` 分支上的 `appcast.xml`，首次发布自动创建该分支。清单同时保留两种通道，预发布不依赖 GitHub 的 Latest 标记。

本机验证正式签名和公证时，可设置 `APPLE_KEYCHAIN_PROFILE`、`SPARKLE_KEYCHAIN_ACCOUNT` 和预期的 `SPARKLE_PUBLIC_ED_KEY`，保留私钥在钥匙串中。先在仓库根目录运行 `node scripts/buildMacMigration.cjs`，再运行 `bash native/swiftui/Build.command --release --output-dir ../../release`。两个命令会向 Apple 提交公证并写入本地 `release/`，不会创建 GitHub Release。验证前请另存同名旧产物。

## 歌词和数据

M4A 通过 AVFoundation 读取 iTunes 标签、内嵌封面和歌词，支持 AAC 和 ALAC。标签副本导出仍限 MP3 和 FLAC。

优先保留旧会话已指定的歌词文件，再查找同名 UTF-8 TTML、明文 QRC、YRC，尝试 FLAC / MP3 内嵌 QRC 或 YRC、同名 LRC、内嵌行歌词与系统歌词。支持常用 TTML 子集、增强 LRC、逐字时间和无时间戳文本按时长均分。无时间戳文本的均分仅用于专注模式。菜单栏通过 `StatusLyricsAppKit` 直接使用 AppKit，按逐字时间或相邻行时间推进，长句按 24 个组合字符滚动，不启动 Node。默认使用 MelismaKit 的 Metal 歌词，静态背景为 Core Image；可在**设置 → 实验性 → 专注模式**中选择动态流光。无 Metal、缺着色器资源或设置环境变量 `LA_DISABLE_MELISMA=1` 时回退到 SwiftUI TextRenderer 和 MeshGradient。MelismaKit 1.2.0 无行间距接口，调整默认行距时仅歌词回退。

原生版将曲库、歌单引用、偏好和播放进度保存在 `~/Library/Application Support/LyricsAdapterSwiftUI/library.sqlite`，插件位于同级的 `Plugins/` 目录。备份前请退出应用。

### 首次迁移

已有 `library.sqlite` 时直接使用该库。首次创建数据库时，按以下顺序尝试恢复数据。

1. 同目录的 `session.json`。
2. 旧版 `~/Library/Application Support/LyricsAdapterSwiftUIDemo/session.json`。
3. 没有上述存档时，以只读方式从 Electron 的 `~/.la/state.sqlite3` 导入本地曲目引用、部分偏好和播放进度。

迁移不会改写 Electron 数据或复制音乐文件。两个版本之后独立保存。旧版原生存档损坏或无法解码时，应用会提示并停止保存，保留原有文件。远程播放后重启会恢复上次本地位置并保持暂停。

### 从 Electron 导入账户和插件

签名发布包检测到旧版云端配置或插件时会提示一次。也可随时选择「LyricsAdapter → 从 Electron 导入账户和插件…」。确认后才会从 GitHub 下载对应版本的签名助手（约 110 MB）。助手仅在本机读取旧版数据，系统可能请求钥匙串访问权限。核对来源后再确认导入。

- 导入 WebDAV、Google Drive 配置和授权，以及兼容插件的代码、设置和登录信息。密码、令牌及插件凭据保存在本机钥匙串。已有账户、同 ID 插件和未绑定到已安装插件的凭据都会跳过。
- 导入的插件默认停用。信任所列插件时可选择「保留原启用状态」。有失败项时可在菜单重试，原数据仍在。
- 仅为新导入的账户恢复可用的云端曲目引用，保留当前播放队列。远端列表只在本次会话中恢复，认证头和临时链接不会写入曲库。重启后可在「设置 → 云端」重新连接或同步。

## 验证

```sh
xcrun swift build
xcrun swift test
# 可选：只读访问明确指定的真实音乐目录
LYRICSADAPTER_AUDIO_DIR="/path/to/music" xcrun swift test
```

普通测试使用临时目录、内存凭据、离线响应、静音测试夹具与自写匿名插件。真实曲库测试逐首核对导入、开头一段 PCM 解码、歌词时序、逐字歌词映射、MP3 / FLAC 标签与旧版占位记录的补全结果，抽样静音播放、跳播、切歌、暂停恢复和移除。标签导出只在测试目录的副本上进行。可选回环验收设置 `LYRICSADAPTER_LOOPBACK_PORT`，仅连接 127.0.0.1 上临时搭建的 Depth 1、Range 音频服务，测试凭据为 loopback / loopback。不要指向生产服务。

## 与 Electron 版的差异

两端在标签编辑、歌词匹配和插件能力上仍有差异。原生版的标签编辑器导出副本。插件能否在原生版运行取决于其声明的接口及 JavaScriptCore 宿主支持。SQLite 负责持久化，运行时仍会载入本地曲目索引。

## 许可与迁出

本项目代码：[GPLv3](LICENSE)。GRDB.swift 为 MIT，MelismaKit 为 AGPLv3，组合及对应源码义务、修改和来源详见 [NOTICES.md](NOTICES.md)。图标与占位封面：[CC BY 4.0](AppAssets/LICENSE)。

“帮助 → 来源、许可证与对应源码”可定位 `Contents/Resources/CorrespondingSource.zip`。迁出时保留构建脚本的可执行位、隐藏的 `.gitignore`、清单、锁文件、`Packaging/`、源码、测试、资源和许可；若从分发源码迁出，请同时保留 `Vendor/`。不需要复制 `.build/`、应用包、个人音乐或存档。
