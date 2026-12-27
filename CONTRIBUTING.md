# 贡献指南

## 开发环境

按 [.nvmrc](.nvmrc) 选择 Node.js 版本，运行 `npm ci` 安装锁定的依赖。
用 `npm run electron:dev` 启动桌面版，或用 `npm run dev` 只调试浏览器界面。
桌面开发版与安装版共享曲库和设置。调试端口与隔离环境见[调试指南](docs/DEBUGGING.md)。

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

- 按[状态所有权](docs/architecture/overview.md#曲库状态的写入方)放置变更。更新 React 或
  store 中的共享状态时保留旧快照，避免原地修改导致订阅者漏掉更新。
- 在接收用户输入或外部数据的边界验证内容。能恢复的错误就地处理，其余保留原因交给调用方。
  需要用户处理时，界面说明影响和可选操作。用对应进程的 logger 记录诊断信息，避免重复记录或泄露凭据。
- 渲染进程通过 `src/services/desktopAdapter.ts` 的 `getDesktopAPI()`、`getDesktopAPIAsync()`
  或 `isDesktop()` 访问桌面能力。浏览器模式下处理好桥接不可用的情况。
  修改 IPC 时核对[契约与调用链](docs/architecture/overview.md#preload-桥)。

## Pull Request

说明改动解决了什么问题、影响哪些行为、如何验证，以及尚未覆盖的环境。
代理按[验证规则](AGENTS.md#verification)执行检查。
合入 `master` 前，等待 [CI](.github/workflows/pr-check.yml) 通过，并由至少一人完成评审。

## 发布

维护者同步更新 `package.json` 和 `package-lock.json`。按[发布流程](docs/DEBUGGING.md#构建与发布边界)
从同一提交分别运行 `npm run release:win` 和 `npm run release:mac`，在 Mac 运行 `npm run release:import` 汇总。
已配置受限 SSH 时也可在 Windows 运行 `npm run release:build`。取得发布授权并完成检查后，在汇总机上运行
`npm run release:publish`，验证通过后自动公开双端版本。
GitHub 在公开 Release 时创建标签，禁止手动推送 `v*` 标签。
`v0.*` 和带预发布后缀的版本（如 `v1.0.0-beta.1`）为预发布，其余版本为正式发布。
