<div align="center">

<img src="assets/app-icon/icon.png" width="96" height="96" alt="LyricsAdapter 图标">

# LyricsAdapter

**按封面找歌，跟着歌词听。**

一款面向 macOS 和 Windows 的桌面音乐播放器。导入本地收藏即可离线播放，也能接入云端文件夹和在线歌单。

[下载安装](https://github.com/xwsjjctz/LyricsAdapter/releases) · [专注模式](#歌词与专注模式) · [接入音乐源](#在线音乐与歌单) · [快捷键](#外观与快捷键) · [English](README.en.md)

</div>

![macOS 版海报墙，专辑封面随窗口宽度排列，底部悬浮播放栏显示当前曲目](docs/images/wall.webp)

## 开始使用

从 [GitHub Releases](https://github.com/xwsjjctz/LyricsAdapter/releases) 下载对应的安装包。下表按当前仓库的发布配置列出，具体版本以发布页为准。本文截图来自 macOS 原生版。

| 平台 | 安装方式 | 系统集成 |
| --- | --- | --- |
| macOS 15 及以上 · Apple Silicon | 打开 `.dmg`，将应用拖入「应用程序」 | SwiftUI / AppKit，菜单栏歌词和播放控制 |
| Windows · x64 | 运行 `.exe` 安装程序 | Electron，任务栏歌词和悬停控制 |
| Android · 预览版 | 前往 [LyricsAdapter-Android](https://github.com/xwsjjctz/LyricsAdapter-Android) | 独立项目，单独发布 |

Windows 安装包可能触发 SmartScreen 提示，请核对下载来源。macOS 的应用内更新取决于安装包的签名和更新配置，可在「设置 → 通用」查看当前更新方式。

1. **导入音乐**。将 MP3、FLAC、M4A 或整个文件夹拖进窗口。也可以按 Mac 的 `⌘I` 或 Windows 的 `Ctrl+I` 选择文件。导入文件夹时会扫描子目录。
2. **开始播放**。点击封面或列表中的歌曲。底部播放栏可切歌、调节进度和音量，也能切换顺序、随机和单曲循环。
3. **查看歌词**。按 `⌘Enter` 或 `Ctrl+Enter` 进入专注模式。点击有时间标记的歌词，直接跳到那一句。

本地播放无需登录。重新打开应用时，本地曲库会恢复上次的播放位置并保持暂停。

M4A 支持内嵌封面和增强 LRC 逐字歌词。macOS 原生版可直接播放 AAC 和 ALAC。Electron 直接播放 AAC，播放 ALAC 时会在临时目录解码，首次播放可能稍有等待。macOS 使用系统解码器，Windows 和 Linux 需要在 PATH 中提供 FFmpeg。

<details>
<summary>从 Mac 版 Electron 升级到 SwiftUI</summary>

首次创建原生曲库时，应用优先读取已有的 SwiftUI 存档。没有原生存档时，会尝试从 `~/.la/state.sqlite3` 只读导入本地曲目、部分偏好和播放进度。原音乐文件保留在原位置。

原生版使用独立的 `~/Library/Application Support/LyricsAdapterSwiftUI/` 目录。两版后续的曲库变动不会相互同步。插件、平台登录和云端授权请在原生版里重新确认。详见 [macOS 版说明](native/swiftui/README.md)。

</details>

## 歌词与专注模式

横屏时，封面和曲目信息留在左边，右侧歌词延伸到窗口底部。移动鼠标即可唤出播放栏，停止操作后它会自动隐藏。切歌时，背景颜色跟着封面变化。

![专注模式中的专辑封面、同步歌词、动态背景和玻璃播放栏](docs/images/focus.webp)

- **同步滚动**。LRC 适合逐行显示。歌曲带有 QRC、YRC 等逐字时间信息时，歌词会随演唱进度高亮。手动滚动可以提前看后面的词。
- **显示偏好**。在设置的「实验性」分区调节歌词字号、行间距、背景模糊和不透明度，也可以切换动态流光背景。
- **窗口之外**。macOS 在菜单栏显示当前歌词，Windows 在任务栏显示。将鼠标移到歌词上即可控制播放。

<details>
<summary>没有歌词或歌词不同步怎么办？</summary>

先检查音频是否带有内嵌歌词。手头有 LRC 文件时，将它放在音频旁边并保持文件名相同，例如 `沿海公路.flac` 和 `沿海公路.lrc`。只有纯文本时，播放器无法从文件里得知每一句的准确起始时间。

macOS 原生版还会查找同名 TTML、明文 QRC 和 YRC 文件。支持的格式和读取顺序见 [原生版歌词说明](native/swiftui/README.md#歌词和数据)。

Electron 版优先使用内嵌歌词和同名 LRC。开启「自动匹配歌词」后，缺少歌词的本地曲目会尝试从启用的音乐源插件和 [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db) 匹配。匹配结果保存在曲库中，原音频文件保持不变。可在命令面板的「功能」中关闭此选项。

</details>

## 曲库与播放

### 在瀑布流和列表视图之间切换

按 `⌘L`（macOS）或 `Ctrl+L`（Windows）即可在两种视图之间切换。也可以在命令面板的「功能」中选择「切换到列表视图」或「切换到瀑布流」。

列表左侧可以切换曲库和歌单，右侧按标题、艺术家、专辑和时长排列。蓝色行标出当前歌曲。滚动到其他位置后，点击定位按钮就能回到正在播放的曲目。

![横屏列表，左侧为本地曲库和平台歌单，右侧为歌曲及播放时长](docs/images/list.webp)

浏览另一份歌单不会打断当前播放。右键本地曲目可以编辑信息或选择多首歌曲。**从曲库移除会保留磁盘上的原文件**。编辑标签时，macOS 原生版可导出修改后的副本，Electron 版保存时会写回音频文件。

### 竖屏

把窗口拉窄，艺术家和专辑会排到歌名下方。macOS 也可用「窗口 → 竖屏」切换到 385 × 800，再选「横屏」恢复宽窗口。竖屏专注模式将封面移到顶部，鼠标移向底部时显示播放控制。

| 海报墙 | 歌曲列表 | 专注模式 |
| :---: | :---: | :---: |
| ![竖屏海报墙](docs/images/portrait-wall.webp) | ![竖屏歌曲列表](docs/images/portrait-list.webp) | ![竖屏专注模式](docs/images/portrait-focus.webp) |

### 命令面板

按 `⌘K` 或 `Ctrl+K` 打开，按 `Tab` 切换模式，用 `↑` `↓` 选择，`Enter` 确认。

| 音乐库 | 功能 |
| :---: | :---: |
| ![音乐库搜索与歌单入口](docs/images/palette.webp) | ![功能搜索与命令列表](docs/images/commands.webp) |
| 搜索歌名、歌手、专辑和歌单，支持拼音及首字母 | 切换视图、管理歌单、导入文件夹、调整外观 |

### 切换曲库与歌单

按住 `⌘` 或 `Ctrl`，连续按数字 1 左侧的 `` ` `` 键循环选择，松开修饰键确认。同时按住 `Shift` 可反向切换，`Esc` 取消。

要精简侧栏，打开 **命令面板 → 功能 → 管理歌单显示**。点歌单即可在「显示中」和「已隐藏」之间切换，面板保持打开，方便连续调整。隐藏只影响应用中的入口，随时可以在这里恢复，平台上的歌单会保留。

![歌单管理面板，眼睛图标和右侧文字标明每份歌单的显示状态](docs/images/playlists.webp)

## 在线音乐与歌单

1. 在「设置 → 插件」中，从官方插件源安装 **QQ 音乐** 或 **网易云音乐**，也可以选择可信的本地 `.laplugin` 文件。安装后确认插件开关已打开。
2. 在对应插件中扫码登录，或按提示填写并验证 Cookie。登录后，支持歌单的音乐源会在曲库中列出个人歌单。若歌单没有出现，检查登录状态和「管理歌单显示」中的选项。
3. 在命令面板的「音乐库」中输入关键词。点击在线结果试听，点击 `+` 加入在线记录，右键可查看可下载的音质。搜索、播放和下载权限由音乐平台及账号决定。

![macOS 设置中的已安装插件、登录入口和启用开关](docs/images/settings.webp)

<details>
<summary>下载、翻译与插件开发</summary>

下载选项包括标准（128 kbps）、高品质（320 kbps）和无损（FLAC），实际以音源提供的资源为准。macOS 原生版下载时选择保存位置。Electron 版可在「设置 → 通用」指定下载文件夹，并在下载完成后将歌曲加入本地曲库。

Electron 版支持在专注模式中使用歌词翻译插件。配置支持的服务后，点击「翻译」查看对照译文。

音乐源插件在 [LyricsAdapter-Music-Plugins](https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins) 独立维护。开发者可查阅[插件 API](docs/plugins/README.md) 和[音乐源插件开发说明](docs/music-source-plugins.md)。

</details>

## 云端曲库

打开「设置 → 云端曲库」，选择音乐文件所在的服务。连接并扫描后，按服务名从曲库或命令面板进入。可以同时配置多个来源。

| 来源 | 连接步骤 |
| --- | --- |
| 123 网盘 / WebDAV | 填入 HTTPS 目录地址、账号和应用密码，连接并扫描。使用 123 网盘时可直接填入默认地址。 |
| Google Drive | 填写 OAuth Client ID，按需填写 Client Secret，保存后在浏览器授权。选择音乐文件夹或填写文件夹 ID，再扫描曲目。 |

可以在命令面板中搜索已加载的云端曲目。播放云端文件需要网络连接。

## 外观与快捷键

在命令面板的「功能」中选择「黑白切换」来切换深浅外观。在「设置 → 通用」中选择语言或查看更新。下表为默认按键。

| 操作 | 快捷键 |
| --- | --- |
| 播放／暂停 | `Space` |
| 上一首／下一首 | `⌘ / Ctrl` + `← / →` |
| 后退／前进 5 秒 | `← / →` |
| 后退／前进 30 秒 | `⌥ / Alt` + `← / →` |
| 降低／提高音量 | `↓ / ↑` |
| 降低／提高音量 10% | `⌥ / Alt` + `↓ / ↑` |
| 静音／取消静音 | `M` |
| 切换播放模式 | `Tab` |
| 进入／退出专注模式 | `⌘ / Ctrl` + `Enter` |
| 切换曲库视图 | `⌘ / Ctrl` + `L` |
| 命令面板 | `⌘ / Ctrl` + `K` |
| 切换歌单 | `⌘ / Ctrl` + `` ` `` |
| 搜索音乐 | `⌘ / Ctrl` + `F` |
| 导入文件 | `⌘ / Ctrl` + `I` |
| 打开设置 | `⌘ / Ctrl` + `,` |

在「设置 → 快捷键」中点击组合键可以重新绑定。按 `Esc` 取消，按 `Backspace` 或 `Delete` 清除，也可恢复默认设置。

## 开发

使用 Node.js 24.19.0 或更新的 24.x 版本，在仓库根目录运行以下命令。原生客户端的 `:dev` 命令编译并启动 Debug 版，无需 Vite。修改代码后，退出应用并重新运行命令。`:build` 命令默认构建 Release 版，不启动应用。

### macOS 原生版

需要 macOS 15 或以上、Swift 6.1 或以上及对应的 Xcode 命令行工具。

```sh
npm run swift:dev
npm run swift:build
```

`swift:build` 生成适用于 Apple Silicon 的 `native/swiftui/LyricsAdapter.app`。详见 [SwiftUI 构建说明](native/swiftui/README.md)。

### Windows 原生版

需要 Windows x64、.NET 10 SDK、Windows SDK 10.0.26100.0（含 FXC）、uv 和 MSVC x64 工具。首次运行前用 `npm ci` 安装依赖。

```powershell
npm run winui:dev
npm run winui:build
```

`winui:build` 将文件输出到 `native/winui3/bin/x64/Release/` 下，并打印可执行文件路径。安装 PowerShell 7 后运行 `npm run winui:pack`，在 `native/winui3/.artifacts/publish/installer/` 获取 LZMS 压缩的安装器及自动更新文件。

使用 `npm run winui:dev -- -Preview` 可预览界面，不保存曲库和设置。更多参数见 [WinUI 构建说明](native/winui3/README.md)。

### Electron 版

开发版与已安装的 Electron 版共用 `~/.la`，隔离数据的方法见[调试说明](docs/DEBUGGING.md)。

```sh
npm ci
npm run electron:dev
```

用 `npm run check:electron` 检查、测试和构建 Electron 主应用，或用 `npm run test:electron` 单独运行 Vitest。

### 原生检查与测试

`npm run check` 构建并测试当前平台的原生应用，`npm test` 只运行原生测试。macOS 运行 SwiftUI，Windows 运行 WinUI 3。PR 自动覆盖两个平台。另见[贡献指南](CONTRIBUTING.md)。

## 许可与致谢

项目使用 [GPLv3](LICENSE)，应用图标使用 [CC BY 4.0](assets/app-icon/LICENSE)。组件和设计来源见[第三方声明](docs/THIRD_PARTY_NOTICES.md)及 [macOS 原生版声明](native/swiftui/NOTICES.md)。感谢 [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db) 及其贡献者提供逐词歌词。数据处理方式见[隐私政策](PRIVACY.md)。
