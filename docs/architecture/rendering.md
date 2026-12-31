# 海报墙、列表与专注模式

## 海报墙

海报墙使用拼贴布局。当前曲目用封面主题色的细框标出，右上角不显示序号或播放条。多选时显示选择状态。列表保留原有播放指示。

| 环节 | SwiftUI | WinUI 3 |
| --- | --- | --- |
| 排版 | [WallLayout](../../swiftui/Sources/LyricsAdapter/WallLayout.swift) 以 `WallBand` 保存一带内的局部网格坐标 | [Wall](../../winui3/Rendering/Wall.cs) 用 `Pack` 生成格子，`Arrange` 应用当前展开状态 |
| 取可见项 | [LibraryMotion](../../swiftui/Sources/LyricsAdapter/LibraryMotion.swift) 二分跳过视口上方的带，计算可见矩形 | `VisibleRange` 根据偏移和高度计算覆盖的带，[LibraryScene](../../winui3/Rendering/LibraryScene.cs) 绘制、命中与切换 |
| 封面和文字 | [WallPoster](../../swiftui/Sources/LyricsAdapter/WallPoster.swift) 复用封面加载，按尺寸调整标题、歌手和歌词 | [Artwork](../../winui3/Rendering/Artwork.cs) 提供图片，`LibraryScene` 绘制色调、渐变与文字 |
| 动画 | [LibraryView](../../swiftui/Sources/LyricsAdapter/LibraryView.swift)、[WallResize](../../swiftui/Sources/LyricsAdapter/WallResize.swift) 共享转场几何 | `Wall.Target` 给出目的矩形，`LibraryScene` 在切换过程中绘制当前帧 |

以六列为完整面板，通常容纳五首歌。宽窗口横向并排多个面板，中间宽度可补窄列。末尾一至四首使用单独的模板。切换当前曲目时只改变相关面板内的布局，其他带保持位置。不要用屏幕上的空间顺序替换曲库中的队列顺序。

点封面切歌时，标题和歌手按目标宽度排版，重排过程中只缩放文字。SwiftUI 用固定尺寸的图片做缩放和裁剪，暂停悬停放大，等最后一次重排结束再恢复。WinUI 3 在重排期间复用可见封面的文字绘制指令，歌词变化时单独更新。检查连续点歌时，应确认最终选中框、歌词与音频都属于最后点击的曲目。

封面填满格子，底部渐变保证歌名可读。当前曲目在有空间和有效同步歌词时额外显示当前行，暂停或无歌词时仍能辨认歌名。悬停只作视觉反馈。布局、点击范围、转场起止点和缩放快照共用留缝后的边界，修改间距时需一起检查。

## 播放光效

- macOS 本地播放通过 [Player](../../swiftui/Sources/LyricsAdapter/Player.swift) 读取 AVAudioPlayer 电平，远程播放通过 [StreamAudioMeter](../../swiftui/Sources/LyricsAdapter/StreamAudioMeter.swift) 读取 AVPlayer 已解码的音频。两条路径共用播放时钟，停止或跳播时重置电平。
- Windows 的 [AudioLevel](../../winui3/Playback/AudioLevel.cs) 读取本进程的 WASAPI 播放会话。[PosterLayer](../../winui3/Rendering/Composition/PosterLayer.cs) 单独更新光效层的透明度，避免在每次采样时重绘整面墙。
- 光晕从选中框向内衰减，随声音快速变亮、缓慢回落。暂停、静音、无有效采样和减少动态效果时保留静态细框。无须访问麦克风或录制系统输出。

## 视图切换与窗口尺寸

- `⌘L` 或 `Ctrl+L` 在列表和海报墙之间切换。保留视口附近曲目，用稳定身份匹配封面与行缩略图。不要把筛选后的序号当作曲目标识。切换过程中再次按键、滚动或改变过滤条件，不应留下重复封面或错误点击区域。
- 列表与海报墙切换时，每张封面移动 0.6 秒，相邻封面错开 14 毫秒，累计延迟最多 0.15 秒，整组动画最长 0.75 秒。SwiftUI 在布局测量完成后开始计时。切歌时，当前面板在 0.56 秒内展开。
- 列表和海报墙共用一个定位按钮，位置以列表时长列为准。切换时沿用原视图的可见状态，落定后再根据当前曲目是否出现在目标视口中更新。中途反向时保持相同位置。
- SwiftUI 在测量、转场和静止时保留同一套视图和修饰器，只更新裁剪、位移和透明度。列表顶部渐变和滚动条跟随列表背景淡出，选中框光效跟随封面文字淡出，避免交接时突然切换样式。
- 横竖屏快捷键切换持续约 0.5 秒。两端按屏幕刷新节奏更新窗口尺寸，缓入缓出。中途再次按键从当前窗口继续，方向以之前的目标为准。检查屏幕边界、快速反向、最小化和系统减少动态效果设置。
- 横竖切换时，两端保留起点和终点的海报排版。前 100 毫秒淡出标题和光效，中间 300 毫秒整墙交叉淡化，最后 100 毫秒恢复标题和光效。只有可见的当前曲目单独移动，按队列位置匹配，移动期间两面墙都隐藏对应封面。当前曲目在屏幕外时保留浏览位置。
- [macOS](../../swiftui/Sources/LyricsAdapter/WindowPreset.swift) 仅在转场期间请求屏幕支持的最高刷新率。[SwiftUI](../../swiftui/Sources/LyricsAdapter/WallResize.swift) 保持目标滚动视图挂载，[WinUI 3](../../winui3/Rendering/WallResize.cs) 预先计算两组可见矩形。两端都根据窗口宽度计算进度，反向时复用同一组起止位置。
- [Windows](../../winui3/WindowPreset.cs) 让 [Scene](../../winui3/Rendering/Scene.cs) 在转场期间复用能容纳两端尺寸的纹理。曲库页没有面板或音量弹层时直接绘制到窗口，减少一次整窗合成。结束后按实际客户区大小恢复分层合成。
- SwiftUI 缩放海报墙时优先取可见的当前曲目，否则取靠近视口中心的封面。按新列数重新定位，限制在可滚动范围内。WinUI 同时检查 `LibraryScene` 的滚动目标、视图过渡与 `Wall.Arrange` 的新边界。
- 窄窗口中列表把歌手和专辑放到标题下方。检查侧栏折叠、标题栏、底部播放条与多选操作占用的空间，确保末行能滚到可点击位置。

## 专注模式

横屏时封面与歌词分栏，竖屏时封面位于歌词上方。横竖切换以当前歌词保持跟随，手动浏览时尊重用户的临时滚动。点击某行按[歌词时钟](playback-flow.md#歌词时钟)跳播，歌词入场动效不影响音频时间。

- 切歌时，动态流光和经典模糊背景都在新封面就绪后用 1.5 秒过渡。启用减少动态效果时直接切换。背景过渡与专注模式的进出动画独立计时。
- 两端滚动歌词的默认字号为 42 px，行间距为 36 px。已有配置沿用保存的数值。
- macOS 的 [FocusView](../../swiftui/Sources/LyricsAdapter/FocusView.swift) 与 [FocusMotion](../../swiftui/Sources/LyricsAdapter/FocusMotion.swift) 协调布局。[LyricViewport](../../swiftui/Sources/LyricsAdapter/LyricViewport.swift) 默认用 SwiftUI TextRenderer 排版。MelismaKit 1.2 的固定间距对应 30 px，仅在该档位且 Metal 可用时使用 [MelismaFocus](../../swiftui/Sources/LyricsAdapter/MelismaFocus.swift)。动态流光独立于歌词渲染方式。
- Windows 的 [RetainedScene](../../winui3/Rendering/Composition/RetainedScene.cs) 分层合成，[RenderScheduler](../../winui3/Rendering/Composition/RenderScheduler.cs) 按需唤醒。[LyricStage](../../winui3/Rendering/LyricStage.cs) 按整行排版。转场、窗口变化或合成不可用时还需核对整窗绘制路径。
- 系统开启减少动态效果时，保留定位、选择和播放进度，减少悬停缩放、封面飞行和歌词弹性位移。高对比度及降低透明度要单独检查文字与控制条可读性。

验收可按[界面与性能检查](../development/native-workflows.md#界面与性能)操作。历史网页内存数据和早期玻璃方案仅供[追溯](../archive/README.md)。
