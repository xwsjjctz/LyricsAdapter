# LyricsAdapter · SwiftUI — 来源、修改与许可

这是 [xwsjjctz/LyricsAdapter](https://github.com/xwsjjctz/LyricsAdapter) 的 **macOS 原生改编版**。上游作者：xwsjjctz 及 LyricsAdapter 贡献者。本次核对桌面版 `dev` 的工作副本 `631200ecb1d45d5b88edae7925a3ac4bf5493835`，其新增图标动效素材未使用。所移植的程序和测试与下列公开基线一致： [70a7380c70a3180489bc3bb0533af2400d463572](https://github.com/xwsjjctz/LyricsAdapter/tree/70a7380c70a3180489bc3bb0533af2400d463572)，原生改编、移植及新增实现日期：2026-12-23。

## 程序与设计

本目录程序按 **GNU General Public License version 3**（GPL-3.0-only，见 [LICENSE](LICENSE)）分发；不提供担保，包括适销性和特定用途适用性的默示担保。以下路径均相对上述上游基线：

| 原生文件 | 参考来源及改动 |
| --- | --- |
| `WallLayout.swift` | **算法移植**：`src/components/wall/wallLayout.ts` 和 `src/components/wall/wallPacker.ts`。将海报墙分段、镜像、补尾及窄屏模板改为 Swift 值类型和局部坐标，按段懒加载。 |
| `PlayerWindow.swift`、`Controls.swift`、`Panels.swift`、`main.swift` | 参考 `src/components/TitleBar.tsx`、`src/shared/macTitleBarLayout.ts`、`src/constants/{shortcuts,playerLayout}.ts`、`src/commands/buildAppCommands.ts`、`src/components/settings/native/nativeSettingsModel.ts`、`native/macos-statusbar-native/src/{playerControlbar,focusGlass,nativePalette,nativeSettings}.mm`、`src/i18n/locales/zh.json`、`docs/images/` 的几何、文案与交互；用 SwiftUI / AppKit 重绘，未嵌入原截图。 |
| `LibraryView.swift`、`CollectionsView.swift`、`Catalog.swift` | 改编自 `src/components/wall/{PosterTile,WallSelectionBar}.tsx`、`src/components/library/{LibraryView,LibraryCollectionSidebar,LibraryCollectionHeader,LibraryCollectionTitle,LibraryTrackRow}.tsx`、`src/styles/{wall,libraryList}.css`、`src/index.css`、`src/hooks/useLibraryTrackActions.ts`、`src/services/libraryReorder.ts` 及 `src/components/playlist-switcher/`。移用封面排列、响应式尺寸和选中、重排规则，以 SwiftUI 列表和原生菜单实现；未接入在线服务。 |
| `Player.swift`、`Library.swift`、`SystemPlayer.swift` | 参考 `src/controllers/usePlayerController.ts`、`src/hooks/useLibrarySlots.ts`、`src/components/AppShell.tsx`、`src/App.tsx`、`src/services/playback/audioPulse.ts` 及 `docs/architecture/playback-flow.md` 的浏览/播放分离和恢复规则。以 AVFoundation、MediaPlayer 和独立存档替换浏览器音频及 Electron 存储，不读取上游数据库。 |
| `Library.swift`、`FLACTags.swift` | 目录扫描、自然排序、跳过链接和扫描上限移植自 `electron/services/audioFolderScan.ts` 与 `src/shared/audioFormats.ts`。FLAC 字段选择参考 `src/services/metadata/metadataService.ts`；文件范围读取、Vorbis Comment、PICTURE 与前置 ID3v2 处理用 Foundation 实现，格式参考 [RFC 9639](https://www.rfc-editor.org/rfc/rfc9639.html)。不复制上游标签库的实现。 |
| `FocusMotion.swift`、`FocusView.swift`、`PlayerWindow.swift`、`Controls.swift` | 移植 `src/components/focus-mode/{useFocusCoverTransition.ts,focusBackdropAlpha.ts,focusModeScale.ts,focusControlsIdle.ts,useFocusControlsIdle.ts}` 的时间曲线、玻璃交接、缩放和闲置控制规则。界面与封面运动参考同目录 `FocusMode.tsx`、`FocusModeLayout.css`、`FocusCoverStage.tsx`、`FocusTrackMeta.tsx`、`FocusPortraitControls.tsx`、`useFocusPortraitLayout.ts`，以原生坐标和单调时钟实现。上游 CSS 注明竖屏设计源于 [LyricsAdapter-Android](https://github.com/xwsjjctz/LyricsAdapter-Android)。 |
| `FocusBackdrop.swift` | 参考 `src/components/focus-mode/{FocusCanvasBackdrop.tsx,focusCanvasBackdropDraw.ts,FocusAmllBackdrop.tsx}`。保留静态背景渲染尺寸上限、扩边、亮度、饱和度和交叉渐变规则，用 Core Image 与 Core Graphics 实现；动态流光使用 SwiftUI MeshGradient 采样，不复制 WebGL 代码。 |
| `Lyrics.swift`、`LyricViewport.swift`、`CaptionFile.swift`、`TTML.swift` | 时间轴、实体解码与纯文本时长分配改编自 `src/shared/lrcParser.ts` 和 `src/components/focus-mode/amllLyrics.ts`。参考同目录 `FocusAmlLyrics.tsx`、`FocusAmlLyrics.css`、`FocusLyrics.css`、`FocusLyrics.tsx` 的跟随、点击、滚动和排版；使用 Foundation、XMLParser、SwiftUI TextRenderer 与原生滚动视图重写。没有移植或打包 AMLL 引擎、AMLL TTML DB 数据或第三方歌词资源。 |
| `Tests/LyricsAdapterTests/` | 从上游 `test/components/{amllLyrics,focusBackdropAlpha,focusModeScale,focusControlsIdle}.test.ts`、`test/electron/services/audioFolderScan.test.ts`、`test/hooks/usePlayback.test.tsx`、`test/e2e/electron.focus-memory.spec.ts` 移植部分场景及断言。改用 XCTest、原生时钟和临时会话；另加原生存档、解析和可选的本地真曲库测试。没有随附上游测试音频或第三方测试框架。 |

## 图标与衍生封面（独立授权）

**LyricsAdapter App Icon**，作者 xwsjjctz / LyricsAdapter 贡献者，来自 [assets/app-icon/icon.png](https://github.com/xwsjjctz/LyricsAdapter/blob/70a7380c70a3180489bc3bb0533af2400d463572/assets/app-icon/icon.png)。遵循 [Creative Commons Attribution 4.0 International（CC BY 4.0）](https://creativecommons.org/licenses/by/4.0/)，[许可全文](https://creativecommons.org/licenses/by/4.0/legalcode)，[原声明](AppAssets/LICENSE)。
本地保留原 PNG；打包时缩放并转为 ICNS。占位封面 `Covers/default.webp` 转码自 [public/default-cover.jpg](https://github.com/xwsjjctz/LyricsAdapter/blob/70a7380c70a3180489bc3bb0533af2400d463572/public/default-cover.jpg)（同一图标裁剪版），按同一 CC BY 4.0 署名。署名不表示原作者为改编背书。

## 对应源码

用 `Build.command` 生成的应用在 `Contents/Resources/` 含 `LICENSE`、`NOTICES.md`、`AppIcon-LICENSE` 及 **CorrespondingSource.zip**。解压到空目录，在 macOS 上依照 README 用 Swift 6 和系统 SDK 构建。不需要 Electron 父目录或私有服务。重新分发修改版本时应保留上游署名、许可和变更日期，并随二进制提供与之匹配的完整对应源码和构建脚本，或采用 GPLv3 第 6 条允许的其他方式。不得仅提供上游 Electron 仓库链接。

本版只链接系统框架，使用系统提供的符号与字体；没有内嵌第三方包、Material Symbols 字体或 Windows 组件。用户选择的音频、歌词及其封面不随程序分发，权利归各自权利人。
