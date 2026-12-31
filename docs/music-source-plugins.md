# 音乐源插件安装与维护

QQ 和网易云的服务实现位于 [LyricsAdapter-Music-Plugins](https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins)。本地播放和 WebDAV 不依赖音乐源插件。开发新音源请看[开发指南](development/music-plugin-development.md)和[宿主支持范围](plugins/README.md)。

## 启动与安装

1. 打开完整的原生应用，在「设置 → 插件」刷新官方目录，或选择可信的本地 `.laplugin`。核对名称、版本和来源，确认安装后检查启用开关。
2. 在音源支持的情况下，用二维码或 Cookie 验证登录。不要在日志、截图或问题报告里附带令牌或 Cookie。
3. 从命令面板搜索。Windows 需要选择在线搜索才会把关键词发给音源。支持歌单的插件在启用且登录后可列出歌单。未出现时检查登录状态、歌单显示设置和网络。
4. 选择曲目后由宿主请求实际流地址。音质、下载和账户权限取决于来源。更换账号或卸载前保留需要的配置，重新安装后可能需要重新登录。

macOS 使用系统 JavaScriptCore。Windows 首次请求目录或调用插件时按需下载并校验 Node，预览模式禁用插件。用户数据路径见[原生存储](architecture/persistence-current-state.md)。旧版的 `~/.la/plugin/` 仅用于兼容导入，原生安装请使用设置页。

## 开发和分发

插件作者在独立仓库开发协议实现。本仓库负责 [SDK](../packages/plugin-sdk/)、[共享契约](../packages/plugin-runtime/shared/)、[打包](plugins/getting-started.md)和[可选更新清单](plugins/updates.md)。本地包由清单、打包代码和代码摘要组成。官方目录另校验整个包的摘要。代码摘要与文件摘要的输入不同，更新时需一起核对。

## 官方目录 v2

`catalog.json`（`apiVersion: 1`）只能列出 `qq` 与 `netease`，旧版本应用遇到其他 ID 会把整个目录判为无效。为了让官方目录收录翻译等其他插件，同时不影响已安装的旧版本，新增独立文件 `packages/catalog.v2.json`：

```json
{
  "apiVersion": 2,
  "plugins": [
    { "id": "qq", "name": "QQ 音乐", "kind": "music.source", "version": "0.1.1", "file": "qq.laplugin", "sha256": "…" },
    {
      "id": "llm-translation", "name": "大语言模型歌词翻译", "kind": "lyrics.translation", "version": "1.0.0",
      "url": "https://github.com/xwsjjctz/LyricsAdapter-LLM-Translation/releases/download/v1.0.0/llm-translation.laplugin",
      "sha256": "…", "description": "…"
    }
  ]
}
```

- 支持 v2 的应用先读 `catalog.v2.json`；只有它不存在（404）时才回退到 `catalog.json`。v2 文件格式错误时报错，不会静默回退。旧版本应用只读 `catalog.json`，因此该文件保持只含 QQ/网易云。
- `id` 为任意合法插件 ID，`name` 必填（最多 100 字符），`kind` 为 `music.source` 或 `lyrics.translation`，`description` 可选（最多 500 字符），最多 100 项。
- 安装包二选一：`file`（必须是 `<id>.laplugin`，位于本目录）或 `url`（必须是 `https://github.com/xwsjjctz/<仓库>/releases/download/<tag>/<id>.laplugin`）。`sha256` 是安装包完整字节的 SHA-256，必填；安装时还会校验包内代码哈希、ID 和版本。

SwiftUI 的目录解析见 [PluginCatalog](../swiftui/Sources/LyricsAdapter/PluginCatalog.swift)，Windows 经 [guest](../winui3/Plugins/guest.mjs) 使用 [musicPluginCatalog](../packages/plugin-runtime/musicPluginCatalog.ts)。目录条目与安装状态分别处理。
