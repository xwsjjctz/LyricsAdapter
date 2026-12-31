# 常见开发任务

## 修改快捷键或命令

1. 确认动作属于音乐库还是功能命令。搜索集中在命令面板，列表和海报墙都应能从同一入口操作。
2. 对照 [macOS 快捷键](../../swiftui/Sources/LyricsAdapter/Shortcuts.swift)、[Windows 快捷键](../../winui3/Shortcuts.cs) 和两端命令面板，核对默认值、重绑定、取消、冲突、设置描述及中英文提示。
3. 分别在输入框、曲库和专注模式触发。输入文字时不能意外播放或跳转。用 Tab 切换音乐库和功能，Esc 逐级返回。若改动了持久化键，先检查旧设置能否正常读取。

## 曲库和云端

- 建立两个来源和同名曲目。在 A 播放后浏览 B，切换布局、搜索、隐藏歌单并切下一首。仍应按 A 的队列前进。在 B 主动选曲后，再确认播放和定位目标同步切换。
- 本地移除测试使用音频副本，检查磁盘文件仍在。标签导出检查[真实文件](../guides/verify-flac-metadata.md)，重启确认曲序、选曲和暂停位置。
- WebDAV 和 Google Drive 各自保存连接，按服务与账户隔离文件标识。[Google Drive 接入说明](../architecture/gdrive-music-source.md)列出了各自申请的权限和回调路径。检查分页、重复文件名、断网、取消、跳播和账户切换。旧 Picker 实验只记录历史授权边界。
- 日志、截图和提交中去掉 Cookie、OAuth 密钥、完整媒体地址、私人路径与歌词。用自写测试文本复现时序问题。

## 界面与性能

按[渲染路径](../architecture/rendering.md)分别核对横屏、窄窗和跨屏幕缩放。用同一批封面和播放位置对照，记录设备、系统、缩放比例、窗口大小与当前渲染路径。

| 场景 | 观察点 |
| --- | --- |
| 空库、1–4 首、5 首和跨多排 | 无重叠、无越界，末尾能滚动到播放条上方 |
| 换歌、暂停、悬停、多选 | 当前曲目局部展开，右上角不显示序号或播放条。无歌词、长标题和缺封面时仍可辨认 |
| 本地和网络播放 | 用音量变化明显的片段检查选中框光晕。暂停、静音和减少动态效果时只留细框，跳播和换歌不沿用之前的亮度 |
| 快速往返列表、拖动窗口、横竖切换 | 封面和行缩略图对应同一首歌，动画结束后点击命中准确 |
| 专注模式与菜单栏或任务栏 | 暂停时进度冻结，跳播及时校准，中英混排、换行与逐字时间正确 |
| 减少动态效果、降低透明度、键盘操作 | 保留定位与可读性，图标控件有辅助功能名称 |

性能问题先区分图片解码、布局、合成与音频准备。比较静止、快速滚动、切换、歌词播放和最小化后的 CPU、内存与帧耗时。Windows 可用[隔离测量脚本](../../winui3/README.md#复现渲染对照)，macOS 可用 Instruments 对照 SwiftUI 和 Metal 路径。区分绘制回调次数与实际显示帧率。历史网页内存记录仅适用于当时的客户端。

## 图标与背景资源

- WinUI 3 在 [Symbols.cs](../../winui3/Rendering/Symbols.cs) 中声明图标码点。`npm run assets:icons` 使用 uv 和 npm 依赖，汇总原生码点与旧客户端仍使用的连字，更新共享 [Material Symbols 字体](../../assets/material-symbols-rounded.woff2)。`npm run assets:icons -- --check` 可核对当前子集。[WinUI 字体准备脚本](../../winui3/Fonts/prepare.py) 将子集转换到 `obj/Fonts/`，开发构建无需重建共享字体。
- `npm run assets:wall-background` 使用 [Playwright 脚本](../../scripts/native/generateWallBackground.mjs) 生成模糊背景，需要可用的 Chromium。可通过 `PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH` 指定浏览器。核对 [共享资源](../../assets/player/) 与 [SwiftUI Covers](../../swiftui/Sources/LyricsAdapter/Covers/) 中的背景文件，WinUI 工程从后者取图。
- 修改共享资源时保留来源与[许可](../THIRD_PARTY_NOTICES.md)，检查应用包和 macOS 对应源码中都包含需要的文件。

## 插件和兼容工具

变更插件时检查[支持矩阵](../plugins/README.md)和[示例包](../plugins/getting-started.md)。修改打包路径时同时核对任务栏宿主、插件 guest、字体许可、旧版过渡安装、Mac 恢复版以及对应源码归档。检查边界见[本机验证](../DEBUGGING.md#验证范围)和[发布流程](../release.md)。
