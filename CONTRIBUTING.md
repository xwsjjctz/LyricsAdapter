# 贡献指南

## 从源码启动

活跃客户端是 [SwiftUI](swiftui/README.md) 和 [WinUI 3](winui3/README.md)。共享功能、快捷键和界面文案同步维护两端，平台实验可单独验证。冻结的 [Electron 源码](legacy/electron/) 用于旧版兼容。改动插件、迁移、恢复或安装器时仍需检查旧版入口。

按 [.nvmrc](.nvmrc) 选择 Node.js 24.19.0，在仓库根目录运行 `npm ci`。启动前先看[数据隔离](docs/DEBUGGING.md)，以免在个人曲库中做实验。

- macOS 15+ 安装 Swift 6.1+ 和配套 Xcode 命令行工具，运行 `npm run swift:dev`。
- Windows x64 安装 .NET 10 SDK、Windows SDK 10.0.26100.0（含 FXC）、uv、MSVC x64，运行 `npm run winui:dev`。
- 两端的开发命令都编译并启动 Debug 版。修改后退出应用，重新执行命令。

## Git 工作流

从 `master` 创建聚焦本次改动的分支。分支名用小写英文和短横线，如
`feature/add-lyrics-editor`。按用途选择 `feature/`、`fix/`、`refactor/`、`docs/`
或 `perf/` 前缀。工具或用户指定了前缀时沿用其要求。

推送时用 `git push -u origin <分支名>` 设置上游，通过 PR 合入 `master`。
代理执行 Git 操作时遵循 [AGENTS.md](AGENTS.md#git) 的授权范围。

## 提交规范

按 [Conventional Commits](https://www.conventionalcommits.org/) 写标题。
首行用 `<type>: <中文摘要>`，通常不超过 72 字符。可选正文说明动机或影响。

| 类型 | 用途 |
| --- | --- |
| `feat` | 新功能 |
| `fix` | 修复缺陷 |
| `refactor` | 重构 |
| `docs` | 文档 |
| `chore` | 构建、依赖或配置 |
| `perf` | 性能优化 |
| `ci` | 持续集成与发布流程 |

例如 `fix: 切换曲库视图时保留播放进度`。

## 代码边界

1. 从[原生架构](docs/architecture/overview.md)定位用户操作、状态的读写方与可观察结果。改动持久化格式前同时检查两端的读写、导入与恢复逻辑。
2. 浏览歌单时保留播放队列，重启恢复暂停。区分本地与远程标识，按需打开音频，复用封面缓存。视图转换与歌词时钟见[播放流程](docs/architecture/playback-flow.md)和[渲染说明](docs/architecture/rendering.md)。
3. 为图标控件提供辅助功能名称，必要提示直接显示在界面中。外部数据在入口校验，错误保留原因并给用户下一步操作。日志和复现材料请去掉凭据、播放链接和私人曲库信息。
4. [插件 SDK](packages/plugin-sdk/) 和[共享运行时](packages/plugin-runtime/)分开维护。变更契约时对照 [JavaScriptCore 与 Node 支持范围](docs/plugins/README.md)，保留旧格式兼容。

## 检查范围

用 `npm test` 运行本机原生测试。提 PR 到 `master` 或发版前运行 `npm run check`。macOS 通过 SwiftPM 构建和测试，Windows 编译精简版再执行迁移套件。插件、任务栏和完整安装器需要[专项验证](docs/DEBUGGING.md)。界面改动请检查横竖屏、交互过渡与减少动态效果。代理按 [AGENTS.md](AGENTS.md#verification) 的授权范围执行。

## Pull Request

说明改动解决了什么问题、影响哪些行为、如何验证，以及尚未覆盖的环境。
附上相关截图或复现操作，列出未运行的专项验证。
合入 `master` 前，等待 [CI](.github/workflows/pr-check.yml) 通过，并由至少一人完成评审。

## 发布

维护者同步更新 `package.json` 和 `package-lock.json`。按[发布流程](docs/release.md#构建与发布边界)
在 Mac 运行 `npm run release:build`，由 GitHub Actions 构建 Windows，Mac 本机签名、公证并校验两端文件。
可选双端独立打包或受限 SSH 方式。取得发布授权并完成检查后，在汇总机上运行
`npm run release:publish`，验证通过后自动公开双端版本。
GitHub 在公开 Release 时创建标签，禁止手动推送 `v*` 标签。
`v0.*` 和带预发布后缀的版本（如 `v1.0.0-beta.1`）为预发布，其余版本为正式发布。
