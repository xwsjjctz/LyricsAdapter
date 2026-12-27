# Electron 调试与 AI Agent 工作流

这套配置把 LyricsAdapter 的三层调试分开，并通过一个专用命令组合起来：

| 层 | 接口 | 用途 |
| --- | --- | --- |
| React / Chromium 渲染进程 | CDP `127.0.0.1:9222` | DOM、Console、Network、性能、截图和自动化 |
| Preload / IPC | CDP + Electron 冒烟测试 | 验证 `window.electron`、Context Bridge 和真实 IPC |
| Electron 主进程 | Node Inspector `127.0.0.1:9229` | 主进程断点、启动流程、协议与 IPC Handler |

CDP 不能代替主进程调试器；9222 和 9229 各自负责不同的运行环境。

## 命令

代理按 [AGENTS.md 的验证规则](../AGENTS.md#verification)决定何时运行测试、类型检查和构建。
命令以 [package.json](../package.json) 为准。

```bash
npm run dev              # 仅浏览器渲染层，不启动 Electron
npm run electron:dev     # 普通 Electron 开发，不开放调试端口
npm run electron:debug   # Electron + CDP 9222 + Main Inspector 9229
npm test -- <path>       # 运行指定 Vitest 用例文件
npm run typecheck        # 应用类型检查，单测与 E2E 分别用 typecheck:test 和 typecheck:e2e
npm run check            # 依赖边界、三项类型检查、单元测试和生产构建
npm run test:e2e -- <spec>      # 构建并运行指定 Electron 测试
npm run test:e2e:run -- <spec>  # 复用与当前代码一致的应用构建
npm run test:memory      # 构建并采集内存报告（默认空闲/FocusMode，可选空窗/空库/播放）
```

Vite 仅监听本机 `127.0.0.1`，端口固定为 3000。该端口被占用时启动会直接失败，避免 Vite 自动切到 3001、Electron 却仍连接 3000 的隐蔽错误。

开发版使用 Electron 应用数据目录下独立的 Chromium 配置 `lyrics-adapter-dev`（Windows 为 `%APPDATA%\lyrics-adapter-dev`），进程锁与安装版分开，安装版可以同时运行；设置、曲库和凭据仍与安装版共享 `~/.la`。Windows 上 safeStorage 的密钥保存在配置目录的 `Local State` 中，开发版启动时会沿用安装版配置（`%APPDATA%\lyrics-adapter`）的密钥，两者都能读取对方保存的凭据。本机从未运行过安装版时开发版使用自己的密钥，它保存的凭据之后安装的正式版无法读取。

## 使用 CDP + MCP + Agent

1. 在项目根目录启动专用调试模式：

   ```bash
   npm run electron:debug
   ```

2. 确认 Electron 渲染目标已暴露：

   ```bash
   curl http://127.0.0.1:9222/json/list
   ```

3. 让 Agent 连接运行中的 Electron：

   - Codex Desktop、CLI 和 IDE 在信任该项目后可读取 `.codex/config.toml`。
   - Claude 和兼容客户端可读取根目录的 `.mcp.json`。
   - 如果客户端不接受项目配置，Codex CLI 也可在本机注册同一个连接：

     ```bash
     codex mcp add lyricsadapter-electron -- npx --no-install playwright-mcp --cdp-endpoint http://127.0.0.1:9222 --output-dir .playwright-mcp
     ```

   - 已安装 `agent-browser` 时也可以直接连接，无需 MCP：

     ```bash
     agent-browser --session lyricsadapter --cdp 9222 snapshot -i
     ```

两份项目配置都启动本地 `playwright-mcp`，并通过 `--cdp-endpoint` 连接 9222。MCP 和 Agent 只属于开发工具链，不会被打进 LyricsAdapter 的安装包。`.playwright-mcp/` 中的截图、快照和日志也是本地生成物，不提交到 Git。

## 调试 Electron 主进程

先运行 `npm run electron:debug`，然后在 VS Code 的“运行和调试”中选择 `Attach Electron Main (9229)`。仓库中的 `.vscode/launch.json` 已配置源码映射和 `dist-electron` 输出路径。

也可以用任意兼容 Node Inspector 的调试器连接 `127.0.0.1:9229`。若需要捕获最早期启动代码，可临时把脚本中的 `ELECTRON_INSPECT` 改为 `ELECTRON_INSPECT_BRK`；不要把暂停启动的配置用于日常开发或 CI。

清理子进程会主动过滤继承的 `--inspect*` 参数，因此不会与 Electron 主进程争抢 9229。

## Electron 冒烟测试覆盖范围

`npm run test:e2e` 会：

- 构建 renderer、main、preload 和 cleanup；
- 启动项目安装的真实 Electron；
- 通过 `app://localhost/index.html` 加载构建后的静态资源；
- 验证 React 根节点、`window.electron`、窗口控制、设置读取和应用版本 IPC；
- 确认加载的是 `dist/`，而不是浏览器模式下的 Vite 页面；
- 将 `HOME`、`USERPROFILE`、Electron `userData` 和 XDG 目录全部隔离到临时目录。

测试不会读取或写入开发者真实的 `~/.la`、音乐库或设置。它是快速集成冒烟测试，不等同于最终 ASAR/签名安装包测试。

## Windows / macOS 内存基准

按场景独立启动 Electron，复用相同的采样和报告格式。比较前后版本时，固定机器、显示缩放、曲库规模、歌词渲染器和等待时间；每轮保留报告再启动下一轮（Playwright 会清理输出目录）。

```bash
# 空窗、播放器空库、播放、播放（预填逐字歌词缓存）
npx cross-env MEMORY_BENCHMARK_SCENARIO=shell npm run test:memory
npx cross-env MEMORY_BENCHMARK_SCENARIO=empty npm run test:memory:run
npx cross-env MEMORY_BENCHMARK_SCENARIO=playback npm run test:memory:run
npx cross-env MEMORY_BENCHMARK_SCENARIO=playback MEMORY_BENCHMARK_WARM_CACHE=1 npm run test:memory:run
```

- `shell` 是独立的无边框 Electron 空窗口，不加载应用或音频。它是框架开销的参考，不是播放器的内存下限。`empty` 加载完整应用，但曲库为空。两者只记录空闲阶段。
- `playback` 默认使用海报墙、AMLL 歌词和 40 行逐字歌词。当前曲目播放本地静音 WAV，其他条目只提供索引、封面及行歌词，不触发文件扫描。`MEMORY_BENCHMARK_LIBRARY_TRACKS` 默认 1000，最多 10000。这不是云端播放或批量导入基准。
- `MEMORY_BENCHMARK_WARM_CACHE=1` 在播放场景额外启动一次不计入采样的进程，在隔离的 IndexedDB 中预填最多 1000 条元数据（每条 40 行逐字歌词），退出后用同一临时目录重新启动。用相同的预填参数对比新旧版本；不要把冷、热两次启动的差额直接视为优化收益。
- 播放场景依次采样暂停、播放、滚到海报墙中部、最小化、恢复及进出专注模式。检查媒体时钟持续前进，专注模式的增量相对恢复后的播放状态（`analysis.baselinePhase`）计算。关注整组进程的绝对值，而不仅是 JS 堆。测稳态时可设置 `MEMORY_BENCHMARK_SETTLE_MS=6000`，让延迟预热先完成。

默认场景 `focus` 保留原来的单曲暂停基准。对比歌词渲染器时，分别启动两个全新的进程执行：

```bash
npx cross-env MEMORY_BENCHMARK_LYRICS_RENDERER=legacy npm run test:memory
npx cross-env MEMORY_BENCHMARK_LYRICS_RENDERER=amll npm run test:memory
```

未指定 `MEMORY_BENCHMARK_LYRICS_RENDERER` 时，`focus` 默认测试 `legacy`，`playback` 默认测试 `amll`；其他值会直接报错，避免拼写错误后测错渲染器。两种模式都从隔离设置和全新 Electron 进程启动，不能在同一进程中先加载 AMLL 再把结果当作 Legacy 冷启动基线。

AMLL 默认启用非活动歌词内存优化，无单独设置开关。它减少稳定非活动行的逐字合成层，保留当前行、即将演唱的行和运动收尾；旧版实验开关的存储值不再影响渲染。

内存基准使用隔离设置。测试较长的逐字歌词时，可设置相同的歌词行数：

```bash
npx cross-env MEMORY_BENCHMARK_LYRICS_RENDERER=amll MEMORY_BENCHMARK_LYRIC_LINES=100 npm run test:memory
```

`MEMORY_BENCHMARK_LYRIC_LINES` 在 `focus` 场景默认 3，在 `playback` 场景默认 40，最多 300。报告记录歌词长度与默认内存优化状态，AMLL 报告文件名带 `optimized`。默认 `focus` 基准覆盖暂停/进出页面场景；默认启用、旧设置兼容、连续播放、跳播、切歌与滚动由 `electron.focus-memory.spec.ts` 验证。不能仅凭暂停场景的层数推断正常播放的内存收益。

测试使用 1200×800 Electron 窗口和隔离数据目录。`focus` 和 `playback` 默认重复三轮进入、退出 FocusMode。每个阶段默认等待 2 秒并取三次采样的中位数。终端会打印阶段汇总，完整 JSON 写入 `test-results/electron/<测试目录>/memory/`，专注模式报告的文件名包含 `legacy` 或 `amll`。报告包括：

- Electron 的 Browser、Tab、GPU、Utility 等逐进程工作集；
- Windows 可用的逐进程 `privateBytes`，以及单独采集的 TaskbarHost 私有提交量、私有工作集和包含辅助进程的总提交量；
- 主进程私有内存、Renderer JS Heap、DOM/图片/Canvas 数量；
- FocusMode 相对空闲基线的增量，以及退出后的保留量；
- 最后一轮退出后额外等待 30 秒的回收阶段，避免把图形缓存延迟释放当作泄漏；
- OS、架构、Electron/Chromium/Node 版本、CPU 和总物理内存。

这是趋势基准，不设置固定 MB 通过线。Windows 优先观察 `privateBytes`，其他平台观察工作集；由于 macOS 内存压缩和平台进程统计口径不同，不应把任务管理器与活动监视器的总数直接作为回归结论。判断泄漏时重点查看多轮 `post-focus-*` 是否持续阶梯式增长。

Electron 的进程总量不包含通过 stdio 启动的独立 TaskbarHost。报告 schema 2
另外输出 `taskbarPrivateMb`、`taskbarPrivateWorkingSetMb` 和
`totalWithTaskbarPrivateMb`；辅助进程按当前测试主进程 PID 筛选，不计入其他安装版。
Windows CIM 查询被权限限制时，报告明确标为 `unavailable`，汇总为 `null`，不会伪装成零占用。
私有工作集是驻留物理内存，不能和私有提交量直接相加。
`MEMORY_BENCHMARK_RECOVERY_MS` 可调整末尾回收等待（默认 30000，最大 60000）。

Windows 默认构建独立 Win32 宿主，静态链接 MSVC 运行库，不携带 .NET Desktop Runtime。
对比时用同一个显示器、DPI 和播放状态；分别记录 `ready`、首次 `attached` 与稳定后的私有内存。

可以通过环境变量增加稳定时间或轮数，例如：

```bash
npx cross-env MEMORY_BENCHMARK_CYCLES=8 MEMORY_BENCHMARK_SETTLE_MS=5000 npm run test:memory
```

构建产物没有变化时可执行 `npm run test:memory:run` 跳过重新构建。

## Windows 包体与图标字体

```bash
npm run electron:build:win -- --publish never
npm run size:win                       # 默认读取 release/ 下的 x64 安装包和 win-unpacked
npm run size:win -- release/before release/after  # 也可传入多个完整打包输出目录
```

对比时使用相同的锁定 Electron 版本、架构和任务栏宿主。安装包大小和解包文件总大小是两种口径，
不能把 `win-unpacked` 下的文件大小直接当作下载量。开启差分更新时，当前 electron-builder
会把应用归档固定为非固实、`normal` 压缩。可用下面的命令复用同一目录，仅对比安装器：

```bash
npx --no-install electron-builder --win --x64 --publish never --prepackaged=release/win-unpacked -c.compression=maximum -c.directories.output=release/maximum
```

- Vite 已内联的 JS 库放在 `devDependencies`，许可证由 Vite 输出到 `dist/licenses` 和 `dist-electron/licenses`。新增外部依赖时检查所有 Electron 入口和动态加载，原生模块仍须通过 `dependencies` 或 `optionalDependencies` 随包分发。
- 正常构建直接使用仓库中的 [Rounded 字体子集](../assets/material-symbols-rounded.woff2)，无需 Python。新增图标或升级 `material-symbols` 后，安装 [uv](https://docs.astral.sh/uv/) 并在 `npm ci` 后运行 `npm run assets:icons`，将字体一同提交。脚本扫描 `src` 的字符串和 JSX 文本；运行时拼接的名称须加入 [EXTRA_ICONS](../scripts/subsetMaterialSymbols.py)。`npm run assets:icons -- --check` 只校验，不改文件。
### Windows 任务栏歌词宿主

[Win32 宿主](../native/windows-taskbar-host/win32/) 使用系统 Direct2D、DirectWrite、WIC、WinHTTP 和 ICU（`icu.dll`，Windows 10 1903 起），沿用 [stdio v2 协议](../electron/native/windowsTaskbarHost.ts)。安装 Visual Studio 2022 或更新版本的“使用 C++ 的桌面开发”、MSVC x64/x86 工具和近期 Windows SDK；交叉编译 ARM64 还需对应的 MSVC ARM64 工具。无需单独启动开发者命令行。

```bash
npm run native:build:taskbar-host -- --arch=x64
npm run native:test:taskbar-host -- --verify-protocol
npm run native:test:taskbar-host -- --manual-position=0.25
npm run test:e2e -- windows-taskbar-lyrics.visual.spec.ts
```

`attached` 验证的是 HWND 挂载而非桌面合成。像素测试需要主屏上的水平任务栏可见且有足够空位；退出全屏、关闭自动隐藏后再测。打包版可设置 `LYRICS_ADAPTER_E2E_EXECUTABLE_PATH` 为 `win-unpacked/LyricsAdapter.exe` 的绝对路径。另需检查拖动与恢复自动、不同 DPI、多显示器、Explorer 重启、锁屏恢复以及离线封面。

需要对照或回退时，安装 .NET 8 SDK，在整个构建命令前设置 `LYRICS_ADAPTER_TASKBAR_HOST=wpf`，例如 `npx cross-env LYRICS_ADAPTER_TASKBAR_HOST=wpf npm run electron:build:win -- --publish never`。取消变量后重新构建即可切回 Win32。两种实现使用同一个发布路径，每个包只含选定的一个 EXE。

## macOS 签名、公证与应用内更新

正式包使用 Developer ID 签名，并向 Apple 提交公证。打包命令不会创建 GitHub Release。
现有未签名下载包不会因为代码改动而自动获得更新能力。分发继续使用 GitHub Releases，当前目标为 Apple Silicon。

### 本机钥匙串打包

确认登录钥匙串中有带私钥的 **Developer ID Application** 证书。首次使用时，在终端运行
`xcrun notarytool store-credentials LyricsAdapter`，按提示保存凭证。使用 Apple ID 时，
在 `Path to App Store Connect API private key` 提示处直接回车，按提示输入开发者账号、
[Team ID](https://developer.apple.com/help/glossary/team-id/) 和
[App 专用密码](https://support.apple.com/zh-cn/102654)。已有其他名称的配置时，
可直接运行 `APPLE_KEYCHAIN_PROFILE=配置名 npm run release:mac`。

运行 `node scripts/checkMacRelease.cjs` 检查签名身份和公证配置。预检只检查公证历史能否访问，不输出历史内容。
`APPLE_KEYCHAIN_PROFILE` 默认为 `LyricsAdapter`，如需自定义钥匙串可设置 `APPLE_KEYCHAIN`。
`SPARKLE_KEYCHAIN_ACCOUNT` 默认为 `com.lyricsadapter.app.sparkle.xwsjjctz`。
本机使用 Sparkle 的 `sign_update` 直接签名，私钥留在钥匙串。仓库中
[`macReleaseManifest.cjs`](../scripts/macReleaseManifest.cjs) 固定了正式签名包使用的公钥。
公钥不匹配时请检查钥匙串账户，避免重新生成密钥导致现有客户端无法升级。

### 构建与发布边界

[Release 工作流](../.github/workflows/release.yml) 只接受手动触发。GitHub 不需要 Apple 证书、公证密码、Sparkle 私钥或个人电脑上的运行器。
单独演练 Windows 升级时，手动运行 [Verify Windows](../.github/workflows/verify-windows.yml)。它只生成测试产物，不创建草稿、标签或发布版本。
Windows 原生签名仍使用 `WIN_SIGN_PFX` 和 `WIN_SIGN_PASSWORD`。普通 PR 的 macOS 检查独立运行。

1. 在 Apple Silicon Mac 上使用 `.nvmrc` 指定的 Node、Xcode 和已登录 github.com 的 GitHub CLI。同步更新
   `package.json` 和 `package-lock.json`，按需准备 `.github/release-notes/v<版本>.md`，提交改动并保持工作区干净。
2. 运行 `npm run release:mac`。脚本从当前提交导出干净源码，运行 `npm ci`，构建并公证 Electron 恢复版、迁移助手和 SwiftUI。
   结果写入 `release/mac-<完整提交 SHA>/`，已有目录不会被覆盖。此步可在推送前完成，只有 Apple 公证及依赖下载需要联网。
   正式文件包括主程序 ZIP、DMG、ZIP blockmap、两个辅助 ZIP、`latest-mac.yml`、`appcast.xml`。
   `mac-release.json` 用 Sparkle 密钥签署仓库名、版本、通道、提交 SHA、锁文件摘要以及七个文件的名称、大小和 SHA-256。
3. 获得发版授权后，推送同一分支，完成[发布前检查](../AGENTS.md#verification)。运行 `npm run release:stage`。
   该命令验证远端同名分支、文件签名和摘要，创建指定提交的 GitHub Release 草稿并上传八个文件，打印草稿 ID 和后续命令。
   此时不会启动 Actions 或公开版本。不要手动推送 `v*` 标签，也不要在网页直接公开草稿。
4. 确认草稿版本、说明、提交和预发布状态。**下一步成功后会向用户发布两个平台的更新。**
   执行上一步打印的命令，或在 Actions → Release 手动选择同一分支并填写数字草稿 ID。
   命令格式为 `gh workflow run release.yml --ref <分支> -f draft_id=<数字ID>`。
   首次切换前确认所选远端分支已有新版工作流，默认分支也已注册 Release 工作流。
5. Ubuntu 校验草稿、签名、版本和提交，Windows 调用同一验证流程构建 WinUI、Velopack 和 Electron 过渡包，并分别从 0.7.3 和 0.7.4 实测升级。
   Ubuntu 重新下载并验签 macOS 产物，校验 Windows 安装器和更新文件，上传缺失的 Windows 文件。
   全部远端摘要一致后才公开原草稿，由 GitHub 创建版本标签。独立的 `feed` 作业从公开版本下载 `appcast.xml`，核对发布前记录的摘要，再合并到 `sparkle-feed`，保留正式和预发布两条通道。

**中断处理**

- 本机上传中断后，同一提交可重跑 `npm run release:stage`。只补齐签名清单匹配的草稿中缺少的文件。空草稿、上传失败占位文件、未知文件和摘要冲突需人工核对，脚本不会删除或覆盖。
- 分支推进后，不能混用新旧提交。要么从相同提交的远端分支触发，要么为新提交重新构建并核对旧草稿。
- Windows 构建中断可重跑失败的作业。若最后上传中断，选择重跑失败作业以复用原 Windows 产物。若 Release 已公开且仅更新源推送失败，只重跑 `feed` 作业，无须重新发布。
- 本地开发仍可运行 `npm run electron:build:mac:dev`。Electron 单独打包、临时签名包和未签名 DMG 都不能用作正式草稿。

### 首次验收与用户迁移

1. 使用独立测试更新源构建两个递增版本 A、B，保持应用 ID `com.lyricsadapter.app` 和开发者签名身份连续。
   Electron 通过 electron-builder 的 `publish` 配置指定测试源。SwiftUI 另行隔离 Sparkle、迁移助手和恢复版的下载地址，避免触及生产更新源。
2. 浏览器下载 A 的 DMG，安装到“应用程序”。检查正常首次启动、断网启动、菜单栏歌词、元数据读写、插件与登录状态。
3. 向测试源提供 B 的 DMG、ZIP 及对应更新元数据。在 A 内检查更新，确认设置里更新进度的变化、重启安装和 B 的版本号。
4. 确认曲库、播放进度、音量、设置、插件与凭证保留；覆盖断网、下载失败、保存失败与重试。
   手动“重启并安装”会先等待主窗口保存并停止音频；保存失败或超时会取消这次安装请求。
5. 现有未签名用户需手动安装首个签名 DMG，之后才进入应用内升级路径。

0.x 构建继续接收预发布，稳定 1.x 及以后默认只接收正式版，带预发布后缀的构建接收预发布。
**现有 0.x 用户会接收 GitHub 预发布，不能用同一仓库的 Pre-release 标记隔离内部更新测试。**
Electron 过渡更新支持 blockmap 增量下载，失败自动退回全量。Windows 用 `.exe.blockmap`，macOS 用 `.zip.blockmap`。过渡后分别由 Velopack 和 Sparkle 负责更新。正式升级测试必须使用安装包，开发模式或普通 E2E 不等同于签名升级验收。

官方参考：[Developer ID 证书](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)、
[electron-builder 26 公证](https://www.electron.build/v26/docs/notarization/)、
[electron-builder 26 自动更新](https://www.electron.build/v26/docs/features/auto-update/)。

## 常见问题

- **9222 没有目标**：确认运行的是 `npm run electron:debug`，而不是 `electron:dev` 或 `dev`。
- **页面显示 502**：Vite 3000 未启动或被占用；查看启动终端中的第一条错误。
- **Agent 连到普通浏览器**：确认 MCP 使用了 `--cdp-endpoint http://127.0.0.1:9222`，并检查页面 URL 是 `app://localhost/index.html`。
- **只能看界面、不能断主进程**：这是正常边界；用 9229 的 Node Inspector。
- **端口已占用**：结束旧的 Electron/调试进程后重启，不要把调试端口暴露到外部网络。

远程调试端口可以读取和控制应用界面，只应在可信的本机开发环境中开启，任务完成后应退出调试实例。
