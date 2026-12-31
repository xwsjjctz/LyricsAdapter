# 编写音乐源插件

先按[快速开始](../plugins/getting-started.md)准备 SDK 与打包环境。注册接口见 [music.source](../plugins/api.md#musicsource100)，旧版迁移见 [API v1](../plugins/versioning.md#旧音乐-api-v1)。现有 QQ 和网易云插件在 [独立仓库](https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins) 维护。

## 清单和注册

以下是新格式最小清单结构。若需访问私有账户，按需声明 `permissions.secrets: "own"`，网络地址替换成实际服务的精确 origin。

```json
{
  "manifestVersion": 1,
  "id": "example-source",
  "name": "Example Source",
  "version": "1.0.0",
  "main": "index.cjs",
  "coreApi": "^1.1.0",
  "extensionApis": { "music.source": "^1.0.0" },
  "permissions": { "network": ["https://example.com"] },
  "contributes": { "providers": [
    { "type": "music.source", "id": "default", "name": "Example Source" }
  ] }
}
```

在 `activate(context)` 中调用 `context.extensions.register('music.source', 'default', source)`。`source` 实现 [MusicPlugin](../../packages/plugin-runtime/shared/musicPlugin.ts)，包含 `provider`、`validateCookie`、`invoke` 与 `streamHeaders`。同一插件只能声明一个音乐源，`provider.id` 与清单 ID 一致。不要假设任意自定义 ID 都会获得官方音源的扫码界面。

## 返回值与调用方

| 调用 | 约定 |
| --- | --- |
| `searchMusic`、`getRecommendedSongs`、可选 `getSongDetails` | 返回 [OnlineSong](../../packages/plugin-runtime/shared/onlineMusic.ts)。稳定字符串 `songmid` 与媒体键 `mediaMid` 分开，`interval` 以秒计，`singer` 是对象数组 |
| `getMusicUrl`、`streamHeaders` | 选曲后按要求的音质取得 HTTPS 地址、实际音质和必要请求头，交给播放器分段读取。搜索结果无需解析播放链接 |
| `getLyrics` | 无歌词时返回 `null`。提供逐字数据时保留 `lyrics` 回退文本，`wordLyricsFormat` 对应 QRC 或 YRC |
| `getPlaylists`、`getPlaylistSongs` | 使用稳定歌单 ID，按 offset 和 limit 分页，避免在歌单目录中加载所有歌曲 |
| `getRawCookie`、`hasCookie`、`requiresCookie`、`validateCookie` | 区分匿名和已登录能力。凭据存入专属密钥空间，失败和注销后核对旧会话失效 |

补齐接口中其余必需方法（包括 `getCoverUrl`），核对 [SwiftUI](../../swiftui/Sources/LyricsAdapter/PluginService.swift) 和 [WinUI](../../winui3/Core/Plugins/OnlineProvider.cs) 的实际消费逻辑。仅在代码侧返回来源数据，不直接改播放器队列或数据库。

## 验证

契约样例在 [musicPluginContract.ts](../../scripts/plugins/musicPluginContract.ts)。使用 `npm run plugins:check` 检查 SDK 与声明，`npm run plugins:package -- <插件目录>` 生成本地包。在两个原生应用分别检查无插件启动、安装、启用、匿名搜索、登录与退出、分页、缺少音质、连续切歌中断和重新安装。测试使用独立资料及自写响应，避免携带个人账户。

[原始 API v1 设计与测试记录](../archive/electron/development/music-plugin-development.md) 仅供兼容排查。
