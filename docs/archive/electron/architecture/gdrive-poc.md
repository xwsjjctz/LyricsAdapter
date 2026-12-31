> 历史资料 · Electron 客户端。保留当时的行为、路径与设想，当前开发请查阅[原生双端文档](../../../README.md)。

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
- 2026-11-29 后续重新授权并扫描时，列举返回 **3 个直接文件、0 个子文件夹**。三项是此前由测试程序上传/创建的 FLAC 与合成 WAV。
- 这次扫描当时只确认了 app-created 文件在 `drive.file` 下可见，尚无普通用户文件对照。后续对照结果见下文。
- harness 输出的“children were returned”是基于非空结果的启发式提示，没有检查条目的创建/Picker 授权来源；此前的绿色提示不能作为“文件夹授予其子项访问权”的证据。
- 合成 WAV 的头部、中段、尾部 Range 探测均返回 `206`，`Content-Range` 与请求区间相符。

### 非应用创建文件对照与外部资料

- **非应用创建文件对照已完成**：用户从 Drive 网页端手动上传 Nevada FLAC 后，重新授权 `drive.file` 并且只在 Picker 中选择根文件夹（没有单独选择该音频）。API 扫描返回 **3 个直接文件、0 个子文件夹**，无错误、未截断、`incompleteSearch=false`；对完整文件名的 `--expect-name` 检查结果为 `visible=false`。用户提供的同目录 Drive 截图同时显示该 Nevada FLAC、三个 Album 子文件夹及其他非应用创建文件都在此文件夹内。文件名、账号和 ID 不写入报告。
- 对照结论：Picker 选中的文件夹可被列举，但其授权**没有覆盖预先存在/用户手动上传的文件与子文件夹**；扫描只返回此前由本应用创建/上传的三项。此前“children were returned”启发式把应用自建文件误判成文件夹子树授权，不能用于判断普通曲库内容。目录级联曲库方案不成立于当前 `drive.file` 测试流程。
- Google 官方将 `drive.file` 描述为仅访问由应用创建、或用户通过 Google Picker/应用文件选择器打开并共享给应用的具体文件；桌面/移动 Picker 允许选文件夹，但官方说明没有承诺该授权自动覆盖文件夹已有子项、后代目录或未来新增项。[官方 scope 说明](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) [桌面/移动 Picker 说明](https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker)
- Google 的 `files.list` 文档说明可用 `'<folderId>' in parents` 查询某文件夹的直接子项；这描述的是目录查询语法，并不代表 `drive.file` 已授权这些子项。[官方搜索文件说明](https://developers.google.com/workspace/drive/api/guides/search-files)
- 类似实现/开发者报告呈现两条路径：一个开源 Drive folder connector 明确选择较宽的 `drive.readonly`，理由是它要读取用户先前放入所选文件夹的内容；Google 官方将此 scope 列为 restricted。另一份 Picker 案例中，开发者报告选文件夹后 `files.list` 返回空，同时回答对级联行为存在相反说法。较早的 2018、2024 讨论也报告过只给文件夹本身授权的情况。这些公开案例是实现者经验，不是 Google 的规范保证，意见也并不完全一致；它们支持先实测权限边界，而不是据此代替实测。[开源 connector 的权限选择](https://github.com/Codenuclei/google-drive-connector) [2025 年 Picker 讨论](https://stackoverflow.com/questions/79702574/selecting-a-folder-in-the-google-picker-with-the-drive-file-scope) [2018 年案例](https://stackoverflow.com/questions/51274573/how-can-i-use-the-drive-file-oauth2-scope-with-a-folder-in-google-drive) [2024 年案例](https://stackoverflow.com/questions/77772682/accessing-contents-of-a-folder-with-drive-file-scope-google-drive-api)
- 直接多选普通用户文件仍可作为另一种产品流程单独验证，但本次文件夹授权对照已经确认：若坚持 `drive.file`，必须让用户在 Picker 中逐个选取/多选具体音频，或另行探索只含必要权限的授权替代方案；不能把选文件夹视为整库授权。Google 官方把 `drive.readonly` 列为 restricted，任何改用更广 scope 的方案都需要重新评估验证与发布要求。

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
