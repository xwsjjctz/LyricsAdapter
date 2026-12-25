# LyricsAdapter · SwiftUI — 来源、修改与许可

这是 [xwsjjctz/LyricsAdapter](https://github.com/xwsjjctz/LyricsAdapter) 的 **macOS 原生改编版**。上游作者：xwsjjctz 及 LyricsAdapter 贡献者。本次核对桌面版 `dev` 的工作副本 `631200ecb1d45d5b88edae7925a3ac4bf5493835`，其新增图标动效素材未使用。所移植的程序和测试与下列公开基线一致： [70a7380c70a3180489bc3bb0533af2400d463572](https://github.com/xwsjjctz/LyricsAdapter/tree/70a7380c70a3180489bc3bb0533af2400d463572)，原生改编、移植及新增实现日期：2026-12-23 至 2026-12-25。本次曲库与原生玻璃对照 `dev` 工作副本 `5dc4b697f974ce8d896ae42ae051bda0bd3abb18`，相关 Electron 源文件与上述公开基线一致。

## 程序与设计

本项目自有和从 LyricsAdapter 移植的代码按 **GNU General Public License version 3**（GPL-3.0-only，见 [LICENSE](LICENSE)）分发；不提供担保，包括适销性和特定用途适用性的默示担保。以下路径均相对上述上游基线：

| 原生文件 | 参考来源及改动 |
| --- | --- |
| `WallLayout.swift` | **算法移植**：`src/components/wall/wallLayout.ts` 和 `src/components/wall/wallPacker.ts`。将海报墙分段、镜像、补尾及窄屏模板改为 Swift 值类型和局部坐标，按段懒加载。 |
| `PlayerWindow.swift`、`Controls.swift`、`Panels.swift`、`main.swift` | 参考 `src/components/TitleBar.tsx`、`src/shared/macTitleBarLayout.ts`、`src/constants/{shortcuts,playerLayout}.ts`、`src/commands/buildAppCommands.ts`、`src/components/settings/native/nativeSettingsModel.ts`、`native/macos-statusbar-native/src/{playerControlbar,focusGlass,nativePalette,nativeSettings}.mm`、`src/i18n/locales/zh.json`、`docs/images/` 的几何、文案与交互；用 SwiftUI / AppKit 重绘，未嵌入原截图。 |
| `PlayerWindow.swift`、`Sources/StatusLyricsAppKit/`、`MenuBarLyrics.swift`、`MenuBarLyricsTests.swift` | 2026-12-25 对照 [dev 的 f2986e7](https://github.com/xwsjjctz/LyricsAdapter/tree/f2986e727fc88240a73a36c7b50e6028d2913730)。根据 `src/components/TitleBar.tsx` 的 macOS 27 采样，用 SwiftUI Canvas 绘制蓝色灯。由 `native/macos-statusbar-native/src/addon.mm` 提取 Objective-C 状态栏视图，保留 AppKit 字体、光学对齐、逐字着色和指针命中；用 Swift 持有状态项并处理位置恢复和播放回调，去除 N-API。移植 `src/services/systemLyricsState.ts`、`src/hooks/useSystemLyrics.ts`、`electron/services/system-lyrics/menuBarLyricsService.ts` 的时序和文本窗口规则，测试参考 `test/services/systemLyricsState.test.ts` 与 `test/electron/services/system-lyrics/menuBarLyricsService.test.ts`。 |
| `PlayerGlass.swift`、`Controls.swift`、`PlayerSliders.swift`、`SettingsHeader.swift`、`Panels.swift`、`CollectionsView.swift` | 移植 `native/macos-statusbar-native/src/{playerControlbar,focusGlass,nativePalette,nativeSettings,playlistSwitcher}.mm` 的系统玻璃材质、着色、高光、布局、长文本同步滚动、切换器尺寸、设置分段及滚动定位。按音量值比例绘制音量胶囊，低音量下轨道与填充共用底部圆角。使用 AppKit `NSGlassEffectView` 和 SwiftUI，不包含 N-API 宿主或 Electron 窗口通信。 |
| `LibraryStyle.swift`、`CollectionTint.swift` | 按 `src/index.css`、`src/styles/{ui,libraryList}.css`、`src/shared/macTitleBarLayout.ts` 实现明暗色和分栏断点。移植 `src/services/covers/coverPalette.ts` 的前两种色相提取规则，在缩略图上用 Core Graphics 采样；测试参考 `test/services/covers/coverPalette.test.ts`。 |
| `LibraryMotion.swift`、`CollectionArtwork.swift`、`LibraryView.swift` | 按 `src/components/library/{useLibraryLayoutTransition,useLibraryBannerTransition}.ts` 的封面配对、可见曲目锚点、错峰时间、裁切、位置和圆角插值规则，用 SwiftUI 重写双向转场；用 `LibraryViewport` 隔离滚动观察并复用海报布局。 |
| `LibraryView.swift`、`CollectionsView.swift`、`Catalog.swift` | 改编自 `src/components/wall/{PosterTile,WallSelectionBar}.tsx`、`src/components/library/{LibraryView,LibraryCollectionSidebar,LibraryCollectionHeader,LibraryCollectionTitle,LibraryTrackRow}.tsx`、`src/styles/{wall,libraryList}.css`、`src/index.css`、`src/hooks/useLibraryTrackActions.ts`、`src/services/libraryReorder.ts` 及 `src/components/playlist-switcher/`。移用封面排列、响应式尺寸和选中、重排规则，以 SwiftUI 列表和原生菜单实现；在原生来源栏接入只读 WebDAV 和插件搜索结果。 |
| `Player.swift`、`Library.swift`、`SystemPlayer.swift` | 参考 `src/controllers/usePlayerController.ts`、`src/hooks/{useLibrarySlots,useLibraryLoad}.ts`、`src/components/AppShell.tsx`、`src/App.tsx`、`src/services/playback/audioPulse.ts` 及 `docs/architecture/playback-flow.md` 的浏览/播放分离、恢复和元数据补全规则。旧版原生记录按字段后台补齐，写入 SQLite 时仅更新对应曲目的文本列。以 AVFoundation、MediaPlayer 和独立存档替换浏览器音频及 Electron 存储，不读取上游数据库。 |
| `Library.swift`、`FLACTags.swift` | 目录扫描、自然排序、跳过链接和扫描上限移植自 `electron/services/audioFolderScan.ts` 与 `src/shared/audioFormats.ts`。FLAC 字段选择参考 `src/services/metadata/metadataService.ts`；文件范围读取、Vorbis Comment、PICTURE 与前置 ID3v2 处理用 Foundation 实现，格式参考 [RFC 9639](https://www.rfc-editor.org/rfc/rfc9639.html)。不复制上游标签库的实现。 |
| `FocusMotion.swift`、`FocusView.swift`、`PlayerWindow.swift`、`Controls.swift` | 移植 `src/components/focus-mode/{useFocusCoverTransition.ts,focusBackdropAlpha.ts,focusModeScale.ts,focusControlsIdle.ts,useFocusControlsIdle.ts}` 的时间曲线、玻璃交接、缩放和闲置控制规则。界面与封面运动参考同目录 `FocusMode.tsx`、`FocusModeLayout.css`、`FocusCoverStage.tsx`、`FocusTrackMeta.tsx`、`FocusPortraitControls.tsx`、`useFocusPortraitLayout.ts` 及 `src/components/PlaybackIcon.tsx`，以原生坐标和单调时钟实现。上游 CSS 注明竖屏设计源于 [LyricsAdapter-Android](https://github.com/xwsjjctz/LyricsAdapter-Android)。 |
| `FocusBackdrop.swift` | 参考 `src/components/focus-mode/{FocusCanvasBackdrop.tsx,focusCanvasBackdropDraw.ts,FocusAmllBackdrop.tsx}`。保留静态背景渲染尺寸上限、扩边、亮度、饱和度和交叉渐变规则，用 Core Image 与 Core Graphics 实现；动态流光使用 MelismaBackground，兼容模式使用 SwiftUI MeshGradient 采样，不复制 WebGL 代码。 |
| `Lyrics.swift`、`LyricViewport.swift`、`CaptionFile.swift`、`TTML.swift` | 时间轴、实体解码与纯文本时长分配改编自 `src/shared/lrcParser.ts` 和 `src/components/focus-mode/amllLyrics.ts`。参考同目录 `FocusAmlLyrics.tsx`、`FocusAmlLyrics.css`、`FocusLyrics.css`、`FocusLyrics.tsx` 的跟随、点击、滚动和排版；使用 Foundation、XMLParser、SwiftUI TextRenderer 与原生滚动视图重写。另接入 MelismaKit 的原生渲染器（见下文），不打包 AMLL TTML DB 数据或第三方歌词资源。 |
| `LibraryStore.swift`、`AudioTagEditor.swift`、`*TagEdit.swift`、`TagCopySheet.swift` | 参考 `electron/services/metadata/{audioMetadataService,wordLyricsTagService}.ts` 的字段和歌词优先级。Swift 原生范围替换，仅读取原件、导出到新路径；不使用 TagLib、Lofty 或 node-id3。原生会话独立迁移到 GRDB，无 Electron 数据迁移。 |
| `WebDAV*.swift`、`Remote*.swift`、`StreamPlayback.swift`、`OnlineArtwork.swift` | 参考 `src/services/webdav/{webdavClient,webdavPath,trackMapping}.ts`、`electron/{protocols/streamProtocol,utils/httpRange,services/webdavCredentials,services/remoteCoverCache}.ts`。改写为 URLSession、Security、AVFoundation 与有界缓存，保留来源隔离、分段和取消。 |
| `Plugin*.swift`、`OnlineSearchPanel.swift`、`NativeUpdates.swift` | 参考 `src/shared/{musicPlugin,onlineMusic,pluginUpdate}.ts`、`electron/services/plugins/`、`electron/services/manualAppUpdate.ts` 和 `src/domain/trackMenuItems.ts`。重新实现本地信任安装、匿名调用、在线播放与版本筛选；未打包 Node、平台插件、用户凭据或自动安装器。 |
| `Tests/LyricsAdapterTests/` | 从上游 `test/components/{amllLyrics,focusBackdropAlpha,focusModeScale,focusControlsIdle}.test.ts`、`test/electron/services/audioFolderScan.test.ts`、`test/hooks/usePlayback.test.tsx`、`test/e2e/electron.{focus-memory,poster-wall}.spec.ts` 移植部分场景及断言。改用 XCTest、原生时钟和临时会话；另加原生存档、解析和可选的本地真曲库测试。没有随附上游测试音频或第三方测试框架。 |

## SwiftPM 依赖与组合许可

- [GRDB.swift 7.12.1](https://github.com/groue/GRDB.swift/tree/ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d) · MIT · Copyright (C) 2015-2025 Gwendal Roué。随包保留 `GRDB-LICENSE` 和隐私清单，使用系统 SQLite。
- [MelismaKit 1.2.0](https://github.com/kmgcc/melismakit/tree/789f87a938ec155f43f879278bd81441ac66d8bc) · AGPL-3.0-only · Copyright (C) 2026 the MelismaKit contributors。保留完整 `MelismaKit-LICENSE` 和 `MelismaKit-NOTICE`，含其对 [AMLL](https://github.com/amll-dev/applemusic-like-lyrics)（Copyright (C) AMLL contributors，AGPL-3.0-only）时序、布局与渲染的参考及改写声明。链接 MelismaModel、MelismaTTML、MelismaKit、MelismaBackground，包含两个 Metal 着色器。原有歌词解析、时钟、点击和转场通过 `Melisma*.swift` 对接。未引入上游演示、测试歌词或基准工程。
- 2026-12-23：未修改上述库的实现；对应源码包使用 `Packaging/` 中裁剪过的 SwiftPM 清单，只保留 macOS 所需库目标和资源。库源码、许可和声明存放在压缩包 `Vendor/`，原始版本与修订见 `Vendor/Package.resolved`（保留 Git 检出时的锁文件，但不让 SwiftPM 在离线构建时预取远程包）。
- 按 GPLv3 §13 与 AGPLv3 §13 组合。GPLv3 继续适用于本项目的 GPL 部分，MelismaKit 保留 AGPLv3，其关于通过网络交互的特殊要求适用于组合程序。再分发须保留各部分的声明和相应许可，提供完整对应源码；若修改后供用户通过网络远程交互，须按 AGPLv3 §13 向这些用户显著提供免费获取对应源码的途径。

## 图标与衍生封面（独立授权）

**LyricsAdapter App Icon**，作者 xwsjjctz / LyricsAdapter 贡献者，来自 [assets/app-icon/icon.png](https://github.com/xwsjjctz/LyricsAdapter/blob/70a7380c70a3180489bc3bb0533af2400d463572/assets/app-icon/icon.png)。遵循 [Creative Commons Attribution 4.0 International（CC BY 4.0）](https://creativecommons.org/licenses/by/4.0/)，[许可全文](https://creativecommons.org/licenses/by/4.0/legalcode)，[原声明](AppAssets/LICENSE)。
本地保留原 PNG；打包时缩放并转为 ICNS。占位封面 `Covers/default.webp` 转码自 [public/default-cover.jpg](https://github.com/xwsjjctz/LyricsAdapter/blob/70a7380c70a3180489bc3bb0533af2400d463572/public/default-cover.jpg)（同一图标裁剪版），按同一 CC BY 4.0 署名。署名不表示原作者为改编背书。

## 对应源码

用 `Build.command` 生成的应用在 `Contents/Resources/` 含 `LICENSE`、`NOTICES.md`、`AppIcon-LICENSE` 及 **CorrespondingSource.zip**。解压到空目录，在 macOS 上依照 README 用 Swift 6.1 或以上和系统 SDK 构建。不需要 Electron 父目录或私有服务。重新分发修改版本时应保留上游署名、许可和变更日期，并随二进制提供与之匹配的完整对应源码和构建脚本，或采用 GPLv3 第 6 条允许的其他方式。不得仅提供上游 Electron 仓库链接。

除上述两个包外，使用 Apple 系统框架、符号和字体；没有内嵌 Material Symbols 字体或 Windows 组件。用户选择的音频、歌词及其封面不随程序分发，权利归各自权利人。
