# LyricsAdapter for Windows

与 [SwiftUI 客户端](../swiftui/README.md) 同级的 Windows x64 原生客户端。使用 C#、.NET 10、WinUI 3、Win2D 和 Windows MediaPlayer。默认打开曲库并暂停在上次的播放位置。

## 安装与更新

运行本地构建生成的 `LyricsAdapter-win-x64-Setup.exe`，或在原生版发布后从 [GitHub Releases](https://github.com/xwsjjctz/LyricsAdapter/releases) 下载同名安装包。安装完成后从开始菜单打开 **LyricsAdapter**。安装程序面向当前用户，程序位于 `%LOCALAPPDATA%\LyricsAdapter.Desktop`。开始菜单快捷方式放在发布者子目录，能与 Electron 版并存。原有 Windows 原生版的数据目录保持不变。

- 安装器先检测当前用户能否加载 Windows App Runtime 2.7.2 x64 或兼容版本。缺少时自动从[微软](https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads/)下载约 120 MiB，核对大小与 SHA-256 后静默安装，再次检测通过才继续。旧版通过应用内更新升级时，首次启动也会检查并按需补装。离线安装时，请先在目标电脑上安装对应版本的运行时。
- 安装版启动约 20 秒后检查更新，随后每 6 小时检查一次。默认后台下载，在应用正常退出后安装，不会打断播放。可在「设置 → 通用」关闭自动检查或自动下载。
- 在「设置 → 通用 → 软件更新」或「Ctrl+K → 功能 → 检查更新」查看版本、发行说明和下载进度。下载完成后可选择立即重启。下载失败时可重试。
- 当前版本为 `0.*` 或带预发布后缀时接收预发布与正式版，其他版本只接收正式版。更新来自本仓库的 GitHub Releases。客户端定时查询，无需常驻服务或用户令牌。
- 使用旧便携版的用户可退出旧版后运行安装器，后续通过应用内更新升级。

## 本地构建

需安装 .NET 10 SDK、Windows SDK 10.0.26100.0（含 FXC）和 [uv](https://docs.astral.sh/uv/)。字体转换使用仓库已有的 [Material Symbols Rounded](../../assets/material-symbols-rounded.woff2)，由 uv 读取 [脚本](Fonts/prepare.py) 中声明的 Python 依赖，不会安装系统字体。

在仓库根目录执行以下命令。精简构建可直接体验曲库、播放和专注模式。

```powershell
.\native\winui3\Build.ps1 -NoPlugins -NoTaskbar -Run
```

完整构建还需 Visual Studio 2022 或更新版本的 MSVC x64 工具、[仓库指定的 Node.js](../../.nvmrc) 和根目录的 npm 依赖。构建时用本机 Node.js 和 esbuild 打包插件适配脚本。发布包只携带该脚本。

```powershell
npm ci
.\native\winui3\Build.ps1 -Run
.\native\winui3\Build.ps1 -Publish
.\native\winui3\Build.ps1 -Publish -SystemWinUI
npm run winui:pack
```

使用 PowerShell 7 运行 `npm run winui:pack`，在 `native/winui3/.artifacts/publish/installer/` 获取 `LyricsAdapter-win-x64-Setup.exe`。打包时用 Windows 内置 LZMS 压缩 Velopack 安装器和运行时引导 DLL，逐字节验证解压结果。自动更新直接使用 `.nupkg` 和 `releases.win.json`。所有安装版均包含裁剪后的 .NET 10、Win2D、任务栏歌词和插件适配脚本。

| 构建选项 | 输出目录 | 使用条件 |
| --- | --- | --- |
| `-Publish` | `win-x64` | 本地调试目录，自带 WinUI 和所需的 Windows App SDK 组件 |
| `-Publish -SystemWinUI` | `win-x64-system` | 本地调试目录，使用已安装的 Windows App Runtime 2.7.2 x64 或兼容版本 |
| `-Installer` | `win-x64-system`、`installer` | 使用共享运行时的安装版、[Velopack 安装器](https://docs.velopack.io/packaging/operating-systems/windows)及更新包 |

安装器和安装版的 `LyricsAdapter.exe` 均支持 `--check-runtime`，仅检测运行时，不下载或安装。退出码为 0 表示可用。升级 Windows App SDK 时需同步更新 [RuntimeDependency.cs](Setup/RuntimeDependency.cs) 中的版本、微软下载地址、文件大小和 SHA-256。

在仓库根目录运行 `powershell.exe -NoProfile -File native/winui3/Tests/Setup/Verify.ps1` 可验证安装器在运行时已就绪、补装成功及补装失败时的处理。可用 `-Setup <安装器路径>` 指定其他构建，加上 `-Download` 会实际下载并校验微软文件和模拟损坏的副本，不执行安装。

若旧版本还在运行，执行 `npm run winui:pack -- -PublishLabel glass` 可将输出改到 `.artifacts/publish-glass/`，避免覆盖旧文件。调试时使用 `-Configuration Debug` 保留调试支持。要临时查看流光，可运行以下命令。加上 `-Portrait` 可查看窄屏布局。

```powershell
.\native\winui3\Build.ps1 -Run -Preview -Focus -Flow
.\native\winui3\Build.ps1 -Run -Preview -Switcher
```

### 发布到 GitHub

[Installer.ps1](Installer.ps1) 将与 SDK 同版本的 vpk 放入本地 `.artifacts`，只打包 MSBuild 当次发布清单列出的文件。版本来自仓库根目录的 `package.json`。本地可传入 `-PreviousPackage <前一版本的完整 nupkg>` 和 `-ReleaseNotes <说明.md>`。构建命令仅生成文件，不会创建 Release。

[本地打包脚本](../../scripts/buildWindowsRelease.ps1) 先调用 [Release.ps1](Release.ps1) 生成原生安装器、`releases.win.json`、完整包和可用的差分包，再打包 Windows x64 Electron 过渡版。首个原生版本提供完整包。后续版本优先下载符合通道条件并带 GitHub SHA-256 摘要的旧完整包作为差分基准，客户端无法使用差分时退回完整包。

在 Mac 运行 `npm run release:build` 会触发 [Verify Windows](../../.github/workflows/verify-windows.yml)，完成后由 Mac 自动下载和校验同一提交的两份 Windows 产物。也可以手动触发。

[Verify Windows](../../.github/workflows/verify-windows.yml) 会运行 WinUI 原生迁移测试，构建并解包核对过渡安装器、原生安装包与更新元数据。产物保存在 Actions 中，不会创建草稿、标签或公开版本。CI 不再运行 Electron 单元测试，也不安装历史版本做端到端升级演练。

如需改为 Windows 本机打包，按[双端发布流程](../../docs/DEBUGGING.md#构建与发布边界)运行 `npm run release:win` 独立打包，将输出的 `.tar.gz` 文件和 SHA-256 交给同一提交的 Mac 校验并统一发布。已配置 SSH 联动时也可在 Windows 执行 `npm run release:build` 演练。取得发布授权后只在汇总机上运行 `npm run release:publish`。0.x Electron 用户会收到公开的预发布版本，不能用 Pre-release 做内部演练。启用智能应用控制的 Windows 可能拒绝执行未签名的程序，文件摘要校验不能代替代码签名。

### Electron 自动切换

过渡期保留 Electron 的 `latest.yml`、NSIS 安装器和 blockmap，供跳过多个版本的用户更新。打包脚本通过 `LYRICSADAPTER_TRANSITION=1` 将同版本原生安装器和文件摘要写入 NSIS 包。普通开发构建不执行切换。对外发布时版本号须高于已有版本。摘要用于损坏检测，当前构建未签名。

1. 旧版按原有更新流程安装 NSIS 过渡版。下次启动先校验原生安装器，备份 `~/.la`、索引和封面。原生安装较新时继续打开 Electron。同版本预览包与发布文件不一致时尝试重新安装。安装后逐文件核对，再用匿名管道把账户和插件交给原生迁移进程。窗口显示当前阶段，安装和导入分别限时 5 分钟和 10 分钟。
2. 在 `%LOCALAPPDATA%\LyricsAdapter.Backups\transition-<id>` 的暂存副本中合并。保留本地路径、已有原生歌单与标签、四个播放槽、兼容偏好、快捷键、歌单覆盖、插件及凭据。已有原生账户和同名插件优先，冲突账户的私有列表不会挂到其他账户。未映射字段和缓存保留在备份中。启用迁入的插件需要明确确认。
3. 回读校验通过后替换原生数据目录，原目录保留在同一备份下的 `WinUI`。切换中断会在下次打开时检查恢复记录。成功后由 `electron-v1.json` 防止重复导入。旧入口等待原生窗口完成首次绘制后退出。再次打开旧入口会唤回已运行的原生窗口，后续更新交给 Velopack。
4. 迁移或启动失败时回到 Electron。也可给原 Electron 程序加 `--electron` 手动回退。两端独立保存，之后的编辑不会双向同步。恢复旧原生库前退出两个程序，另存当前数据，再将备份中的 `WinUI` 放回 `%LOCALAPPDATA%\LyricsAdapter.WinUI3`。

切换要求 Windows 10 版本 2004（内部版本 19041）或更高，旧系统继续使用 Electron。发布前 [VerifyTransition.ps1](VerifyTransition.ps1) 核对过渡包内的安装器与原生安装器，以及迁移清单与完整更新包内的每个应用文件。任务栏歌词在没有历史开关记录时默认开启，组件异常退出会自动重试。

在 Windows 上用 `dotnet run --project native/winui3/Tests/Migration -- --preview` 验证隔离迁移、冲突恢复及歌词时序。安装 FFmpeg 后，用 `dotnet run --project native/winui3/Tests/M4A -- --preview` 生成临时样本，验证系统播放、跳转、歌词、标签存储和本机回环分段读取。

右键 M4A 曲目打开“音频信息”，可以查看编码、音质、采样率、位深、声道和文件内已有的 Apple 曲目、艺人、专辑 ID 与 ISRC。ALAC 采样率高于 48 kHz 时标记为高解析度无损。支持内嵌 TTML、增强 LRC、QRC 和 YRC。M4A 标签只读。

WebDAV、Google Drive 和在线插件播放时会检查文件头。支持分段读取时可跳过音频正文，读取文件尾部的元数据。远程元数据块上限为 8 MiB。若服务器忽略首次分段请求，播放器会先写入临时文件再播放，上限为 512 MiB，关闭音源时释放。受保护的 Apple Music 订阅缓存不在支持范围内。

本地发布使用未签名 Windows 包。仅限独立的 GitHub 托管验证任务可同时配置 `WIN_SIGN_PFX`（Base64 编码的 PFX）和 `WIN_SIGN_PASSWORD`，由临时 Windows 构建机导入证书并使用 [Velopack 的 Windows 签名选项](https://docs.velopack.io/packaging/signing)。只设置其中一项会中止打包。两项均为空时生成未签名的原生安装器和更新包，Windows 可能显示未知发布者。

## 操作

| 入口 | 作用 |
| --- | --- |
| 右上角箭头、封面或 Ctrl+Enter | 进入或退出专注模式 |
| Ctrl+Shift+O 或「命令面板 → 功能 → 切换横竖屏」 | 在横屏 1200 × 800 和竖屏 385 × 800 之间切换。右击右上角箭头也可直接选择尺寸。窗口会适应当前显示器的可用区域 |
| Ctrl+K 或右击空白处 | 打开命令面板。音乐库可切换来源，搜索歌曲、歌手、专辑或歌单 |
| 按住 Ctrl 并按反引号 | 按最近访问顺序切换歌单。继续按反引号或 Tab 前进，加 Shift 反向，也可按方向键选择。松开 Ctrl 或按回车确认，Esc 取消 |
| 在线搜索结果 | 点击歌曲播放，点击加号只添加到在线播放记录，右击可下载。仅搜索或下载不会新增记录，记录为空时入口隐藏 |
| 悬停在播放栏扬声器上 | 展开音量胶囊。上下拖动调节音量，点击扬声器切换静音 |
| Tab 或 Shift+Tab（面板内） | 在音乐库和功能之间切换。上下键选择，回车执行或打开子菜单，空搜索框按退格键返回 |
| Ctrl+, | 打开设置。点击通用、插件、云端、实验性或快捷键跳转，也可连续滚动浏览 |
| Esc | 取消快捷键录入、返回上级、清空搜索或关闭面板 |
| Ctrl+I 或 Ctrl+Shift+I | 导入文件或文件夹，也可以拖放 MP3、FLAC 和 M4A。M4A（AAC / ALAC）使用 Windows 系统解码器播放，标签只读 |
| Ctrl+L、Ctrl+F、Ctrl+O | 切换列表和海报墙、筛选、定位当前歌曲 |
| 空格、M、左右方向键 | 播放或暂停、静音、前后跳转 5 秒 |
| Ctrl+左右方向键 | 上一首或下一首 |
| 滚动或点按歌词 | 临时浏览，或跳到对应时间 |

窗口会记住正常尺寸和最大化状态，恢复时限制在当前显示器工作区内。逐字高亮跟随系统合成帧，实际帧率取决于显示器刷新率和渲染负载。逐行及增强 LRC 的 `offset` 只应用一次，正数提前，负数延迟。无时间戳纯文本只能估算进度。

标题栏参照 [Electron Windows 分支](../../src/components/TitleBar.tsx)，系统保留最小化、最大化和关闭。应用仅提供紧挨系统按钮的 46 × 32 专注按钮。画布和 XAML 控件使用同源 Material Symbols 字形。

[命令面板](CommandPalette.cs) 的功能页提供主题、布局、导入和各个设置分区的直达入口。[设置](SettingsSheet.cs) 中的保存路径用于下载音频副本，留空时每次选择文件夹。切换设置分区时保留未保存的云端输入，关闭设置后丢弃。任务栏歌词、逐字和偏移量在「实验性」的 Windows 选项中。

## 用户数据

- 独立安装首次运行通过 [ElectronImport](Core/ElectronImport.cs) 只读导入 `%USERPROFILE%\.la\state.sqlite3` 中的本地歌曲引用、播放进度、播放模式、主题和专注模式偏好。只在路径、文件大小和修改时间吻合时复用本地歌曲的索引、封面和缓存歌词。已有 Windows 会话不会被重复导入覆盖。
- 后续启动读取 `%LOCALAPPDATA%\LyricsAdapter.WinUI3\library.sqlite`。两个客户端的播放状态独立。修改标签会导出副本，移出曲库不删除音频。
- `--preview` 从 Electron 重新读取快照，初始静音，不保存曲库和设置，也不加载个人插件、连接云端或检查应用更新。`--flow` 与 `--wall` 可在预览中覆盖背景和布局。`--focus` 和 `--portrait` 控制初始视图和窗口尺寸。
- Windows 端使用当前用户的 DPAPI 保存配置和凭据。未经 Electron 过渡版迁移的账户需要重新授权，音乐插件需在设置中审阅、确认安装。独立进程和 Node 权限限制无法保证任意第三方代码的安全，只安装可信插件。

### 插件首次使用

123 网盘（WebDAV）与 Google Drive 可分别同步，两者可以同时显示。本地歌单、云端曲库和插件歌单可独立筛选、切换和管理显示状态。重启后恢复云端曲目、在线历史和歌单播放队列，按当前账户重新建立连接，不持久化临时播放链接。

已启用、已登录并支持歌单的音乐插件在启动和账号变化时请求歌单目录。打开歌单后按每页 30 首拉取并去重。首次实际调用会触发下述 Node.js 下载。普通切换与刷新不影响播放队列。退出或更换账号会清理对应来源的播放记录，若正在播放该账号的歌曲则回到暂停的本地曲库。

本地音乐播放、浏览设置和列出 Electron 插件不会下载 Node.js。在命令面板中输入关键词只搜索本地索引，启用音乐插件后可选择「在线搜索」将当前关键词发送给列出的音源。首次查看插件清单、请求官方目录或调用已安装的插件时，客户端从 nodejs.org 下载固定版本的 Windows x64 压缩包（约 36 MiB）。[运行时管理器](Core/Plugins/PluginRuntime.cs) 校验压缩包的 SHA-256，只提取 `node.exe` 和 `LICENSE` 到 `%LOCALAPPDATA%\LyricsAdapter.WinUI3\Runtimes\node-v24.19.0-win-x64`，约占 89 MiB。它不安装 npm，也不修改 `PATH`。

每次启动插件进程前都会再次校验可执行文件。缓存有效时可离线启动，本身依赖网络的插件功能仍需联网。关闭面板可取消当前下载。下载或校验失败时，重新执行原操作即可重试。升级运行时版本时，需同步核对官方压缩包和可执行文件的长度及 SHA-256。

## 当前渲染路径

- [合成层](Rendering/Composition/RetainedScene.cs)把 Win2D 绘制的曲库、封面、歌词、控制条和浮层分别交给 Windows 合成。进度、标题滚动、列表播放标记、封面缩放、加载图标旋转和竖屏按钮回弹由系统执行。媒体会话提供实际位置，[播放时钟](Playback/PlaybackClock.cs)每半秒检查一次进度动画，偏差达到 80 毫秒时校准。暂停、缓冲、跳播、拖动和速率变化会直接更新动画。
- [帧调度](Rendering/Composition/RenderScheduler.cs)只在有绘制工作时订阅合成帧。稳定播放时，时间文字按秒更新，逐行歌词按时间戳切换，逐字歌词只在扫光、上浮或重音动画尚未结束时连续更新对应行。停顿时会直接等待下一个动效时刻。流光背景单独以约 30 Hz 绘制。最小化时释放合成层，恢复时按播放位置重建。启动、窗口尺寸变化和视图过渡仍用整窗画布，合成失败也可回退到此路径。
- [FocusBackdrop](Rendering/FocusBackdrop.cs) 的经典背景等比裁切封面、延伸边缘并按窗口缩放模糊半径。动态背景从 32 × 32 调色色图生成 [曲面](Rendering/ArtworkMesh.cs)，由 [Direct2D 像素着色器](Shaders/Fluid.hlsl) 驱动。换歌时，合成器用 1 秒淡入新背景。快速切换会保留正在显示的混合画面。
- [歌词解析器](Core/Lyrics.cs) 结合 Lyricify.Lyrics.Helper 与本地时间轴，支持 LRC、增强 LRC、TTML、QRC、YRC。[LyricStage](Rendering/LyricStage.cs) 先用 DirectWrite 整行排版。[字形绘制](Rendering/LyricGlyphs.cs) 保留连字、组合字符、从右向左的文字和软换行。[扫光](Rendering/WordSweep.cs) 按原始词时间推进，[上浮与重音](Rendering/WordMotion.cs) 独立计时。短字的上浮可以重叠，长音的放大与辉光依次展开。减少动画时只保留扫光。译文复用独立纹理。
- [逐行跟随](Rendering/LyricTimeline.cs) 将主唱、和声组成一组，利用句间空隙让下一组提前入场。点击跳播、逐字高亮和任务栏仍使用原始时间。播放纯逐行歌词时按句唤醒，不推算字时间。[行图层](Rendering/Composition/LyricRow.cs) 根据相邻句间隔调整[弹簧](Rendering/LyricMotion.cs)，从上往下依次移动。只有视口附近的行保留合成图层。长间奏的[呼吸点](Rendering/Composition/LyricInterlude.cs)由合成器独立播放。
- 动画参照 Electron 锁定的 [AMLL 0.5.2 逐字效果](https://github.com/amll-dev/applemusic-like-lyrics/blob/fd7ec2d597daa2a66a37ca5f3214d6757ec17cfa/packages/core/src/lyric-player/dom/lyric-line.ts#L510-L645) 和[行布局](https://github.com/amll-dev/applemusic-like-lyrics/blob/fd7ec2d597daa2a66a37ca5f3214d6757ec17cfa/packages/core/src/lyric-player/base/layout.ts#L127-L183)。Windows 在 Win2D 和 Windows Composition 中实现这些效果，无需加载网页。
- [Materials](Rendering/Materials.cs) 从应用的离屏画面生成中心与边缘两层模糊。播放栏、音量胶囊、搜索与设置使用常规玻璃，专注控制条和切换器使用清透玻璃。[玻璃着色器](Shaders/Glass.hlsl) 按实时圆角和 DPI 计算边缘折射、色散和高光。指针移动复用[边缘蒙版](Rendering/Composition/GlassLight.cs)，仅改变径向高光位置。设置导航的选中区单独折射，滑动时跟随当前分区。系统关闭透明效果或启用高对比度时使用实色。
- [插件适配层](Plugins/guest.mjs) 复用 Electron 的协议、运行时与官方目录校验。[任务栏歌词](Playback/TaskbarLyrics.cs) 复用仓库既有的 Win32 宿主。

### 复现渲染对照

在有交互桌面的 Windows x64 环境准备好精简构建工具和 PATH 中的 `ffmpeg.exe`，从仓库根目录运行[测量脚本](Tests/Rendering/Measure.ps1)。它单独构建 `RenderBenchmark=true` 的 Release 预览，使用 80 首模拟曲目、合成歌词和两分钟的静音 M4A。常规发布包不含测试曲库。

```powershell
.\native\winui3\Tests\Rendering\Measure.ps1 -Compare -Gpu
.\native\winui3\Tests\Rendering\Measure.ps1 -Scenes Wall,Marquee,Cadence,Duet,Accents,Portrait,Paused,IdleFocus,Exercise
```

对照组和合成组使用同一个程序。`-Compare` 先运行 `--legacy-render` 整窗路径，再运行合成路径。每个场景等窗口、歌词和播放时钟就绪后再运行 15 秒，暂停场景无需等时钟启动。稳定段取就绪后第 3 到 14 秒之间结束的采样窗口。采样时保持窗口可见，避免移动鼠标、调整大小或改变其他桌面负载。`Cadence` 覆盖短句、长停顿与有无译文交替。`Duet` 覆盖主唱与和声重叠。`Accents` 覆盖短字、分音节长词、句尾重音、软换行和长间奏，检查间奏期间逐字绘制是否停止。`Exercise` 单独检查暂停、拖动、跟随中跳播、连续切歌、浮层、横竖屏切换、按钮回弹、最小化恢复，以及列表与封面墙的悬停重绘。系统动画开启时，它还会用合成器实际返回的位置校验歌词弹簧和中断跳播。

结果保存在 `native/winui3/.artifacts/render-check/`。汇总表 `summary.csv` 中的 `CpuMsPerSec` 为进程每秒消耗的 CPU 毫秒数，`canvas`、`library`、`flow`、`sweeps` 分别为每秒整窗、曲库、流光和逐字行绘制次数。单场 CSV 的 `work_p95`、`gap_p95` 等为每个采样窗口内绘制回调耗时和间隔的毫秒分位数。合成器可独立运行，回调次数不能代表实际显示帧率。`-Gpu` 依赖 Windows 的 GPU Engine 性能计数器，分别对播放器和桌面窗口管理器的各引擎百分比求和并取平均。多个引擎可能并行工作，桌面合成也会受其他应用影响，请勿据此推算整机 GPU 占用或耗电量。

完成测量后，可在仓库根目录固定到 2.4 秒检查长音中间帧。去掉 `--paused --at-ms=2400` 可连续预览，附加 `--portrait` 切换至竖屏。

```powershell
.\native\winui3\.artifacts\render-check\LyricsAdapter.exe --preview --focus --accents --paused --at-ms=2400
```

常规预览也可附加 `--render-stats`，输出 `%TEMP%\LyricsAdapter-render-<进程号>-<启动时间>.csv`。常规 `--preview` 仍按上文读取 Electron 快照，需要隔离数据时请用测量脚本。

## 初期选型记录

下方保留实现前评估的候选库、视觉参数和验收思路。已接入的依赖以 [WinUI 项目](LyricsAdapter.WinUI.csproj) 和 [Core 项目](Core/LyricsAdapter.Core.csproj) 为准。

| 模块 | 首选 | 取舍 |
| --- | --- | --- |
| 主窗口、设置、键盘与辅助功能 | [WinUI 3](https://learn.microsoft.com/en-us/windows/apps/winui)、[CommunityToolkit.Mvvm](https://learn.microsoft.com/en-us/dotnet/communitytoolkit/mvvm/) | 以 Windows 11 x64 为首轮目标。WPF 也能用下述解析和背景库，但本方案优先复用 WinUI 的合成、输入和 Win2D 集成。C++/WinRT 留给需要底层互操作的模块。 |
| 曲库 | [ItemsRepeater](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/items-repeater) + 自定义虚拟布局、[Microsoft.Data.Sqlite](https://learn.microsoft.com/en-us/dotnet/standard/data/sqlite/) | 海报位置和缩略图缓存供界面、玻璃取景共用。浏览和播放槽位独立，重启暂停。按[存储说明](../../docs/architecture/persistence-current-state.md)只读导入旧状态，使用独立数据库，凭据重新授权。 |
| 播放、系统媒体键 | Windows.Media.Playback.MediaPlayer + MediaSource | 优先用[自动 SMTC 集成](https://learn.microsoft.com/en-us/windows/apps/develop/media-playback/system-media-transport-controls)，避免重复会话。先验证本地 MP3/FLAC，再验证 WebDAV 和在线源的请求头、Range、跳播及换址续播。用 [IRandomAccessStream](https://learn.microsoft.com/en-us/uwp/api/windows.media.core.mediasource.createfromstream) 适配需自行管理请求的源。 |
| 标签 | [ATL](https://github.com/Zeugma440/atldotnet) 先做只读评估 | 对照[现有逐字标签处理](../../electron/services/metadata/wordLyricsTagService.ts)，验证 MP3 TXXX、FLAC 自定义 QRC/YRC、封面和未知字段。验证前保留原有写入路径。 |
| 插件、任务栏 | 按需启动独立 Node 进程，复用 [PluginGuest](../../electron/plugin-host/pluginGuest.ts)；保留 [Win32 任务栏宿主](../windows-taskbar-host/win32/Main.cpp) | 适配插件传输、取消和凭据回写。普通本地播放不依赖 Node。按[现有协议](../../electron/native/windowsTaskbarHost.ts)推送任务栏状态并接收控制指令。 |
| 部署 | [.NET 10 LTS](https://dotnet.microsoft.com/en-us/platform/support/policy)、[Windows App SDK 部署](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/deploy-overview) 和 [Velopack](https://docs.velopack.io/integrating/overview) | x64 安装版自带 .NET，复用系统 Windows App Runtime，缺少时由安装器补装。 |

## 歌词与流光

[AMLL](https://amll.dev/guides/overview/intro.html) 提供 Web 组件。Windows 版以本项目的显示行为为对照，主界面不嵌入浏览器。下面三个项目分别处理不同问题。

1. **解析**。优先接入 [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper)（Apache-2.0）的本地解析器，包括 [QRC、YRC、LRC 和 TTML](https://github.com/WXRIW/Lyricify-Lyrics-Helper/tree/f4d2fd713c9923d746bdc3644138e5ac90816ab8/Lyricify.Lyrics.Helper/Parsers)。只使用解析能力。保留显式行区间、每个音节的起止、空格、译文、对唱和背景声部，内部统一用整数毫秒。按[现有解析器](../../src/shared/lrcParser.ts)处理包裹在 XML 中的 QRC 和错误标注的逐字数据，无法得到有效逐字时间时回退到同步 LRC。纯文本估时仅供专注页。
2. **歌词动画**。参考 BetterLyrics（GPL-3.0）的 [LyricsAnimator](https://github.com/jayfunc/BetterLyrics/blob/f94f0d8b90f748d40e527047cbefbe37352f6e56/src/BetterLyrics.DotNet/BetterLyrics.Core/Helpers/Lyrics/LyricsAnimator.cs) 和 [LyricsRenderer](https://github.com/jayfunc/BetterLyrics/tree/f94f0d8b90f748d40e527047cbefbe37352f6e56/src/BetterLyrics.DotNet/BetterLyrics.WinUI3/BetterLyrics.WinUI3/Renderer/LyricsRenderer)。这是完整播放器。建议自有时间轴和绘制层，用 Win2D / DirectWrite 整行排版，按字形簇和换行位置生成渐变高亮遮罩，避免逐字符控件破坏连字。只绘制可见行与缓冲区。播放时钟驱动扫光，弹簧仅控制视觉位置、缩放和上浮。跳播重定位，暂停冻结扫光，译文到达时保留当前行锚点。
3. **动态背景**。优先评估 [Lyricify Backgrounds](https://github.com/WXRIW/Lyricify-Backgrounds)（Apache-2.0）的 Apple Music Inspired · iOS，已有网格形变、旋转、模糊、封面切换和横竖屏。其 [WinUI 宿主](https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosSession.cs) 自己管理 SwapChainPanel。要让控制条折射流光，应评估将 [D3D11 渲染器](https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs) 改为输出同设备离屏纹理。原型先用静态封面打通合成，再接动态背景。

初始值沿用 [Electron 歌词配置](../../src/components/focus-mode/FocusAmlLyrics.tsx)、[横屏锚点](../../src/components/focus-mode/focusModeScale.ts) 与 [SwiftUI 配置](../swiftui/Sources/LyricsAdapter/MelismaFocus.swift)。横屏当前行中心在视口高度 46%，竖屏行顶在 10%。未激活主行缩放到 97%，播放中的未激活和声缩放到 75%，扫光宽度参数为 0.5，手动滚动后 3 秒恢复跟随。歌词提前量只应用一次，点击跳播做逆向换算。

## 液态玻璃

[macOS 版](../swiftui/Sources/LyricsAdapter/PlayerGlass.swift) 使用 AppKit 的 NSGlassEffectView。Windows 首选移植[现有光学参数和滤镜](../../src/components/ui/LiquidGlass.tsx)，复用[镜片图集](../../assets/glass-lens.png)、[生成算法](../../scripts/generateGlassLens.cpp)和[描边、明暗材质](../../src/styles/liquidGlass.css)。下表是现有 Windows 视觉基线，迁移时按 DPI 校准。

| 用途 | 圆角 | 内部模糊 | 边缘模糊 | 折射深度 | 饱和度 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 播放栏、音量浮层 | 22 | 12 | 2 | 12 | 1.40 |
| 专注控制条 | 24 | 3 | 0.75 | 18 | 1.25 |
| 搜索、设置面板 | 8 | 20 | 2 | 7 | 1.40 |
| 歌单切换器 | 8 | 6 | 1 | 7 | 1.25 |

**取景限制**。[Win2D 效果表](https://microsoft.github.io/Win2D/WinUI3/html/N_Microsoft_Graphics_Canvas_Effects.htm) 将 DisplacementMapEffect 和 PixelShaderEffect 标为 NoComposition。[SwapChainPanel 文档](https://learn.microsoft.com/en-us/windows/windows-app-sdk/api/winrt/microsoft.ui.xaml.controls.swapchainpanel?view=windows-app-sdk-2.0) 也说明 CompositionBackdropBrush 无法采样其内容。直接在动态背景控件上叠 Acrylic 会丢失预期的折射。

**建议的合成顺序**

1. 专注页先画流光、封面和歌词到离屏纹理。曲库页由海报布局和封面缓存重绘播放栏下方的局部区域，包含模糊与折射所需的外扩边界。同步滚动偏移、封面动画和遮挡关系，避免逐帧截图。普通 XAML 列表和设置浮层若无法准确重放背景，先降级为磨砂材质。
2. 在 [Win2D 离屏目标](https://microsoft.github.io/Win2D/WinUI3/html/M_Microsoft_Graphics_Canvas_CanvasRenderTarget_CreateFromDirect3D11Surface.htm)上调饱和度，分别模糊内部和边缘。按九宫格展开镜片，保持圆角与两像素保护边。R/G 作为[位移](https://learn.microsoft.com/en-us/windows/win32/direct2d/displacement-map)方向，比例初值为深度的两倍，B 混合清晰边缘。再加色调、高光和阴影。首版用 Win2D 内置效果，性能测量后再考虑合并成 HLSL。
3. 最后叠加可聚焦的 XAML 按钮和滑块，文字与图标不参与折射。进入专注模式时由同一进度控制玻璃边界、圆角、封面移动和背景交接，支持中途反向。高对比度或关闭透明时使用实色，减少动画时保留逐字进度。

### 第三方玻璃实现取舍

| 项目 | 适合参考的部分 | 局限 |
| --- | --- | --- |
| [pratikone/liquid-glass-WinUI](https://github.com/pratikone/liquid-glass-WinUI/blob/57d846163ceae7e893ac5aab39e9daa0128f8ed0/Views/MainPage.xaml.cs) | Win2D 局部采样、模糊和位移示例 | 演示从图片取景，动态内容需自行接入。用本项目镜片替换湍流。 |
| [WinUI.LiquidGlass](https://github.com/Millennium-Science-Technology-R-D-Inst/WinUI.Composition.Hlsl) | 成套原生控件、光学效果与弹簧交互 | 自定义着色器依赖[未公开的 Composition ABI](https://github.com/Millennium-Science-Technology-R-D-Inst/WinUI.Composition.Hlsl/blob/master/docs/design/runtime-safety.md)，只作对照。 |
| [luckyelysia/LiquidGlassWinUI](https://github.com/luckyelysia/LiquidGlassWinUI) | XAML 材质画刷及参数调节 | 项目说明限定 x64 和 Windows App SDK 2.2.0，依赖内部钩子。 |
| [JamesLinYJ/LiquidGlassWinUI3](https://github.com/JamesLinYJ/LiquidGlassWinUI3) | 公开 API 下的桌面背景模糊、高光和阴影 | 项目说明明确没有逐像素折射，适合作为低成本效果参考。 |

## 首轮原型验收

- 用同一封面、同一播放时间对照两端。先以棋盘格和滚动海报检查边缘向内弯折、中央清晰度、明暗主题和连续缩放，再对照专注模式展开与收回。检查 100%、150%、200% DPI 和跨显示器移动。
- 用自写样例检查中英混排、换行、长音、同时开唱、零时长空格、译文迟到和错误逐字数据。逐项比较解析时间、点击跳播、暂停、快速切歌及任务栏显示。单独验证没有重复应用歌词提前量。
- 在集显上分别记录静止、滚动、展开和逐字播放的帧时间、GPU 占用、显存及最小化后的空闲开销。60 Hz 每帧预算约 16.7 ms，120 Hz 约 8.3 ms。记录实测结果后再决定是否需要自定义着色器。
