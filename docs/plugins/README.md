# 插件开发

当前 [SDK 包](../../packages/plugin-sdk/package.json)为 **1.4.0**，公共核心 **1.1.0**，扩展为 `music.source@1.0.0` 和 `lyrics.translation@1.3.0`。插件清单使用 `manifestVersion: 1`，旧音乐插件的 `apiVersion: 1` 继续兼容。包版本、协议版本与宿主界面能力分别核对。

- [第一个插件](getting-started.md)涵盖准备环境、打包、安装与实际调用。
- [API 参考](api.md)和[版本与迁移](versioning.md)说明注册、权限、网络、配置、缓存和旧版兼容。
- [音乐源安装与目录](../music-source-plugins.md)、[编写音乐源](../development/music-plugin-development.md)、[分发与更新](updates.md)分别面向使用者、插件作者和发布者。

## 宿主支持范围

| 项目 | macOS SwiftUI | Windows WinUI 3 |
| --- | --- | --- |
| 运行环境 | [JavaScriptCore](../../swiftui/Sources/LyricsAdapter/PluginJSCRuntime.swift)，内置有限的兼容接口 | [Node 子进程](../../winui3/Core/Plugins/PluginGuest.cs)，首次按需下载并核验运行时 |
| 管理入口 | [PluginSettingsView](../../swiftui/Sources/LyricsAdapter/PluginSettingsView.swift)，官方目录和本地包 | [PluginSettings](../../winui3/PluginSettings.cs)，官方目录、本地包和旧版候选项。预览模式禁用插件 |
| 音乐源 | [PluginService](../../swiftui/Sources/LyricsAdapter/PluginService.swift) 负责能力、登录、歌单和播放解析 | [OnlineProvider](../../winui3/Core/Plugins/OnlineProvider.cs) 通过 [guest](../../winui3/Plugins/guest.mjs) 请求提供者 |
| 歌词翻译 | 可校验和注册提供者，当前播放器没有发起翻译的界面入口 | [Online.Translation](../../winui3/Online.cs) 选择提供者和中、英、日、韩目标语言，确认后发送当前歌词与时间 |
| 私有存储 | 应用支持目录下的 `Plugins/`，凭据用钥匙串，`context.cache` 只在运行时内存中 | 本地应用数据目录下的 `Plugins/`，凭据使用 DPAPI，`context.cache` 由插件私有目录保存 |
| 版本替换 | 使用官方目录可用版本或本地安装包，替换后检查启用状态 | 官方目录过滤已安装项，可通过本地安装包替换并重新核对授权 |

[公共类型](../../packages/plugin-runtime/shared/plugin.ts) 由 [SDK](../../packages/plugin-sdk/index.ts) 导出。修改跨端能力时检查 JavaScriptCore 的清单解析、桥接实现、Windows 的 Node 适配及消费端。SDK 声明的可选字段和管理接口不保证每个应用都提供按钮。

## 权限和排障

只安装可信插件。使用 `permissions.network` 声明请求地址，凭据走 `permissions.secrets`，不要把 Cookie、令牌和完整歌词写到日志。插件内部只依赖公开 SDK，自包含打包，避免依赖本机模块、文件系统、应用私有 IPC 或进程全局变量。

先核对插件 ID、清单版本和启用状态，再检查提供者注册、账户、目标服务和请求取消。Windows 宿主适配器静默处理插件日志，查看运行时下载提示和[原生诊断](../DEBUGGING.md#windows)。SwiftUI 在 [PluginPackage](../../swiftui/Sources/LyricsAdapter/PluginPackage.swift) 与运行时激活入口设置断点。区分安装成功和首次实际调用成功。

[逐行示例](../../examples/plugins/lyric-translation/index.ts) 不请求外部翻译服务。[大语言模型示例](../../examples/plugins/llm-translation/README.md) 演示密钥、端点和缓存，真实调用可能向所配置的服务发送歌词。
