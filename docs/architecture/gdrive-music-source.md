# Google Drive 云端曲库

使用桌面 OAuth 客户端，在「设置 → 云端」配置自己的 Client ID，按需填写 Client Secret。完成浏览器授权，选择音乐文件夹或填入文件夹 ID，扫描后从曲库进入。选择文件夹限定应用扫描的范围。OAuth 请求的是整个 Drive 的只读访问权限。

| 环节 | macOS | Windows |
| --- | --- | --- |
| 管理连接 | [CloudSettingsView](../../swiftui/Sources/LyricsAdapter/CloudSettingsView.swift) | [DriveSettings](../../winui3/DriveSettings.cs) |
| 登录、刷新和回调 | [GDriveAuth](../../swiftui/Sources/LyricsAdapter/GDriveAuth.swift) 申请 `drive.readonly`、`openid` 和 `email` | [Drive](../../winui3/Core/Network/Drive.cs) 申请 `drive.readonly` |
| 目录和媒体 | [GDriveClient](../../swiftui/Sources/LyricsAdapter/GDriveClient.swift)、[RemoteAudioSource](../../swiftui/Sources/LyricsAdapter/RemoteAudioSource.swift) | [CloudFiles](../../winui3/Core/Network/CloudFiles.cs)、[MediaStream](../../winui3/Core/Network/MediaStream.cs) |

两端使用系统浏览器、PKCE 和本机回环回调。排查授权失败时核对客户端类型、实际申请的权限、取消或超时，以及回环请求是否到达当前进程。不要把回调 URL、凭据或令牌贴进问题报告。

目录扫描需要处理分页、快捷方式与同名条目。以服务、账户和文件 ID 识别远程音频，播放或跳转时再按需请求媒体。更换账户后检查旧目录和请求失效，确认其他来源的播放与筛选仍可用。保存规则见[持久化说明](persistence-current-state.md)。

历史对照见 [Picker 与 drive.file 实验](../archive/electron/architecture/gdrive-poc.md)和 [Electron 接入记录](../archive/electron/architecture/gdrive-music-source.md)。
