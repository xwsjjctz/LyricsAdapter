# 历史资料索引

当前实现请查阅[原生开发文档](../README.md)。以下文件记录各自撰写时的客户端、目录与假设。归档保留原文中的路径、命令与待办，执行前请对照当前代码。调整后的 Markdown 链接用于定位现存文件。

## Electron 冻结前

- 架构与数据见[四槽与 IPC](electron/architecture/overview.md)、[播放](electron/architecture/playback-flow.md)、[SQLite](electron/architecture/persistence-current-state.md)、[FLAC 标签问题](electron/guides/verify-flac-metadata.md)。
- 云端授权实验见 [Google Drive POC](electron/architecture/gdrive-poc.md) 与[后续接入](electron/architecture/gdrive-music-source.md)。当前仍需按账户区分来源，保留远程文件身份和按需读取。
- 插件见[旧宿主](electron/plugins/README.md)、[升级机制](electron/plugins/updates.md)、[音乐源](electron/music-source-plugins.md)、[v1 接口](electron/development/music-plugin-development.md)和[平台草案](electron/development/plugin-platform-design.md)。
- 调试与性能见 [CDP、主进程和内存基准](electron/DEBUGGING.md)、[2026 年 6 月性能记录](electron/development/performance-optimization-todo.md)、[9 月内存分析](electron/development/render-memory-optimization-analysis.md)。
- 交互见[产品方向](electron/development/product-direction.md)、[命令面板提案](electron/development/command-palette-plan.md)、[专注布局](electron/development/focus-mode-layout.md)和[玻璃桥接](electron/development/macos-focus-glass.md)。现行播放器同时保留海报墙和列表。

## 设计与审查记录

- 2025 年 UI 资料包括[设计计划](new-ui-plan.md)、[实现记录](new-ui-implementation.md)和[7 月笔记](new-ui-notes-2025-07-03.md)。
- 2026 年审查和改造见[4 月代码审查](code-review-2026-04-27.md)、[代理约定审计](agent-instructions-audit.md)、[9 月待办](refactor-backlog-2026-09.md)、[10 月架构审查](architecture-review-2026-10.md)、[11 月旧客户端待办](electron/development/refactor-backlog.md)。
- 其他记录包括[重构计划](refactor-plan.md)、[路线图](refactor-roadmap.md)、[元数据修复](metadata-fix-summary.md)、[Tauri 迁移尝试](tauri-migration.md)和 [WinUI 3 初期选型](winui3/early-design.md)。
