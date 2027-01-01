# 原生播放器架构

macOS 使用 SwiftUI、AppKit 与 AVFoundation，Windows 使用 WinUI 3、Win2D 与 Windows MediaPlayer。两个应用各自维护曲库和播放引擎，通过一致的交互约定、插件契约和迁移规则保持兼容。

| 查找内容 | macOS | Windows |
| --- | --- | --- |
| 启动与窗口 | [main.swift](../../swiftui/Sources/LyricsAdapter/main.swift)、[PlayerWindow](../../swiftui/Sources/LyricsAdapter/PlayerWindow.swift) | [App.xaml.cs](../../winui3/App.xaml.cs)、[MainWindow](../../winui3/MainWindow.cs) |
| 曲库与选曲 | [LibraryView](../../swiftui/Sources/LyricsAdapter/LibraryView.swift)、[Catalog](../../swiftui/Sources/LyricsAdapter/Catalog.swift) | [LibraryActions](../../winui3/LibraryActions.cs)、[Library](../../winui3/Core/Library.cs) |
| 搜索和指令 | [CommandPaletteView](../../swiftui/Sources/LyricsAdapter/CommandPaletteView.swift)、[Shortcuts](../../swiftui/Sources/LyricsAdapter/Shortcuts.swift) | [CommandPalette](../../winui3/CommandPalette.cs)、[Shortcuts](../../winui3/Shortcuts.cs) |
| 播放与歌词 | [Player](../../swiftui/Sources/LyricsAdapter/Player.swift)、[CaptionFile](../../swiftui/Sources/LyricsAdapter/CaptionFile.swift) | [Player](../../winui3/Playback/Player.cs)、[Lyrics](../../winui3/Core/Lyrics.cs) |
| 云端文件 | [WebDAVClient](../../swiftui/Sources/LyricsAdapter/WebDAVClient.swift)、[GDriveClient](../../swiftui/Sources/LyricsAdapter/GDriveClient.swift) | [CloudSettings](../../winui3/CloudSettings.cs)、[Network](../../winui3/Core/Network/) |
| 插件 | [PluginService](../../swiftui/Sources/LyricsAdapter/PluginService.swift)、[PluginJSCRuntime](../../swiftui/Sources/LyricsAdapter/PluginJSCRuntime.swift) | [PluginManager](../../winui3/Core/Plugins/PluginManager.cs)、[guest.mjs](../../winui3/Plugins/guest.mjs) |
| 数据库 | [LibraryStore](../../swiftui/Sources/LyricsAdapter/LibraryStore.swift) | [Store](../../winui3/Core/Store.cs) |
| 窗口外歌词 | [MenuBarLyrics](../../swiftui/Sources/LyricsAdapter/MenuBarLyrics.swift) | [TaskbarLyrics](../../winui3/Playback/TaskbarLyrics.cs)、[Win32 宿主](../../winui3/windows-taskbar-host/win32/Main.cpp) |

## 曲库状态的写入方

在列表浏览另一张歌单时，按「下一首」应从播放队列取歌。只有发出选曲或播放整组等明确意图，才从当前浏览内容建立新的播放队列。

- **SwiftUI** 的 `Player` 管理 `shelf` 与 `filters`，组合成 `browser`。`Catalog` 提供曲目和歌单索引。`browse` 变更浏览来源，`play` 将浏览路径赋给 `active`，远程歌曲还会保留自己的 `streamQueue`。导入、重排、移除和后台修复经 `Player` 更新目录并调用 `save`。
- **WinUI 3** 的 `Library.View` 保存浏览来源，`Active`、`Current` 与 `Queue` 表示正在播放的来源、歌曲和队列。`Player.Play` 调用 `Library.Select`。`Library.Move`、`Remove` 和 `ReplaceRemote` 负责修改集合。`MainWindow.Save` 把当前曲库交给 `Store.Save`。
- 视图使用曲目标识定位。改变列数、调整歌单可见性和搜索筛选应保留当前播放状态。移除当前歌曲或注销账户时需要额外检查队列和暂停行为。

## 跨端边界

[插件 SDK](../../packages/plugin-sdk/) 面向插件作者。[共享运行时](../../packages/plugin-runtime/) 供 Windows 适配器和兼容工具使用。SwiftUI 在 JavaScriptCore 中实现对应接口。契约可在两端解析，实际可用的操作仍取决于[宿主支持范围](../plugins/README.md)。

[Electron](../../legacy/electron/) 保留旧版数据和安装兼容用途。Windows 过渡包与 WinUI 共用同一份任务栏宿主源码。macOS 保留本地曲库导入。账户迁移助手和恢复包仅供 0.8.2 等历史版本使用，相关[兼容代码](../../swiftui/Packaging/Migration/)不参与新版编译。修改目录或打包输入时，应同时查看[双端发布流程](../release.md)。

继续阅读[Google Drive 授权与扫描](gdrive-music-source.md)、[播放与歌词时钟](playback-flow.md)、[数据库与迁移](persistence-current-state.md)、[海报、列表与专注模式](rendering.md)。旧的四槽状态、IPC 与 React 组件说明请查阅 [Electron 归档](../archive/electron/architecture/overview.md)。
