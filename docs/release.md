# 双端构建与发布

日常构建请用[本地调试命令](DEBUGGING.md)。本页用于维护者准备更新包。**`npm run release:publish` 验证通过后会公开双端版本。** 发布需明确授权，切勿手动推送 `v*` 标签。

## 发版准备

1. 核对 [localRelease.cjs](../scripts/release/localRelease.cjs) 的入口、当前分支和提交，核实迁移、恢复与更新路径。
2. 同步 [package.json](../package.json)、[package-lock.json](../package-lock.json) 版本，准备 `.github/release-notes/v<版本>.md`。通过 PR 合入 `master`，按待发提交构建。核对 [PR 检查](../.github/workflows/pr-check.yml)，在发布工作流前运行 `npm run check`。版本以 `0.` 开头或带预发布后缀时，已有预发布用户会收到更新。
3. 确认工作区干净，分支已推送。默认由 Mac 发起双端构建，也可在两端单独打包或由 Windows 连接 Mac 签名。三种方式都需要相同的版本、锁文件与提交。

每次 GitHub Release 只上传以下 6 个附件。GitHub 自动提供的两个源码压缩包不计入。

| 平台 | 手动安装 | 应用内更新 |
| --- | --- | --- |
| [macOS](../scripts/release/buildMacRelease.sh) | `LyricsAdapter-<版本>-mac-arm64.dmg` | `LyricsAdapter-<版本>-mac-arm64.zip` |
| [Windows](../scripts/release/buildWindowsRelease.ps1) | `LyricsAdapter-win-x64-Setup.exe` | `releases.win.json`、`LyricsAdapter.Desktop-<版本>-full.nupkg`、`LyricsAdapter.Desktop-<版本>-delta.nupkg` |

- Mac 的 `mac-release.json` 留在签名批次内，`appcast.xml` 只合并到 `sparkle-feed` 分支。Sparkle 下载签名 ZIP。Windows 按通道选择已发布且有 SHA-256 的完整包生成差分。首个正式版若没有历史正式版完整包，可用最近的 0.x 完整包作基准。缺少可用基准或差分包时停止发包，客户端仍可回退到完整包。
- **保留 [v0.8.2](https://github.com/xwsjjctz/LyricsAdapter/releases/tag/v0.8.2) 和全部历史附件。** Mac 用户如需[迁移账户和插件](../swiftui/README.md#从-electron-导入账户和插件)，请先在 0.8.2 完成导入。后续版本只保留本地曲库导入，构建和运行均不下载迁移助手或恢复版，也不打包 ShipIt。旧版 Windows 用户可用 [0.8.2 过渡安装器](../winui3/README.md#electron-自动切换)迁移。新版本不再为 Electron 提供自动升级。

本地 Windows 产物默认未签名。托管验证的可选证书配置见 [WinUI 发布说明](../winui3/README.md#发布到-github)。下载摘要用于核对传输内容，系统仍会检查发布者和签名。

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

运行 `node scripts/release/checkMacRelease.cjs` 检查签名身份和公证配置。预检只检查公证历史能否访问，不输出历史内容。
`APPLE_KEYCHAIN_PROFILE` 默认为 `LyricsAdapter`，如需自定义钥匙串可设置 `APPLE_KEYCHAIN`。
`SPARKLE_KEYCHAIN_ACCOUNT` 默认为 `com.lyricsadapter.app.sparkle.xwsjjctz`。
本机使用 Sparkle 的 `sign_update` 直接签名，私钥留在钥匙串。仓库中
[`macReleaseManifest.cjs`](../scripts/release/macReleaseManifest.cjs) 固定了正式签名包使用的公钥。
公钥不匹配时请检查钥匙串账户，避免重新生成密钥导致现有客户端无法升级。

## 构建与发布边界

默认在 Apple Silicon Mac 上启动打包并统一发布。Windows 使用 [Verify Windows](../.github/workflows/verify-windows.yml) 构建，Mac 本机签名、公证并校验两端产物。[PR 检查](../.github/workflows/pr-check.yml) 在两端各运行一次 `npm run check`。macOS 通过 SwiftPM 构建应用并测试。Windows 使用 PowerShell、.NET 10、Windows SDK 和 uv 构建精简 WinUI 3 应用，再用 `--preview` 验证账户、曲库、歌词时序、迁移与恢复。发布时构建完整的原生安装包和更新包。

### 推荐方式，在 Mac 上启动双端构建

1. 同步已推送的 `master`，确认工作区干净并使用 `.nvmrc` 指定的 Node，运行 `npm ci`。准备上文的 Apple 和 Sparkle 钥匙串配置、可用的 `uv python find --offline '>=3.9'` 和已登录的 GitHub CLI。账号需要触发和读取 Actions 的权限，发布时还需要仓库写权限。验证构建也可使用 `dev`，合并后须按新提交重建。
2. 在 Mac 运行 **`npm run release:build`**。它会触发 Windows 工作流，同时在 Mac 本地构建签名包。整个过程保持登录和钥匙串可用。无需 Windows 电脑或 SSH，Apple 和 Sparkle 私钥仅在 Mac 上使用。GitHub Actions 仅上传构建产物，不会创建 Release。
3. Mac 只接受同一仓库、分支、提交的指定工作流成功运行生成的 `release-desktop`。它核对 ZIP 的大小及 GitHub SHA-256，按白名单解包，校验 Velopack 和 Mac 签名清单后写入 `release/local-<完整提交号>/`。本机保留 `windows-actions.json` 记录来源，`verified.json` 记录待发布文件摘要。两份记录均不公开。
4. 如下载或签名中断，可用 **`npm run release:build -- <运行编号>`** 接续同一次 Windows 构建。编号见日志或 Actions 运行页 URL 末尾。已取消、失败或产物过期的运行不可复用，重新执行不带编号的命令即可新建运行。已有同一提交的签名包或已验证批次会复核后复用。
5. 取得发布授权并完成[发布前检查](../AGENTS.md#verification)后，在 Mac 运行 **`npm run release:publish`**。它复查文件，创建或续传草稿，核对附件后统一公开并更新 Sparkle。若仅更新源失败，保留原文件并用 `npm run release:feed` 重试。

### 备用方式，双端本地打包，在 Mac 发布

无需 SSH 服务。两台机器都先同步要发布的 `master`，确认 `git rev-parse HEAD` 一致、工作区干净、Node 版本与 `.nvmrc` 一致，并运行 `npm ci`。合并产生新提交时，不能复用合并前 `dev` 的包。Windows 安装下节列出的构建工具和 GitHub CLI，需能读取历史发布。Mac 需要本机签名环境、uv 可用的 Python 3.9+ 和已登录且有仓库发布权限的 GitHub CLI。

1. Windows 执行 `npm run release:win`。脚本从提交单独导出源码，测试、打包并解包检查。把输出的 `release/LyricsAdapter-v<版本>-win-x64-<完整提交号>.tar.gz` 原样传给 Mac，同时通过可信渠道提供命令打印的 SHA-256。这份内部传输包包含 LZMS 压缩的原生安装器、Velopack 更新包、更新元数据和 `windows-release.json`。不要只传安装器。
2. Mac 可同时运行 `npm run release:mac`，在 `release/mac-<完整提交号>/` 生成 DMG、ZIP、Sparkle 更新源和签名清单。
3. Mac 运行 `npm run release:import -- "/path/to/Windows.tar.gz" <SHA256>`，按文件名白名单解包，核对提交号、依赖锁、版本、摘要、更新元数据和 Mac 签名清单。只导入可信 Windows 构建机提供的文件。Windows 包未签名，传输摘要用于检查文件完整性。通过后生成 `release/local-<完整提交号>/verified.json` 及双端文件。已有批次不会被覆盖。以上三步都不会创建草稿或公开版本。
4. 获得发布授权、完成[发布前检查](../AGENTS.md#verification)后，在 Mac 执行 **`npm run release:publish`**。命令复核同一提交的文件，自动创建或续传草稿、公开两个平台的安装包并更新 Sparkle。传输压缩包和 Windows 内部清单不作为附件发布。如果仅更新源失败，保留原文件，使用 `npm run release:feed` 重试。

### Windows 首次配置

安装 Git、PowerShell 7、[指定版本的 Node](../.nvmrc)、.NET 10 SDK、Visual Studio C++ 构建工具、uv 和 Python 3.9+。安装仓库依赖（`npm ci`），用 `gh auth login` 登录 GitHub。确认 `uv python find --offline '>=3.9'` 可用。

仅在使用 SSH 联动方式时，Windows 还要安装 OpenSSH 客户端并具有发布和推送权限，按以下步骤配置。独立打包可跳过剩余 SSH 配置。

1. 在 PowerShell 生成专用密钥。若路径已存在，先核实用途，不要覆盖。建议设置口令并用 Windows 的 ssh-agent 加载密钥，自动化连接不会提示口令。
   ```powershell
   ssh-keygen -t ed25519 -f "$HOME\.ssh\lyricsadapter_mac"
   ssh-add "$HOME\.ssh\lyricsadapter_mac"
   ```
2. 只将 **`lyricsadapter_mac.pub`** 复制到 Mac 的「下载」目录。私钥留在 Windows。
3. 在 Windows 的 `~/.ssh/config` 添加以下主机，替换地址与登录名。两端通过局域网或私有网络连接，不要将 SSH 直接映射到公网。
   ```sshconfig
   Host lyricsadapter-mac
       HostName mac.local
       User your_mac_username
       IdentityFile ~/.ssh/lyricsadapter_mac
       IdentitiesOnly yes
       HostKeyAlgorithms ssh-ed25519
       ForwardAgent no
   ```
   自定义别名时设置 `$env:LA_MAC_HOST`，值只填 Host 别名。

### Mac 首次配置

1. 如果已装过旧 Runner，先在 `~/.lyricsadapter-signing/runner` 运行 `./svc.sh stop` 和 `./svc.sh uninstall`，再按 [GitHub 的移除指引](https://github.com/xwsjjctz/LyricsAdapter/settings/actions/runners) 注销。仅拉取代码不会卸载系统服务。没有安装过可跳过。
2. 在 Apple Silicon Mac 上准备专用的非管理员签名账户，安装完整 Xcode、Git 和与 `.nvmrc` 一致的 arm64 Node。按[本机钥匙串打包](#本机钥匙串打包)配置 Developer ID Application、公证凭据和已有的 Sparkle 私钥。无需 GitHub 写权限。
3. 在「系统设置 → 通用 → 共享 → 远程登录」仅允许签名账户。在该账户的本机桌面终端进入仓库，不使用 sudo，运行
   ```bash
   git switch dev
   git pull --ff-only
   npm run release:setup-mac -- "$HOME/Downloads/lyricsadapter_mac.pub"
   ```
4. [配置脚本](../scripts/release/macSsh.cjs) 在 `~/.ssh/authorized_keys` 中为这把公钥指定受限命令，安装独立副本到 `~/.lyricsadapter-ssh`，并注册用户级 `~/Library/LaunchAgents/com.lyricsadapter.release.plist`。登录会话收到任务后使用本机钥匙串，SSH 不传递签名密码。保持账户登录、钥匙串可用、Mac 联网且不休眠。首次签名留意 Mac 上的授权提示。
5. 回到 Windows，用 `ssh -o StrictHostKeyChecking=ask -T lyricsadapter-mac la-check` 首次连接。与 Mac 上 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` 显示的指纹核对后再确认。运行 `npm run release:doctor`，预期输出 `LyricsAdapter check ready`。这一步检查 SSH、签名身份和公证配置，Sparkle 实际签名在构建时验证。

专用密钥仅允许预检、按 `dev` 或 `master` 当前完整提交号构建、读取该批次清单及列出的文件。限制可信分支的写入权限，签名前审查代码和依赖。更改 Node 路径、SSH 处理脚本或可选的 `APPLE_KEYCHAIN_PROFILE`、`APPLE_KEYCHAIN`、`SPARKLE_KEYCHAIN_ACCOUNT`、`CSC_NAME` 后，在 Mac 重新运行配置命令。撤销访问时从 authorized_keys 只移除对应的 `lyricsadapter-release` 公钥行，并在 Mac 运行 `launchctl bootout "gui/$(id -u)/com.lyricsadapter.release"`，移走该服务的 plist。

### SSH 联动打包与发布

同步 `package.json` 与 `package-lock.json` 的版本，准备 `.github/release-notes/v<版本>.md`，推送已审查的分支，保持工作区干净。在 Windows 仓库根目录执行对应命令。

| 命令 | 行为 |
| --- | --- |
| `npm run release:doctor` | 检查 Mac 连接和签名环境，不打包。 |
| `npm run release:build` | 双端并行打包，向 Apple 提交公证，通过 SSH 取回文件并验签。仅保存本地产物，不上传 GitHub，不创建草稿或标签。 |
| `npm run release:publish` | **直接公开发布**。有同一提交的已验证产物就复核并复用，否则先打包。创建或续传草稿，核对下载内容和全部摘要后公开，最后更新 Sparkle。仅在明确获准且完成[发布前检查](../AGENTS.md#verification)后执行。 |
| `npm run release:feed` | 只重试已公开版本的 Sparkle 清单更新，要求保留原提交和本地产物。 |

- Windows 保存到 `release/local-<完整提交号>/`，包括 `verified.json`、`desktop/` 和 `signed-mac/`。Mac 保存到 `~/.lyricsadapter-ssh/<完整提交号>/`，日志在 `~/.lyricsadapter-ssh/build.log`。当前 Windows 构建未签名。安装包会解包检查，本地流程不会在日常使用的电脑安装历史版本。手动 [Verify Windows](../.github/workflows/verify-windows.yml) 保留 WinUI 原生迁移测试和安装包校验，不执行旧版安装升级演练。
- SSH 中断可重试原命令。中途失败的临时目录不会作为已验证版本复用。草稿只续传缺失文件，若摘要冲突、上传未完成或草稿缺少签名 ZIP，先人工核对，不要覆盖产物或手动公开。
- GitHub 在公开时创建版本标签，禁止自行推送 `v*`。公开后才把已核验的 `appcast.xml` 合并至 `sparkle-feed`，保留正式与预发布通道。若此步失败，保留本地文件，在同一提交上运行 `npm run release:feed`。


## 首次验收与用户迁移

1. 使用独立测试更新源构建两个递增版本 A、B，保持应用 ID `com.lyricsadapter.app` 和开发者签名身份连续。
   隔离 Sparkle 和 Velopack 测试源，避免触及生产更新源。
2. 浏览器下载 A 的 DMG，安装到“应用程序”。检查正常首次启动、断网启动、菜单栏歌词、元数据读写、插件与登录状态。
3. 向测试源提供 B 的 DMG、ZIP 及对应更新元数据。在 A 内检查更新，确认设置里更新进度的变化、重启安装和 B 的版本号。
4. 确认曲库、播放进度、音量、设置、插件与凭证保留；覆盖断网、下载失败、保存失败与重试。
   手动“重启并安装”会先等待主窗口保存并停止音频；保存失败或超时会取消这次安装请求。
5. 现有未签名用户需手动安装首个签名 DMG，之后才进入应用内升级路径。

0.x 构建继续接收预发布，稳定 1.x 及以后默认只接收正式版，带预发布后缀的构建接收预发布。
**现有 0.x 用户会接收 GitHub 预发布，不能用同一仓库的 Pre-release 标记隔离内部更新测试。**
旧版 Electron 的 `latest*.yml`、blockmap 和 NSIS 过渡安装包仅保留在历史版本。正式升级测试必须使用安装包，开发模式或普通 E2E 不等同于签名升级验收。

官方参考：[Developer ID 证书](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)。
