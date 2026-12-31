> 历史资料 · WinUI 3 初期设计。保留当时的行为、路径与设想，当前开发请查阅[原生双端文档](../../README.md)。

# Windows 初期选型与原型验收

## 初期选型记录

下方保留实现前评估的候选库、视觉参数和验收思路。已接入的依赖以 [WinUI 项目](../../../winui3/LyricsAdapter.WinUI.csproj) 和 [Core 项目](../../../winui3/Core/LyricsAdapter.Core.csproj) 为准。

| 模块 | 首选 | 取舍 |
| --- | --- | --- |
| 主窗口、设置、键盘与辅助功能 | [WinUI 3](https://learn.microsoft.com/en-us/windows/apps/winui)、[CommunityToolkit.Mvvm](https://learn.microsoft.com/en-us/dotnet/communitytoolkit/mvvm/) | 以 Windows 11 x64 为首轮目标。WPF 也能用下述解析和背景库，但本方案优先复用 WinUI 的合成、输入和 Win2D 集成。C++/WinRT 留给需要底层互操作的模块。 |
| 曲库 | [ItemsRepeater](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/items-repeater) + 自定义虚拟布局、[Microsoft.Data.Sqlite](https://learn.microsoft.com/en-us/dotnet/standard/data/sqlite/) | 海报位置和缩略图缓存供界面、玻璃取景共用。浏览和播放槽位独立，重启暂停。按[存储说明](../electron/architecture/persistence-current-state.md)只读导入旧状态，使用独立数据库，凭据重新授权。 |
| 播放、系统媒体键 | Windows.Media.Playback.MediaPlayer + MediaSource | 优先用[自动 SMTC 集成](https://learn.microsoft.com/en-us/windows/apps/develop/media-playback/system-media-transport-controls)，避免重复会话。先验证本地 MP3/FLAC，再验证 WebDAV 和在线源的请求头、Range、跳播及换址续播。用 [IRandomAccessStream](https://learn.microsoft.com/en-us/uwp/api/windows.media.core.mediasource.createfromstream) 适配需自行管理请求的源。 |
| 标签 | [ATL](https://github.com/Zeugma440/atldotnet) 先做只读评估 | 对照[现有逐字标签处理](../../../legacy/electron/electron/services/metadata/wordLyricsTagService.ts)，验证 MP3 TXXX、FLAC 自定义 QRC/YRC、封面和未知字段。验证前保留原有写入路径。 |
| 插件、任务栏 | 按需启动独立 Node 进程，复用 [PluginGuest](../../../legacy/electron/electron/plugin-host/pluginGuest.ts)；保留 [Win32 任务栏宿主](../../../winui3/windows-taskbar-host/win32/Main.cpp) | 适配插件传输、取消和凭据回写。普通本地播放不依赖 Node。按[现有协议](../../../legacy/electron/electron/native/windowsTaskbarHost.ts)推送任务栏状态并接收控制指令。 |
| 部署 | [.NET 10 LTS](https://dotnet.microsoft.com/en-us/platform/support/policy)、[Windows App SDK 部署](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/deploy-overview) 和 [Velopack](https://docs.velopack.io/integrating/overview) | x64 安装版自带 .NET，复用系统 Windows App Runtime，缺少时由安装器补装。 |

## 歌词与流光

[AMLL](https://amll.dev/guides/overview/intro.html) 提供 Web 组件。Windows 版以本项目的显示行为为对照，主界面不嵌入浏览器。下面三个项目分别处理不同问题。

1. **解析**。优先接入 [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper)（Apache-2.0）的本地解析器，包括 [QRC、YRC、LRC 和 TTML](https://github.com/WXRIW/Lyricify-Lyrics-Helper/tree/f4d2fd713c9923d746bdc3644138e5ac90816ab8/Lyricify.Lyrics.Helper/Parsers)。只使用解析能力。保留显式行区间、每个音节的起止、空格、译文、对唱和背景声部，内部统一用整数毫秒。按[现有解析器](../../../legacy/electron/src/shared/lrcParser.ts)处理包裹在 XML 中的 QRC 和错误标注的逐字数据，无法得到有效逐字时间时回退到同步 LRC。纯文本估时仅供专注页。
2. **歌词动画**。参考 BetterLyrics（GPL-3.0）的 [LyricsAnimator](https://github.com/jayfunc/BetterLyrics/blob/f94f0d8b90f748d40e527047cbefbe37352f6e56/src/BetterLyrics.DotNet/BetterLyrics.Core/Helpers/Lyrics/LyricsAnimator.cs) 和 [LyricsRenderer](https://github.com/jayfunc/BetterLyrics/tree/f94f0d8b90f748d40e527047cbefbe37352f6e56/src/BetterLyrics.DotNet/BetterLyrics.WinUI3/BetterLyrics.WinUI3/Renderer/LyricsRenderer)。这是完整播放器。建议自有时间轴和绘制层，用 Win2D / DirectWrite 整行排版，按字形簇和换行位置生成渐变高亮遮罩，避免逐字符控件破坏连字。只绘制可见行与缓冲区。播放时钟驱动扫光，弹簧仅控制视觉位置、缩放和上浮。跳播重定位，暂停冻结扫光，译文到达时保留当前行锚点。
3. **动态背景**。优先评估 [Lyricify Backgrounds](https://github.com/WXRIW/Lyricify-Backgrounds)（Apache-2.0）的 Apple Music Inspired · iOS，已有网格形变、旋转、模糊、封面切换和横竖屏。其 [WinUI 宿主](https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosSession.cs) 自己管理 SwapChainPanel。要让控制条折射流光，应评估将 [D3D11 渲染器](https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs) 改为输出同设备离屏纹理。原型先用静态封面打通合成，再接动态背景。

初始值沿用 [Electron 歌词配置](../../../legacy/electron/src/components/focus-mode/FocusAmlLyrics.tsx)、[横屏锚点](../../../legacy/electron/src/components/focus-mode/focusModeScale.ts) 与 [SwiftUI 配置](../../../swiftui/Sources/LyricsAdapter/MelismaFocus.swift)。横屏当前行中心在视口高度 46%，竖屏行顶在 10%。未激活主行缩放到 97%，播放中的未激活和声缩放到 75%，扫光宽度参数为 0.5，手动滚动后 3 秒恢复跟随。歌词提前量只应用一次，点击跳播做逆向换算。

## 液态玻璃

[macOS 版](../../../swiftui/Sources/LyricsAdapter/PlayerGlass.swift) 使用 AppKit 的 NSGlassEffectView。Windows 首选移植[现有光学参数和滤镜](../../../legacy/electron/src/components/ui/LiquidGlass.tsx)，复用[镜片图集](../../../assets/glass-lens.png)、[生成算法](../../../legacy/electron/scripts/generateGlassLens.cpp)和[描边、明暗材质](../../../legacy/electron/src/styles/liquidGlass.css)。下表是现有 Windows 视觉基线，迁移时按 DPI 校准。

| 用途 | 圆角 | 内部模糊 | 边缘模糊 | 折射深度 | 饱和度 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 播放栏、音量浮层 | 22 | 12 | 2 | 12 | 1.40 |
| 专注控制条 | 24 | 3 | 0.75 | 18 | 1.25 |
| 搜索、设置面板 | 8 | 20 | 2 | 7 | 1.40 |
| 歌单切换器 | 8 | 6 | 1 | 7 | 1.25 |

**取景限制**。[Win2D 效果表](https://microsoft.github.io/Win2D/WinUI3/html/N_Microsoft_Graphics_Canvas_Effects.htm) 将 DisplacementMapEffect 和 PixelShaderEffect 标为 NoComposition。[SwapChainPanel 文档](https://learn.microsoft.com/en-us/windows/windows-app-sdk/api/winrt/microsoft.ui.xaml.controls.swapchainpanel?view=windows-app-sdk-2.0) 也说明 CompositionBackdropBrush 无法采样其内容。直接在动态背景控件上叠 Acrylic 会丢失预期的折射。

**建议的合成顺序**

1. 专注页先画流光、封面和歌词到离屏纹理。曲库页由海报布局和封面缓存重绘播放栏下方的局部区域，包含模糊与折射所需的外扩边界。同步滚动偏移、封面动画和遮挡关系，避免逐帧截图。普通 XAML 列表和设置浮层若无法准确重放背景，先降级为磨砂材质。
2. 在 [Win2D 离屏目标](https://microsoft.github.io/Win2D/WinUI3/html/M_Microsoft_Graphics_Canvas_CanvasRenderTarget_CreateFromDirect3D11Surface.htm)上调饱和度，分别模糊内部和边缘。按九宫格展开镜片，保持圆角与两像素保护边。R/G 作为[位移](https://learn.microsoft.com/en-us/windows/win32/direct2d/displacement-map)方向，比例初值为深度的两倍，B 混合清晰边缘。再加色调、高光和阴影。首版用 Win2D 内置效果，性能测量后再考虑合并成 HLSL。
3. 最后叠加可聚焦的 XAML 按钮和滑块，文字与图标不参与折射。进入专注模式时由同一进度控制玻璃边界、圆角、封面移动和背景交接，支持中途反向。高对比度或关闭透明时使用实色，减少动画时保留逐字进度。

### 第三方玻璃实现取舍

| 项目 | 适合参考的部分 | 局限 |
| --- | --- | --- |
| [pratikone/liquid-glass-WinUI](https://github.com/pratikone/liquid-glass-WinUI/blob/57d846163ceae7e893ac5aab39e9daa0128f8ed0/Views/MainPage.xaml.cs) | Win2D 局部采样、模糊和位移示例 | 演示从图片取景，动态内容需自行接入。用本项目镜片替换湍流。 |
| [WinUI.LiquidGlass](https://github.com/Millennium-Science-Technology-R-D-Inst/WinUI.Composition.Hlsl) | 成套原生控件、光学效果与弹簧交互 | 自定义着色器依赖[未公开的 Composition ABI](https://github.com/Millennium-Science-Technology-R-D-Inst/WinUI.Composition.Hlsl/blob/master/docs/design/runtime-safety.md)，只作对照。 |
| [luckyelysia/LiquidGlassWinUI](https://github.com/luckyelysia/LiquidGlassWinUI) | XAML 材质画刷及参数调节 | 项目说明限定 x64 和 Windows App SDK 2.2.0，依赖内部钩子。 |
| [JamesLinYJ/LiquidGlassWinUI3](https://github.com/JamesLinYJ/LiquidGlassWinUI3) | 公开 API 下的桌面背景模糊、高光和阴影 | 项目说明明确没有逐像素折射，适合作为低成本效果参考。 |

## 首轮原型验收

- 用同一封面、同一播放时间对照两端。先以棋盘格和滚动海报检查边缘向内弯折、中央清晰度、明暗主题和连续缩放，再对照专注模式展开与收回。检查 100%、150%、200% DPI 和跨显示器移动。
- 用自写样例检查中英混排、换行、长音、同时开唱、零时长空格、译文迟到和错误逐字数据。逐项比较解析时间、点击跳播、暂停、快速切歌及任务栏显示。单独验证没有重复应用歌词提前量。
- 在集显上分别记录静止、滚动、展开和逐字播放的帧时间、GPU 占用、显存及最小化后的空闲开销。60 Hz 每帧预算约 16.7 ms，120 Hz 约 8.3 ms。记录实测结果后再决定是否需要自定义着色器。
