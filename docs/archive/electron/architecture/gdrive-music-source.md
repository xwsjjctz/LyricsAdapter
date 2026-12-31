> 历史资料 · Electron 客户端。保留当时的行为、路径与设想，当前开发请查阅[原生双端文档](../../../README.md)。

# Google Drive 音乐源（BYO OAuth Client + `drive.readonly`）

分支：`feature/gdrive-music-source`。本文件描述已落地的实现边界；POC 阶段的验证记录见
[gdrive-poc.md](gdrive-poc.md)。

## 定位

Google Drive 是**内置云端存储源**，与 WebDAV 并列，共用 `cloud` 槽位（每首曲目的 `source`
区分归属）。它不是音乐源插件：plug-in 契约（`src/shared/musicPlugin.ts`）不承载二进制流，
Drive 的 token 与 Range 代理必须留在主进程。

设置页只把 WebDAV 叫作 **123Pan**（面向用户的品牌名），底层契约不变：`source: 'webdav'`、
`webdav-config`、`webdav-` 封面 id 与 IPC 通道名一律保持原样，老用户数据无损。

## 设置页的云端面板

- 云端区块顶部是一个**云源下拉**（`CloudSourceSelect`），列出 `123Pan` 与 `Google Drive`，
  下方只渲染当前选中源的配置面板；默认跟随唯一已配置的源，否则 123Pan，
  由云端引导跳转（`openSettings('cloud', 'gdrive' | 'webdav')`）时切到对应源。
- 已保存且未标记不可达的源在选项右侧与触发器内显示绿色勾选图标
  （web：Material `check_circle`；macOS 原生：SF Symbol `checkmark.circle.fill` + `systemGreenColor`）。
- macOS 26+ 原生设置面板（`NativeSettings`）与 web 面板共用同一份 React 状态：
  `nativeSettingsModel.cloudBlocks` 用原生 `NSPopUpButton` 做同一个云源下拉，
  切换后展示 123Pan 表单或 Drive 面板（Client ID/Secret、授权/断开、账号、目录浏览、立即同步），
  所有动作都经既有 `ipc:gdrive:*` 通道，token/secret 不进渲染进程。
- 设置页不保留介绍性段落与图文引导：只留控件标题、`placeholder`、按钮文案与实时状态
  （账号邮箱、同步进度、错误、版本号）。

## 分层

```
renderer                                main
────────                                ────
useGoogleDriveSync (组合根)              ipc:gdrive:*  ──► gdriveAuth / gdriveClient
gdriveSyncService (发现+缓存+增量 diff)                     │
gdriveMetadataReader (1MB Range 解析)                       ├─ OAuth PKCE loopback (127.0.0.1)
services/storage (IndexedDB 缓存)                           ├─ Drive REST v3 (files.list / alt=media)
usePlayback ── gdrive://file/<id> ─────────────────────────► gdriveProtocol (Range 透传)
useLibrarySlots.replaceGDriveCloudTracks (唯一写入者)
```

- **认证**（`electron/services/gdriveAuth.ts`）：OAuth 2.0 PKCE(S256) + loopback 回调，scope
  `drive.readonly openid email`；token 单飞（single-flight）刷新，`invalid_grant` 一类永久失效
  会清空本地 token 并返回 `REAUTH_REQUIRED`；`disconnect` 尽力调用 revoke 并清理本地 token。
- **发现/传输**（`electron/services/gdriveClient.ts`）：文件发现策略
  （`GDriveDiscoveryStrategy`，当前为 `drive.readonly` 递归扫描）与鉴权 Range 传输分层，
  便于以后加 `drive.file` Picker 策略而不动播放与认证。
- **播放**（`electron/protocols/gdriveProtocol.ts`）：`gdrive://file/<fileId>` 只接受
  `[a-zA-Z0-9_-]{1,128}` 的 fileId，转发浏览器 `Range`，透传 `206`/`Content-Range`/
  `Content-Length`/`Accept-Ranges`；`request.signal` 直连上游，切歌即中止。
- **缓存**（`src/services/storage/indexedDBStorage.ts`）：`gdriveMetadata`（按 fileId 存解析结果
  与 `cover://` 封面）+ `gdriveFileListSnapshot`（`size + modifiedTime + md5Checksum + lrcFileId`
  指纹）。指纹未变的曲目零网络秒出，仅新增/变化的文件走 1 MB Range 解析。

## 契约

| 通道 | 返回 |
| --- | --- |
| `ipc:gdrive:getStatus` | `{ configured, hasClientSecret, authorized, accountEmail, clientId, folderId, folderName }` |
| `ipc:gdrive:saveConfig` | 同上（secret 留空保留，`clearClientSecret` 清除） |
| `ipc:gdrive:authorize` / `disconnect` | 同上 |
| `ipc:gdrive:listFolders` | 目录项（`{ folders }`） |
| `ipc:gdrive:scanFolder` | `{ files, truncated, foldersScanned }`；`truncated` 时同步层拒绝应用 |
| `ipc:gdrive:cancelScan` | `{ cancelled }`：中止主进程在途扫描（配置/目录变更、断开、被新同步取代） |
| `ipc:gdrive:getRange` / `getText` | 受限 Range 字节 / 旁车 `.lrc` 文本（≤2 MB，IPC 上限 16 MB） |

受 `src/shared/persistencePolicy.ts` 约束：`gdrive-config` 与 `gdrive-oauth-tokens` 是
`SENSITIVE_SETTING_KEYS` + `MAIN_PROCESS_ONLY_SETTING_KEYS`，经 `safeStorage` 加密落盘，渲染进程
既读不到也写不了（通用 settings IPC 会拒绝），`replaceAll` 会保留它们。

## 安全红线（实现自查）

- `clientSecret`、`accessToken`、`refreshToken`、授权码从不进入渲染进程、IPC 返回值或日志。
  `GDriveStatus.clientId` 是公开的 OAuth client id（非机密），只为回填表单。
- 日志只记录错误码/HTTP 状态，不记录 header、URL 查询串或 token。
- 渲染进程无法直接构造 Drive 请求：范围与 fileId 字符集在 typed schema 中校验。
- 歌词/音频均经主进程 Range 代理，`cover://` 封面沿用 `save-cover-thumbnail`，
  其 id 由 `gdrive-<hash>-<fileId>` 生成，启动清理（`electron/cleanup.ts`）可复算，不会误删。

## 槽位共存规则

- WebDAV 的 `loadCloudTracks` / `mergeCloudTracks` 只改 `source === 'webdav'` 的行；
- `replaceGDriveCloudTracks` 只改 `source === 'gdrive'` 的行，正在播放但已在 Drive 删除的曲目会被
  保留并标记 `available: false`；
- 两侧共用 `lastModified`（毫秒）作为云端排序键。

## 一致性与并发保护

- **扫描完整性**：递归遍历达到 500 目录上限时，`scanFolder` 返回 `truncated: true`，同步层只在
  `truncated === false` 时写入快照/元数据并替换 `cloud` 槽内 Drive 成员；截断结果只用于提示，
  永远不当成“全量基准”，以免把未遍历目录里的曲目当已删除。
- **分页防护**：`listFolders` 与每个目录的文件分页都维护已用 `pageToken` 集合与 100 页上限，
  服务端重复 `nextPageToken` 或超页立即报错中止，不会死循环或重复处理。
- **配额 403**：仅 `rateLimitExceeded` / `userRateLimitExceeded` / `sharingRateLimitExceeded`
  走指数退避；权限类 403（如 `insufficientFilePermissions`）立即失败。
- **认证代次**：`gdriveAuth` 维护单调递增的 `authGeneration` 与在途 refresh 的 `AbortController`；
  `disconnect`、clientId/secret 变更、重新授权都会递增代次并中止 refresh，网络返回后先校验代次与
  当前凭据再 `writeTokens`，绝不把旧账号的 token 写回。
- **OAuth 回调**：loopback 回调先校验 `state`，缺失/不匹配只返回 400 且不结算在等待的授权流程；
  只有 `state` 通过的 `code` 或 `error` 回调才会 resolve/reject。
- **同步代次**：渲染端每次同步都有自增 `syncRunId`，新同步、配置/目录变更、断开都会取消旧扫描并
  丢弃过期返回（含快照写入），避免旧目录结果覆盖新状态。

## 已知限制 / 后续

- 未做 Drive `changes` 增量 API：每次同步都重新列举目录（有 IndexedDB 指纹缓存兜底）。
- 移除库内 Drive 曲目只是本地移除，下一次同步会重新加入（与 WebDAV 刷新语义一致）。
- 断开会清除 token 与本地 Drive 缓存，但不会删除 `cloud` 槽内已有的 Drive 行；这些行在重新授权前
  无法播放。
