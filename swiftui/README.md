# LyricsAdapter for macOS

[LyricsAdapter](../README.md) 的 macOS 原生版使用 SwiftUI 和 AppKit 构建。本地播放支持离线使用，音乐源插件通过系统内置的 JavaScriptCore 运行，无需安装 Electron 或 Node.js。

![原生播放器横屏列表和歌单侧栏](../docs/images/list.webp)

## 运行和构建

> 使用应用内的对应源码时，请从解压目录运行下方的 SwiftPM 命令。以 `../` 开头的文档、截图与发布入口只在完整仓库中提供，离线构建所需清单、依赖与许可都在源码包内。

要求 macOS 15+、Swift 6.1+ 和相应 Xcode 命令行工具。完整仓库从根目录执行 `npm run swift:dev` 启动调试版，`npm run swift:build` 生成 Apple Silicon 应用包 `swiftui/LyricsAdapter.app`。无 npm 环境或使用分发源码时，进入包含 `Package.swift` 的目录直接运行以下命令。

```sh
./Build.command                  # 构建 Release、打包并打开 LyricsAdapter.app
./Build.command --package-only   # 构建并打包，不启动
xcrun swift run                  # 或直接从 SwiftPM 运行
```

可以用 Xcode 打开 `Package.swift`。从 Git 检出时，SwiftPM 按 `Package.resolved` 获取 GRDB.swift、MelismaKit 和 Sparkle。应用内的 `CorrespondingSource.zip` 包含 GRDB.swift 和 MelismaKit 的源码及资源，用它离线构建时会跳过 Sparkle。

本地打包默认使用临时签名，不安装、不公证、不发布。仓库的 [macOS 发布流程](../scripts/release/buildMacRelease.sh) 面向 Apple Silicon。手动安装只需下载 DMG。签名构建保留 Sparkle 与旧版 Electron 共同使用的应用 ZIP，以及自动升级所需的迁移和恢复 ZIP。

在 macOS 26 或以上、使用对应 SDK 和 Swift 6.2 或以上构建时，播放栏、音量浮层、搜索、设置和歌单切换器使用 AppKit 的 `NSGlassEffectView`。较早的系统使用常规材质。开启系统「降低透明度」后使用不透明底色。

系统控件的外观还取决于可执行文件的链接 SDK 版本。`Package.swift` 从 `SDKROOT` 读取所用 macOS SDK，避免 Swift Build 将最低部署版本误作 SDK 版本。若新系统中设置分段仍是矩形，可用 `xcrun vtool -show-build LyricsAdapter.app/Contents/MacOS/LyricsAdapter` 核对 `minos` 为 15.0、`sdk` 为实际构建 SDK。

### 调试与隔离

开发版和安装版共用当前用户的数据与钥匙串。需要全新资料时请使用独立 macOS 用户，在该账户内构建或启动副本。退出应用后再备份「歌词和数据」一节列出的目录。启动问题先看终端、Xcode 调试控制台和应用内提示。专注模式渲染异常可用 `LA_DISABLE_MELISMA=1 npm run swift:dev` 对照系统绘制路径。

本机 `npm test` 和 `npm run check` 都通过 SwiftPM 构建并运行测试。打包后另查资源、应用签名和对应源码，详见[调试指南](../docs/DEBUGGING.md)及下文「验证」。

## 本地播放

海报墙随可用宽度拼排封面，当前曲目展开显示信息。按 **⌘L** 在海报墙和列表之间切换。封面不显示曲序角标。

- 没有可恢复的曲库时，首次启动显示导入入口。拖入 MP3、FLAC、M4A 或文件夹，也可按 **⌘I** 选文件，或在 **⌘K** 命令面板中选择“导入文件夹”。扫描按自然顺序先列出当前目录的文件，再进入子目录；跳过隐藏项和符号链接。单次最多 20,000 个新文件、50,000 个目录。
- 首次导入与重启保持暂停。点击海报或列表曲目播放，按空格暂停或继续。按 **⌘K** 打开命令面板，切换瀑布流和列表，或选择“黑白切换”切换深浅色。切换视图时按视口顶部曲目对齐两种布局，封面跟随曲目移动；列表页头四张封面在横屏展开，竖屏拼成方格。开启系统“减少动态效果”后仍保留曲目定位。列表根据侧栏以外的可用宽度显示艺术家、专辑列；窄窗下歌手和专辑移到歌名下方。浏览来源、分类或搜索不会替换正在播放的队列。可拖动重排本地曲目，右键进入多选；移除只更新索引，不删除文件。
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

正式发布在 Apple Silicon Mac 上使用钥匙串中的 Developer ID、公证配置和 Sparkle 私钥。流程先构建独立的迁移助手和 Electron 恢复版，再把两个 ZIP 的 SHA-256 和 Sparkle 公钥写入主应用。公证后，流程用空数据检查迁移通信，对主应用 ZIP 和本次发版清单分别签名并验签。

在 Mac 仓库根目录运行 `npm run release:build` 即可并行发起 GitHub Actions 的 Windows 打包和本机签名构建。Mac 下载并核对同一提交的产物，取得发布授权后再用 `npm run release:publish` 统一发布。

仅在 Windows 通过 SSH 发起构建时，专用签名机首次使用需按[Mac 首次配置](../docs/release.md#mac-首次配置)运行 `npm run release:setup-mac -- "$HOME/Downloads/lyricsadapter_mac.pub"`。配置后由 Windows 触发双端构建，Mac 自动检出指定提交并使用本机钥匙串完成签名和公证。

也可在干净的仓库根目录单独运行下列命令。它会向 Apple 提交公证并写入本地 `release/mac-<完整提交 SHA>/`，不会创建 GitHub Release。

```bash
npm run release:mac
```

独立打包时，从同一提交获取 Windows 的 `release:win` 压缩包，在 Mac 运行 `npm run release:import -- <压缩包路径> <SHA256>` 校验汇总。两端统一公开后，才更新 `sparkle-feed` 分支上的 `appcast.xml`。清单同时保留两种通道，预发布不依赖 GitHub 的 Latest 标记。钥匙串配置、上传和失败处理见[发布流程](../docs/release.md#构建与发布边界)。

## 歌词和数据

M4A 使用 AVFoundation 播放。播放栏和专注模式根据音轨编码显示 AAC、无损或高解析度无损（ALAC 采样率高于 48 kHz）。右键当前曲目打开“音频信息”，可以查看采样率、位深、声道和文件内已有的 Apple 曲目、艺人、专辑 ID 与 ISRC。支持内嵌 TTML、增强 LRC、QRC 和 YRC。M4A 标签只读。

WebDAV、Google Drive 和在线插件播放时会检查文件头。支持分段读取时可跳过音频正文，读取文件尾部的元数据。远程元数据块上限为 8 MiB。若服务器忽略首次分段请求，M4A 会先写入临时文件再播放，上限为 512 MiB，关闭音源时释放。受保护的 Apple Music 订阅缓存不在支持范围内。

优先保留旧会话已指定的歌词文件，再查找同名 UTF-8 TTML、明文 QRC、YRC，尝试 FLAC / MP3 内嵌 QRC 或 YRC、同名 LRC、内嵌行歌词与系统歌词。支持常用 TTML 子集、增强 LRC、逐字时间和无时间戳文本按时长均分。无时间戳文本的均分仅用于专注模式。菜单栏通过 `StatusLyricsAppKit` 直接使用 AppKit，按逐字时间或相邻行时间推进，长句按 24 个组合字符滚动，不启动 Node。

专注模式默认使用 42 px 字号和 36 px 行间距，可在**设置 → 实验性 → 专注模式**中调整。SwiftUI TextRenderer 负责可调行距的歌词排版。MelismaKit 1.2.0 的固定行距对应 30 px，调到这一档时可使用 Metal 歌词。静态背景使用 Core Image，动态流光独立于歌词行距。无 Metal、缺着色器资源或设置环境变量 `LA_DISABLE_MELISMA=1` 时使用 SwiftUI TextRenderer 和 MeshGradient。

原生版将曲库、歌单引用、偏好和播放进度保存在 `~/Library/Application Support/LyricsAdapterSwiftUI/library.sqlite`，插件位于同级的 `Plugins/` 目录。备份前请退出应用。

### 首次迁移

已有 `library.sqlite` 时保留该库的曲序、编辑、偏好、歌单和播放位置。首次创建数据库时，按以下顺序尝试恢复数据。

1. 同目录的 `session.json`。
2. 旧版 `~/Library/Application Support/LyricsAdapterSwiftUIDemo/session.json`。
3. 没有上述存档时，以只读方式从 Electron 的 `~/.la/state.sqlite3` 导入本地曲目引用、部分偏好和播放进度。

已有原生存档时，首次读到 Electron 曲库会按标准化文件路径去重，只在末尾补入缺失曲目。曲目和导入记录一起提交，写入失败时回滚并在下次启动重试。导入成功后，手动移除的歌曲不会再从旧库恢复。

迁移不会改写 Electron 数据或复制音乐文件。两个版本之后独立保存。旧版原生存档损坏或无法解码时，应用会提示并停止保存，保留原有文件。远程播放后重启会恢复上次本地位置并保持暂停。

正式版成功加载曲库后，会核对旧更新器 `~/Library/Caches/lyrics-adapter-updater` 中的下载记录、版本和 SHA-512，清除已安装版本及更早版本的匹配 ZIP 和相关下载记录。下载目录、手动安装包和旧版用户资料均保留。账户导入使用的签名助手会在处理结束后清理。

### 从 Electron 导入账户和插件

签名发布包检测到旧版云端配置或插件时会提示一次。也可随时选择「LyricsAdapter → 从 Electron 导入账户和插件…」。确认后才会从 GitHub 下载对应版本的签名助手（约 110 MB）。助手仅在本机读取旧版数据，系统可能请求钥匙串访问权限。核对来源后再确认导入。

- 导入 WebDAV、Google Drive 配置和授权，以及兼容插件的代码、设置和登录信息。密码、令牌及插件凭据保存在本机钥匙串。已有账户、同 ID 插件和未绑定到已安装插件的凭据都会跳过。
- 导入的插件默认停用。信任所列插件时可选择「保留原启用状态」。有失败项时可在菜单重试，原数据仍在。
- 新导入的插件会保留在线曲目、歌单播放队列、歌单名称、隐藏状态和本地自定义封面。只有启用并登录相应来源后才能重新获取服务端歌单内容。卸载插件会删除附属的队列和封面。临时播放链接和认证头不会写入曲库。
- 从 Electron 首次创建原生曲库时，自动导入可恢复远程选中项和进度，保持暂停。手动导入和已有原生库保留当前播放。云端文件仅为新导入的账户恢复，在下次启动后可从「设置 → 云端」重新连接或同步。

### 恢复 Electron

旧版安装器完成替换时会调用新版的原生启动程序。若播放器在确认启动前退出、曲库无法读取或合并失败，或 60 秒内没有确认，启动程序会询问是否恢复 Electron。也可以在正式版的 LyricsAdapter 菜单选择「恢复 Electron 播放器…」。

确认后会联网下载本次发布对应的已公证 Electron 恢复版，校验文件摘要、签名团队、标识和版本。播放器正常退出后才会原地交换程序。若恢复版无法启动，会尝试换回 SwiftUI。网络不可用、应用目录不可写或播放器没有退出时，不会强制覆盖。两个版本保留各自的存档。恢复版关闭自动更新，可在问题解决后手动升级。

## 验证

```sh
xcrun swift build
xcrun swift test
# 可选：只读访问明确指定的真实音乐目录
LYRICSADAPTER_AUDIO_DIR="/path/to/music" xcrun swift test
```

普通测试使用临时目录、内存凭据、离线响应、静音测试夹具与自写匿名插件。真实曲库测试逐首核对导入、开头一段 PCM 解码、歌词时序、逐字歌词映射、MP3 / FLAC 标签与旧版占位记录的补全结果，抽样静音播放、跳播、切歌、暂停恢复和移除。标签导出只在测试目录的副本上进行。可选回环验收设置 `LYRICSADAPTER_LOOPBACK_PORT`，仅连接 127.0.0.1 上临时搭建的 Depth 1、Range 音频服务，测试凭据为 loopback / loopback。不要指向生产服务。

在完整仓库的 `swiftui/` 目录下，可以用 `LYRICSADAPTER_AUDIO_DIR="/path/to/fixtures" python3 Tools/Loopback.py --basic` 启动本机 MP3 和 FLAC 服务。用另一个终端在同一目录执行 `LYRICSADAPTER_LOOPBACK_PORT=实际端口 LYRICSADAPTER_CHECK_LEVEL=1 xcrun swift test --filter RemotePlaybackTests`，把端口替换为服务输出的数字。打开电平检查时，文件开头几秒需有非静音片段。完成后用 Ctrl+C 停止服务。

## 与 Electron 版的差异

两端在标签编辑、歌词匹配和插件能力上仍有差异。原生版的标签编辑器导出副本。插件能否在原生版运行取决于其声明的接口及 JavaScriptCore 宿主支持。SQLite 负责持久化，运行时仍会载入本地曲目索引。

## 许可与迁出

本项目代码：[GPLv3](LICENSE)。GRDB.swift 为 MIT，MelismaKit 为 AGPLv3，组合及对应源码义务、修改和来源详见 [NOTICES.md](NOTICES.md)。图标与占位封面：[CC BY 4.0](AppAssets/LICENSE)。

“帮助 → 来源、许可证与对应源码”可定位 `Contents/Resources/CorrespondingSource.zip`。迁出时保留构建脚本的可执行位、隐藏的 `.gitignore`、清单、锁文件、`Packaging/`、源码、测试、资源和许可；若从分发源码迁出，请同时保留 `Vendor/`。无需复制 `.build/`、应用包、个人音乐或存档。
