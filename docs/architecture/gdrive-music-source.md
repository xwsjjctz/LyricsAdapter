# Google Drive 音乐源（BYO OAuth Client + `drive.readonly`）

分支：`feature/gdrive-music-source`。本文件描述已落地的实现边界；POC 阶段的验证记录见
[gdrive-poc.md](gdrive-poc.md)。

## 定位

Google Drive 是**内置云端存储源**，与 WebDAV 并列，共用 `cloud` 槽位（每首曲目的 `source`
区分归属）。它不是音乐源插件：plug-in 契约（`src/shared/musicPlugin.ts`）不承载二进制流，
Drive 的 token 与 Range 代理必须留在主进程。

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
| `ipc:gdrive:listFolders` / `scanFolder` | 目录项 / 音频文件列表 |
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

## 已知限制 / 后续

- 仅 macOS 26+ 的原生设置面板（`NativeSettings`）尚未接入 Drive 面板，web 设置面板覆盖其他平台。
- 未做 Drive `changes` 增量 API：每次同步都重新列举目录（有 IndexedDB 指纹缓存兜底）。
- 移除库内 Drive 曲目只是本地移除，下一次同步会重新加入（与 WebDAV 刷新语义一致）。
- 断开会清除 token 与本地 Drive 缓存，但不会删除 `cloud` 槽内已有的 Drive 行；这些行在重新授权前
  无法播放。
