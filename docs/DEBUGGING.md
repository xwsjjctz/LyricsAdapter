# 原生客户端调试

在仓库根目录用 [.nvmrc](../.nvmrc) 指定的 Node.js 执行 `npm ci`。安装包面向用户，以下命令供源码开发使用。调试版默认可以读写当前用户的曲库，启动前先选择数据环境。

## macOS

1. 准备 macOS 15+、Swift 6.1+ 和配套 Xcode 命令行工具。`npm run swift:dev` 从 [Package.swift](../swiftui/Package.swift) 启动调试版。首次运行需要拉取 SwiftPM 依赖。也可用 Xcode 打开清单，在 [main.swift](../swiftui/Sources/LyricsAdapter/main.swift) 或 [Player.swift](../swiftui/Sources/LyricsAdapter/Player.swift) 设断点。
2. 使用独立 macOS 用户隔离数据库、钥匙串和旧版导入。普通开发运行与安装版共用 `~/Library/Application Support/LyricsAdapterSwiftUI/`。退出应用后备份整个目录，包含 `library.sqlite` 和 `Plugins/`。首次运行可能只读导入 `~/.la/state.sqlite3`，详见[迁移规则](../swiftui/README.md#首次迁移)。
3. 编译和启动失败先看终端第一条错误、Xcode 控制台、系统「控制台」按 LyricsAdapter 筛选的消息，以及界面中的导入或保存错误。存档损坏时保留原始文件并在副本中重现，避免用空库覆盖。
4. 专注模式卡顿或缺字，用 `LA_DISABLE_MELISMA=1 npm run swift:dev` 对照回退渲染。若差异只出现在应用包，检查 Metal 资源、SDK 版本和辅助功能设置。见[原生版说明](../swiftui/README.md#运行和构建)。

调试版启动时只恢复本地保存的队列，跳过插件在线歌单的自动刷新，避免每次重新编译后启动都要授权读取 QQ 等插件的 Cookie。需要调试歌单时，在「设置 → 插件」点「加载在线歌单」。该按钮只在有已启用、已配置登录且支持歌单的音乐源时显示。更改插件或登录状态也会刷新歌单。实际访问登录信息时，macOS 仍可能要求钥匙串授权。正式版保留启动自动刷新。

`npm run swift:build` 打包到 `swiftui/LyricsAdapter.app`，默认使用临时签名。验证离线分发时，检查包内的 `CorrespondingSource.zip`、依赖源码、资源和许可，并在单独目录按包内 README 的 SwiftPM 步骤构建。

升级旧工作区后，如果 Sparkle 或 Git 依赖报错仍指向 `native/swiftui/.build/`，关闭正在构建的 Xcode 和 SwiftPM，先把 `swiftui/.build/` 移到仓库外备份，再重新构建。SwiftPM 会按锁文件重新解析本机缓存和依赖，曲库无需迁移。

## Windows

准备 Windows x64、.NET 10 SDK、Windows SDK 10.0.26100.0（含 FXC）、uv 和 MSVC x64。可用 Visual Studio 打开 [LyricsAdapter.slnx](../LyricsAdapter.slnx)。常用启动方式如下。

| 命令 | 范围 |
| --- | --- |
| `npm run winui:dev` | 完整 Debug 版，使用当前用户数据库 |
| `npm run winui:dev -- -Preview -Portrait -Focus` | 静音预览竖屏专注模式，可去掉后两个选项查看曲库 |
| `.\winui3\Build.ps1 -NoPlugins -NoTaskbar -Run` | 跳过插件与任务栏，仍会使用个人数据库 |
| `npm run winui:build` | 完整 Release 构建，终端打印可执行文件路径 |
| `npm run winui:pack` | 使用 PowerShell 7 在 `winui3/.artifacts/publish/installer/` 生成安装器和更新包 |

[预览模式](../winui3/README.md#用户数据)跳过持久化、用户插件、云端连接与更新，仍会读取旧版快照。演示或录屏请用独立 Windows 用户或[隔离渲染样本](../winui3/README.md#复现渲染对照)。常规运行的数据库和日志在 `%LOCALAPPDATA%\LyricsAdapter.WinUI3\`。排障时查看 `diagnostics.log` 和轮转后的 `diagnostics.log.previous`，预览模式跳过日志写入。

- 缺少 `fxc.exe` 或字体时，检查 Windows SDK、uv 及 [prepare.py](../winui3/Fonts/prepare.py)。共享图标和许可在 [assets/player](../assets/player/)。
- 插件宿主启动失败时，查看设置中的运行时下载状态及[插件首次使用](../winui3/README.md#插件首次使用)。构建时的 Node 和首次调用插件下载的 Node 各自独立。
- 安装器可传入 `--check-runtime` 只检查 Windows App Runtime。完整安装、离线安装与测试传参见 [WinUI 构建说明](../winui3/README.md#本地构建)。

### Windows 任务栏歌词宿主

[TaskbarLyrics.cs](../winui3/Playback/TaskbarLyrics.cs) 与 [Win32 宿主](../winui3/windows-taskbar-host/win32/Main.cpp) 通过标准输入输出交换协议 v2 的逐行 JSON。局部进度按组合字符计数，本地封面使用文件 URI。核对 [Build.ps1](../winui3/Build.ps1) 的打包路径、设置中的任务栏开关、歌词偏移和宿主重新启动。`npm run native:build:taskbar-host` 单独构建宿主，`npm run native:test:taskbar-host` 会在交互式桌面连接任务栏。仍需用完整 WinUI 版检查暂停、切歌、悬停控制与退出。

## 验证范围

[本机入口](../scripts/native/checkNative.cjs) 只支持 macOS 和 Windows。[PR Check](../.github/workflows/pr-check.yml) 在两个平台分别执行 `npm run check`。

| 范围 | macOS | Windows |
| --- | --- | --- |
| `npm test` | SwiftPM 构建测试依赖并运行测试 | `winui3/Tests/Migration`，使用 `--preview` |
| `npm run check` | 同一 SwiftPM 测试入口，包含应用目标 | 先编译 `-NoPlugins -NoTaskbar`，再运行迁移套件 |
| 专项 | [真实曲库与回环测试](../swiftui/README.md#验证)、签名和升级 | [M4A、安装与迁移](../winui3/README.md#electron-自动切换)、[渲染对照](../winui3/README.md#复现渲染对照)、插件、任务栏 |

验证界面时用相同曲目与窗口尺寸切换海报墙、列表、专注模式，检查暂停、重启、滚动定位与减少动态效果。[原生验收清单](development/native-workflows.md)列出了分场景步骤。插件工具单独使用 `npm run plugins:check`。代理执行前遵循 [AGENTS.md](../AGENTS.md#verification)。

## 构建与发布边界

本地构建供开发验收。签名、公证、Windows 过渡安装器与发布命令见[双端发布流程](release.md#构建与发布边界)。`npm run release:publish` 会公开发布，仅在明确获准后执行。

### macOS 签名、公证与应用内更新

原有说明已迁至[签名与密钥配置](release.md#macos-签名公证与应用内更新)，另见[首次验收与用户迁移](release.md#首次验收与用户迁移)。

### Mac 首次配置

远端构建请看 [Mac 受限签名机](release.md#mac-首次配置)与 [Windows 配置](release.md#windows-首次配置)。旧版 CDP、主进程调试和浏览器内存基准保留在 [Electron 调试归档](archive/electron/DEBUGGING.md)。
