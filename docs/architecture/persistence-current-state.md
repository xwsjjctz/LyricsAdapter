# 曲库数据、迁移与恢复

两端均使用 SQLite，各自定义表结构和序列化格式。开发运行通常共用当前登录用户的原生目录。备份时先退出相关客户端，保留整个目录和原音频文件。账户密钥还受当前用户的钥匙串或 DPAPI 保护。

| 数据 | macOS | Windows |
| --- | --- | --- |
| 数据根目录 | `~/Library/Application Support/LyricsAdapterSwiftUI/` | `%LOCALAPPDATA%\LyricsAdapter.WinUI3\` |
| 曲库 | `library.sqlite`，由 [GRDB 存储层](../../swiftui/Sources/LyricsAdapter/LibraryStore.swift) 管理 | `library.sqlite`，由 [Microsoft.Data.Sqlite 存储层](../../winui3/Core/Store.cs) 管理 |
| 插件与凭据 | `Plugins/` 和用户钥匙串 | `Plugins/`、`Runtimes/` 和当前用户的 DPAPI |
| 旧客户端输入 | `~/.la/state.sqlite3` | `%USERPROFILE%\.la\state.sqlite3` |

## 启动运行期与关闭提交

**macOS** 的 [Player.save](../../swiftui/Sources/LyricsAdapter/Player.swift) 组装 `Session`。`LibraryStore` 维护 `track`、`playlist`、`playlistItem`、`session`，目录改变和元数据修复有独立的写入分支。播放远程来源时普通会话保存 `localResume` 的本地曲目、位置和路径，浏览来源与筛选也只保存可恢复的本地项。手动导入的远程队列有单独迁移路径。

**Windows** 的 [MainWindow](../../winui3/MainWindow.cs) 调用 `Store.Load/Save`。`songs` 保存本地曲目，`session` 记录偏好、浏览和播放来源、选曲、位置、搜索与滚动。`remote_routes` 保留云端、在线历史和播放歌单的可恢复信息。播放中的平台歌单以 `playlist` 队列保存。事务中只在 `DirtyTracks` 时重写本地目录，远程快照未变化时复用，保存前移除运行期连接、封面链接和音轨探测信息。

读取失败时，两端都会提示并停用本次会话的写入。排查时保存原库和出错阶段，切勿直接用空白存档覆盖。存储修改需要核对启动、修改、退出、再次打开和异常回退。

## 标识、缓存与用户文件

- 本地曲目保留规范化路径。云端还需要保留服务、账户和远程路径或文件 ID。相同歌名、同名文件以及不同账户中的同一媒体键都可能指向不同资源。
- 保留歌曲关联和可复用的封面缓存。Windows 的 `Paths.Cache` 定位到 `Covers/`。SwiftUI 的 [Covers](../../swiftui/Sources/LyricsAdapter/Covers/) 和 [OnlineArtwork](../../swiftui/Sources/LyricsAdapter/OnlineArtwork.swift) 根据来源加载封面。临时 URL 与认证头仅供当次请求使用。
- 移出曲库保留音频文件。MP3 和 FLAC 的标签编辑导出新副本，M4A 标签只读。验收请检查[副本中的真实元数据](../guides/verify-flac-metadata.md)。

## 首次导入与升级

### macOS

首次创建时依次查找同目录的 `session.json`、旧 SwiftUIDemo 会话和 [Electron 数据](../../swiftui/Sources/LyricsAdapter/ElectronMigration.swift)。已有数据库以自身内容为准。可用的 Electron 数据通过路径去重补入遗漏歌曲，曲目和 `electronImport` 标记一起提交。失败后保留原库并可重试，成功后已移除歌曲不会因重启重新出现。

如需从 Electron 迁移账户、插件和远程队列，请先在 [0.8.2 完成导入](../../swiftui/README.md#从-electron-导入账户和插件)。新版继续读取已导入的数据，停用迁移助手和应用内回退。两套存档独立，编辑不会双向同步。

### Windows

独立安装首次启动经 [ElectronImport](../../winui3/Core/ElectronImport.cs) 只读导入本地记录与部分设置。旧版自动升级走 [ProfileMigration](../../winui3/Core/ProfileMigration.cs)，在 `%LOCALAPPDATA%\LyricsAdapter.Backups\transition-<id>` 暂存与合并，校验后替换。保留旧 WinUI 目录以便恢复。`electron-v1.json` 防止重复迁入。

构建迁移工具时还要核对安装器中的原生文件、版本与摘要。回滚前先退出两版、另存最新数据，按 [Windows 切换与恢复说明](../../winui3/README.md#electron-自动切换)操作。
