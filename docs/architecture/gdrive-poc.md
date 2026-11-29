# Google Drive 云端曲库 POC

- 验证日期：2026-11-29
- 范围：Google Picker + `drive.file` 授权边界、Drive 媒体 Range、桌面浏览器播放与 seek
- 测试环境：独立 Google Cloud POC 项目与专用 `LyricsAdapterPOC` 文件夹；OAuth scope 仅为 `https://www.googleapis.com/auth/drive.file`
- 生产代码：未修改。本报告记录的是隔离 harness 与浏览器播放验证，不代表 Electron 集成已经完成。

## 结论

**Drive 文件可以通过 Picker 明确授权后读取；大 FLAC 也能在浏览器播放，并且拖动进度会发出新的 Range 请求。** 这验证了 Drive 媒体读取和 seek 的基本可行性。

**目录级授权结果仍未定。** 对选中文件夹的初次列举返回 0 个子项，但当时没有确认目录是否非空；app 在获得授权后自行上传创建的测试音频可读，这并不能证明已有子项或用户后来添加的文件也可读。因此不能据此断言级联授权支持或不支持。产品设计暂不应依赖目录级联，需用含已知文件的非空 fixture 重测。

## 实测记录

### 文件夹选择与访问范围

- OAuth 使用系统浏览器 loopback 回调与 PKCE，授权 scope 为 `drive.file`。
- Picker 返回 `LyricsAdapterPOC` 文件夹 ID 后，初次列举返回 0 项；当时目录是否非空未确认，因此不能据此判断已有子项是否被授权。
- app 在授权流程中自行上传创建的合成 WAV 文件可以访问；其媒体头部、中段、尾部 Range 探测均返回 `206`，`Content-Range` 与请求区间相符。
- 这证明了“app 创建的文件可读取”和“Picker 选择的文件夹可枚举”是两件事；测试没有证明已有子文件或用户之后手动加入的文件可见。

### 82.4 MB FLAC 播放与 seek

- 用户明确授权将一首本地 FLAC（82,398,764 字节）上传到 `LyricsAdapterPOC` 测试文件夹，用于本次测试。文件名、账号和凭据不记录在报告中。
- 本地 Range 代理播放页成功载入该 Drive 文件，读取到约 403.97 秒时长，并开始播放。
- 播放器启动时记录到 2 次媒体请求；将进度拖到约 204 秒后，请求数增至 9，并出现文件中部约 39–41 MB 的新 Range 偏移请求。播放器随后继续播放，状态显示 `readyState=4`。
- 观察到的结论：**拖动进度会使播放器对代理发起新的带 Range 请求，且请求偏移跳至曲目中部；Drive 文件可经该代理完成实际播放与 seek。**
- 一次额外拖动后，总请求数增至 10；主要判据采用第一次拖动前后 `2 → 9` 的变化。

## 证据范围与限制

- 合成 WAV 的直接 Range 探测明确记录了 `206`、实际字节数和 `Content-Range`。
- FLAC 播放页记录的是浏览器发给本地代理的 Range 请求头与偏移；页面没有逐条展示 Drive 上游响应状态码。因此，本次 FLAC 测试确认了真实播放和 seek 请求路径，但**没有单独留存每个 FLAC 上游响应的 `206` 状态码**。
- 播放验证使用临时 loopback HTTP 代理和桌面浏览器，不是 Electron 自定义协议实现；未验证 Electron 主进程中的 token 刷新、取消/切歌、长时间播放、Android Media3 或 app 集成。
- 82.4 MB 样本足以验证本次播放与 seek 行为，但未达到此前建议的 200 MB 级压力样本；未做配额、限速或并发 seek 压测。
- 测试 FLAC 已上传到专用 POC 文件夹，测试完成时未删除。
- OAuth client secret、授权码、access/refresh token、账号邮箱、Drive 文件 ID 均不应写入仓库或日志。本报告不包含这些值。

## 产品与工程决策建议

1. 在完成非空目录 fixture 验证前，不要承诺 `drive.file` + 文件夹 Picker 可以递归扫描已有曲库。
2. 同步评估 `drive.file` 下的显式多选文件流程，并验证批量数量、后续添加歌曲的体验和重授权行为；这与“目录同步”是不同的产品语义。
3. 播放端保持平台内置：Electron 主进程负责授权头注入与 Range 代理，Android 使用原生 Media3/OkHttp。此次测试只证明浏览器+loopback代理路径可行，不证明两端实现已完成。
4. Provider 作为受信任的内置模块化扩展点评估；不要把 Drive refresh token 或二进制流能力交给现有第三方音乐源插件。

## 后续验证门槛

- 对 `drive.file` 多选音频文件做端到端 Picker→列举/读取验证，确定 UX 可接受的批量上限与增补方式。
- 在实际 Electron 自定义协议中验证 Range 响应头、拖动 seek、请求取消、播放中 token 过期刷新及 token 不进入 renderer/日志。
- 若 Android 近期也要支持，先确认无 Google Play/GMS 依赖的 OAuth 回调和选文件体验，再冻结共享 contract 与 Golden Fixtures。
