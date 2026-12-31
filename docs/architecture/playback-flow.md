# 选曲、播放与歌词

## 启动恢复

| 阶段 | SwiftUI | WinUI 3 |
| --- | --- | --- |
| 读取 | [Player](../../swiftui/Sources/LyricsAdapter/Player.swift) 从 `LibraryStore.read` 取回 `Session`，重建 `Catalog`、有效选中项与偏好 | [MainWindow](../../winui3/MainWindow.cs) 调用 `Store.Load`，加载各来源后恢复浏览项与播放项 |
| 定位 | 查找本地 `activeID`，限制播放位置，调用 `load(..., autoplay: false)` | `Library.Select(..., resume: true)` 恢复队列和位置，播放器等待用户操作 |
| 暂停 | 可准备当前本地文件与歌词，远程迁入项暂停时不解析临时播放链接 | `Player.Resume` 产生播放意图，尚未就绪时才调用 `Prepare` |

两端均可在后台恢复账户或获取目录。判断是否意外自动播放应检查音频输出、播放状态与远程音频请求。恢复位置和远程记录的差异见[持久化说明](persistence-current-state.md)。

## 从浏览到选曲

1. 以当前曲目 A 播放歌单甲，再切到乙。浏览更新视图、筛选与滚动位置。此时点下一首，SwiftUI 的 `step` 和 WinUI 的 `Library.Neighbor` 应从甲的播放上下文选歌。
2. 点乙中的曲目 B。SwiftUI 的 `play` 建立 `active`，远程来源还会复制经过筛选的队列，记录上一次本地位置。Windows 的 [Player.Play](../../winui3/Playback/Player.cs) 释放上一首的播放资源，通过 [Library.Select](../../winui3/Core/Library.cs) 记录选择，刷新歌词，在需要播放时调用 `Resume`。
3. 两端切歌均应取消旧请求。连续选 A、B、C 时，迟到的歌词、封面、流地址和元数据只能应用到对应的曲目与账户。用慢速响应验证这一点。

## 本地与远程音频

- SwiftUI 用 `AVAudioPlayer` 打开当前本地文件。[StreamPlayback](../../swiftui/Sources/LyricsAdapter/StreamPlayback.swift) 负责 AVPlayer 远程播放，[RemoteAudioSource](../../swiftui/Sources/LyricsAdapter/RemoteAudioSource.swift) 处理分段与回退。对云端歌曲，先解析来源和授权，再生成播放请求。
- Windows 由 [RemotePlayback](../../winui3/RemotePlayback.cs) 接入 `OpenRemote`，本地和远程最终都交给媒体播放器。需要检查格式时看 [M4AMetadata](../../winui3/Core/M4AMetadata.cs) 与网络层的 Range 处理。
- 音乐源只提供歌曲与播放信息。播放器负责中断、进度、分段读取和临时文件回收。优先读取所需片段。远端 M4A 缺少分段支持时可能暂存整首，需验证上限、取消和断网后的清理。

## 歌词时钟

SwiftUI 由 `Player.updateTime` 把媒体时间交给 `PlaybackClock`。`refreshLyrics` 在切歌时取消先前解析任务，使用 [CaptionFile](../../swiftui/Sources/LyricsAdapter/CaptionFile.swift) 读取外部文件、内嵌标签或插件结果。`seekLyric` 用歌词行时间减去提前量后跳转。菜单栏和专注模式共享播放器进度。

Windows 的 `Player.Tick` 取得媒体位置，`CaptionMs` 在毫秒时间上加当前曲目的 `AdvanceMs`。[PlaybackClock](../../winui3/Playback/PlaybackClock.cs) 校准合成动画，[LyricTimeline](../../winui3/Rendering/LyricTimeline.cs) 负责视觉跟随。行入场动画、歌词点击时间和任务栏进度应分开核对。

修改歌词时序时，用一行起点为 10 秒的自写样例设置提前 500 毫秒。显示和点击都应对应音频 9.5 秒。暂停时高亮停住，跳播后立即定位，手动滚动结束后恢复跟随。文件自身的偏移和用户偏移各处理一次。
