# LyricsAdapter 开发文档

播放器在 [macOS](../swiftui/README.md) 和 [Windows](../winui3/README.md) 原生开发。安装和日常操作见[用户指南](../README.md)。首次贡献请读[贡献指南](../CONTRIBUTING.md)。

## 从任务开始

| 目标 | 入口 |
| --- | --- |
| 编译、运行、隔离用户数据或排查日志 | [调试与验证](DEBUGGING.md) |
| 修改快捷键、曲库、云端或界面 | [常见任务与验收清单](development/native-workflows.md) |
| 找到两端的状态读写方 | [架构概览](architecture/overview.md)、[播放与歌词时钟](architecture/playback-flow.md) |
| 排查重启、导入或恢复 | [数据与迁移](architecture/persistence-current-state.md)、[检查 FLAC 标签](guides/verify-flac-metadata.md) |
| 修改海报拼贴、列表转场与专注模式 | [布局和渲染](architecture/rendering.md) |
| 接入在线音乐或开发插件 | [音乐源安装](music-source-plugins.md)、[插件支持矩阵](plugins/README.md)、[音乐源开发](development/music-plugin-development.md) |
| 打包、签名、移交、发布或恢复更新 | [双端发布流程](release.md) |
| 代理协作与 OpenSpec | [仓库约定](../AGENTS.md)、[变更流程](agent-workflow.md) |

## 目录与职责

- [swiftui/](../swiftui/) 和 [winui3/](../winui3/) 分别包含应用、测试、资源和平台打包入口。[任务栏宿主](../winui3/windows-taskbar-host/) 随 Windows 客户端维护，旧安装链路仍复用其源码。
- [packages/plugin-sdk/](../packages/plugin-sdk/) 面向插件作者，[packages/plugin-runtime/](../packages/plugin-runtime/) 提供 JS 运行时与公共契约。[examples/plugins/](../examples/plugins/) 提供可打包示例。
- [assets/](../assets/) 保存共享图标、字体和许可。另见[第三方声明](THIRD_PARTY_NOTICES.md)和 [SwiftUI 声明](../swiftui/NOTICES.md)。
- [scripts/native/](../scripts/native/) 负责本机检查与资源工具，[scripts/plugins/](../scripts/plugins/) 负责 SDK 和插件分发，[scripts/release/](../scripts/release/) 负责发布，[scripts/compatibility/](../scripts/compatibility/) 负责旧版升级与恢复。通常从根 [package.json](../package.json) 调用同名 npm 命令。
- [legacy/electron/](../legacy/electron/) 保留冻结源码和专用测试。[历史资料](archive/README.md) 收录旧版架构、原型、调试记录与审查报告。
