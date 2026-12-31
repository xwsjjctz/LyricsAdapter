# API 参考：核心 1.1.0

公共类型以 [plugin.ts](../../packages/plugin-runtime/shared/plugin.ts) 为准；音乐数据类型见 [onlineMusic.ts](../../packages/plugin-runtime/shared/onlineMusic.ts)。本文描述协议。原生端实际入口与差异请先核对[宿主支持范围](README.md#宿主支持范围)。

## 清单与能力协商

```json
{
  "manifestVersion": 1,
  "id": "example-translation",
  "name": "Example translation",
  "version": "1.0.0",
  "main": "index.cjs",
  "coreApi": "^1.1.0",
  "extensionApis": { "lyrics.translation": "^1.2.0" },
  "optionalExtensionApis": { "future.annotation": "^1.0.0" },
  "permissions": { "network": ["https://translator.example", "http://localhost:11434"], "secrets": "own" },
  "contributes": {
    "providers": [{ "type": "lyrics.translation", "id": "default", "name": "Example", "languages": ["zh", "en"], "timeoutSeconds": 300 }],
    "configuration": {
      "style": { "title": "Style", "type": "string", "default": "plain", "enum": ["plain", "literary"] },
      "endpoint": { "title": "Base URL", "type": "string", "default": "", "format": "endpoint", "description": "Empty uses the official service" },
      "api-key": { "title": "API Key", "type": "string", "default": "", "format": "secret" }
    }
  }
}
```

只使用核心 1.0.0 能力的插件可以继续声明 `^1.0.0`；用到下文标注“核心 1.1”的能力时，声明 `"coreApi": "^1.1.0"`，旧宿主会明确拒绝而不是在运行时缺少接口。

`manifestVersion` 是清单格式版本；`version` 是插件自身版本；`coreApi` 和各 `extensionApis` 是兼容范围，互不等价。

ID、提供者本地 ID、存储/凭据/配置键均匹配 `^[a-z][a-z0-9-]{0,63}$`。提供者全局键为 `<pluginId>:<providerId>`。名称必须非空，插件版本支持 `x.y.z` 和预发布后缀；API 范围仅接受稳定的精确 `x.y.z`、`^x.y.z`、`~x.y.z`，不接受 `*`、比较表达式、范围并集或预发布 API。

宿主在读取包时协商必需 API，不兼容时阻止执行。可选 API 未知或版本不匹配时跳过；其提供者不得注册。声明的每个提供者必须引用必需或可选扩展声明；重复的类型/ID 被拒绝。清单额外字段可以保留供将来增加元数据，但不会自动获得能力；宿主已定义的提供者字段（如翻译提供者的 `languages`、`timeoutSeconds`）按其规则校验。

## 生命周期与注册

入口导出 `activate(context): void | Disposable | Promise<void | Disposable>`，可以导出 `deactivate(): void | Promise<void>`。不会调用旧 `createPlugin` 和新 `activate` 两套入口：由清单格式决定。

发现/安装新格式插件只读取清单；首次请求该插件的任意扩展时，异步激活一次。激活时必须注册所有已协商的声明。首次调用前，提供者列表显示的是清单声明，未保证激活成功。激活失败会清理已经注册的资源，插件页显示错误；停用后重新启用可以重试。

`context.extensions.register(type, id, provider)` 按扩展类型检查提供者并返回幂等 `Disposable`。宿主自动追踪这个注册，因此不必再放入 `subscriptions`。自己的监听器、定时器等清理项可以放入 `context.subscriptions`，或从 `activate` 返回一个清理项。配置监听器也自动追踪。

在停用、替换或重启后，提供者应能重新激活。用 `context.signal` 处理中断，主动释放定时器和订阅。进程可能提前结束，避免依赖 `deactivate` 写入关键数据。

## 核心服务

| 接口 | 行为 |
| --- | --- |
| `pluginId` | 当前插件 ID |
| `apiVersions.coreApi` | 当前宿主实际核心版本 |
| `apiVersions.extensionApis` | **当前插件已协商**的扩展版本，不包含被跳过的可选扩展 |
| `apiVersions.legacyMusicApi` | 兼容旧音乐 API，当前为 `1` |
| `signal` | 插件生命周期信号 |
| `logger.debug/info/warn/error(...args)` | 交给宿主处理，Windows 的适配器会忽略这些消息。避免记录凭据和私人歌词 |
| `storage.get(key)` | 同步读取插件私有 JSON，缺失返回 `undefined` |
| `storage.set(key, value)` / `delete(key)` | 普通数据命名空间；单值 JSON 最多 64 KiB；不是密钥存储 |
| `secrets.get(key)` / `set(key, value)` | 需声明 `permissions.secrets: "own"`，只能通过 SDK 操作自身键；缺失返回空字符串，值最多 64 KiB |
| `configuration.get(key)` | 读取已声明的 string/boolean/number 值；缺失/损坏值回到清单默认值；未知键抛错 |
| `configuration.onDidChange(listener)` | 配置保存后的通知，返回自动追踪的 Disposable |
| `cache.get/set/delete/clear` | **核心 1.1**。异步的插件私有缓存，详见下文 |
| `network.fetchText(url, options?)` | 有界文本请求，详见下文 |

插件通过 SDK 访问自己的私有数据，避免依赖宿主内部的键名或目录。macOS 使用钥匙串，Windows 对当前用户的数据使用 DPAPI。旧音乐源的账户迁移见[存储边界](../architecture/persistence-current-state.md)。

配置声明最多 64 项，类型为 `string`、`boolean` 或 `number`，必须有同类型默认值，可用字符串/数值 `enum` 限定可选项。插件页自动生成控件并保存；不支持 React 控件或任意配置 schema。普通字符串最多 16,384 字符，数值必须有限。

核心 1.1 为配置项增加两个可选字段：

| 字段 | 行为 |
| --- | --- |
| `description` | 显示在控件下方的说明文字，最多 1,024 字符（宿主不使用悬停提示） |
| `format: "secret"` | 仅限 `string`，默认值必须为空字符串，不能带 `enum`，且清单需声明 `permissions.secrets: "own"`。值存入该插件的同名凭据（与 `secrets.set(key)` 同一存储），插件页显示为密码框；宿主读取配置给界面时永远返回空字符串，只告知“已保存”状态。插件用 `configuration.get(key)` 或 `secrets.get(key)` 读取，最长 65,536 字符；保存空字符串即清除 |
| `format: "endpoint"` | 仅限 `string`，不能带 `enum`；值为空或允许的网络 URL（见下文 `fetchText` 的协议规则）。配置的 URL 的 origin 在其保存期间加入该插件的网络白名单，用户填写即视为授权，例如自定义的 OpenAI 兼容服务或本机模型服务 |

API key、token 等凭据使用 `secret` 字段或 `context.secrets`，不要作为普通配置或普通存储。

`network.fetchText` 的 options 是 `{ method?: 'GET' | 'POST', headers?: Record<string,string>, body?: string, signal?: AbortSignal, timeoutMs?: number }`。默认 GET；URL 的 origin 必须属于清单 `permissions.network` 声明的**精确 origin**（可含显式非默认端口），或当前 `endpoint` 配置值的 origin。协议为 HTTPS；核心 1.1 起也允许本机回环地址的 HTTP（`http://localhost`、`http://127.0.0.1`、`http://[::1]`，可带端口），供 Ollama、LM Studio 等本地服务使用。禁止 URL 凭据，不接受通配域名或子域继承。自动重定向被拒绝，避免凭据随重定向发往未声明域名。非 2xx 抛错，错误信息形如 `Plugin network HTTP 401: <响应前 500 字符>`，便于插件记录服务端的错误原因；请求 body 和响应 UTF-8 字节各最多 1,000,000。单次超时默认 20 秒，核心 1.1 可用 `timeoutMs` 设为 1–120,000 毫秒；生命周期和调用 signal 都可取消。返回字符串，JSON 由插件解析，不暴露 Response/流对象。

### 缓存（核心 1.1）

```ts
interface PluginCache {
  get(key: string): Promise<JsonValue | undefined>;
  set(key: string, value: JsonValue): Promise<void>;
  delete(key: string): Promise<void>;
  clear(): Promise<void>;
}
```

`storage` 适合单值不超过 64 KiB 的少量数据。累计性的翻译结果和接口响应使用 `context.cache`，始终处理缓存未命中。

- 使用 `^[a-z0-9][a-z0-9._-]{0,127}$` 格式的键，避免 `..`，单值序列化后最多 1 MiB。插件应自行控制总量。
- SwiftUI 的 JavaScriptCore 使用内存缓存，运行时销毁后需要重新获取内容。
- WinUI 3 的 [PluginManager](../../winui3/Core/Plugins/PluginManager.cs) 为每个插件指定独立的 `Plugins/cache_<id>`。卸载会清除缓存，并移除该插件的保存状态。

## `lyrics.translation@1.3.0`

提供者方法：`translate(request, callContext): Promise<TranslationResult>`。callContext 含 `requestId` 和 `signal: AbortSignal`，每次调用独立；信号由宿主在插件进程内创建，不通过 IPC 传递 AbortSignal 对象。1.2 起 callContext 还含 `timeoutMs`：调用提供者时距宿主放弃这次请求还剩的毫秒数（已扣除激活耗时）。需要多次请求外部服务的插件应据此缩短单次超时，剩余时间不够时直接报错，而不是发出注定会被中止的请求；旧宿主不提供该字段，按 180 秒处理。

1.2 起翻译提供者的清单声明可以带两个可选字段，其他类型的提供者带这两个字段会被拒绝：

```json
{
  "type": "lyrics.translation", "id": "default", "name": "Example",
  "languages": ["zh", "zh-Hant", "en", "ja"],
  "timeoutSeconds": 300
}
```

- `languages` 描述支持的目标语言标签，允许 1–32 项，不区分大小写且不得重复。Windows 翻译界面当前提供简体中文、英语、日语和韩语。
- `timeoutSeconds` 是 20–600 的整数，默认 180。它表示提供者声明的期限。调用方可能更早取消，Windows 对翻译进程通信还设有 190 秒上限。

这两个字段只是元数据，旧宿主会忽略它们，所以声明 `^1.1.0` 的插件也可以写上：新宿主按声明执行，旧宿主仍按 1.1 行为（默认语言列表、180 秒）。只有插件依赖 1.2 行为时才需要声明 `"lyrics.translation": "^1.2.0"`。

```ts
interface TranslationRequest {
  document: {
    id: string;
    revision: string;
    trackId: string;
    sourceLanguage?: string;
    metadata?: { title?: string; artist?: string; album?: string }; // 1.1
    lines: readonly {
      id: string;
      text: string;
      startMs?: number;
      endMs?: number;
      words?: readonly { text: string; startMs: number; endMs: number }[];
    }[];
  };
  targetLanguage: string;
  cacheMode?: 'reload'; // 1.3：跳过缓存，成功后才替换已有译文
}
interface TranslationResult {
  documentId: string;
  documentRevision: string;
  targetLanguage: string;
  lines: readonly { lineId: string; text: string }[];
}
```

时间单位为毫秒。把 Track ID、文档 ID、revision、行 ID 当作不透明标识。Windows 传入曲目标识摘要、行文本和时间，按序列化的行内容计算修订号。可选的 `metadata` 和 `words` 可能缺失。重复文本和相同时间戳也要通过不同的行 ID 区分。

输出必须回显文档 ID、revision、目标语言，只允许输入中出现的 lineId，每个 ID 最多一次。可以返回部分行和空行列表；未返回的行只显示原文。每行文本上限 16,384 字符，最多 5,000 行，解析后的请求/响应 JSON 最多 1,000,000 字符；不接受 NaN/Infinity、重复输入行 ID。结果按 ID 对齐，不能按文本、时间戳或返回数组顺序匹配。宿主显示译文为文本，不执行 HTML。词级时间可保留用于服务理解，但翻译结果当前没有逐词时间。

Windows 当前在用户选择插件、目标语言并确认后调用翻译。返回时仅更新对应的原歌词，用户可恢复原文。处理取消和迟到响应，避免将译文应用到另一首歌曲。

### 单曲重译与清除（1.3）

提供者在清单中声明 `cacheControl: true`，并实现
`clearTranslation(request, callContext): Promise<void>`。这项能力依赖 1.3 行为，应声明
`"lyrics.translation": "^1.3.0"`；宿主在激活时检查清除方法，在提供者信息中返回能力标志。
这两项是可选契约。当前原生界面没有单曲重译与清除菜单。实现时需区分以下语义。

- `cacheMode: "reload"` 跳过缓存，完整生成成功后再替换旧译文。
- `clearTranslation` 按 `document.trackId + targetLanguage` 清除所有风格和提示词变体，取消同一范围内的旧请求，防止迟到响应重新写入。清除不调用模型。

## `music.source@1.0.0`

提供者是 `MusicSourceProvider`，保留旧 `MusicPlugin` 的方法，提供者 ID 和歌单 source 扩展为 string：

```ts
context.extensions.register('music.source', 'default', {
  provider,       // OnlineMusicProvider，provider.id 必须等于插件 ID
  validateCookie,
  invoke,         // 保留旧登录/协议动作兼容
  streamHeaders,
});
```

为了保持已安装 QQ/网易云插件、音频代理和下载行为，此版本沿用 [旧音乐契约](../development/music-plugin-development.md)。必需方法和规范化 DTO 没有改变；新格式只是把构造入口改为能力注册。一个插件目前只能声明一个 `music.source`；使用可选扩展声明时也遵守这个约束。其他翻译提供者可有多个。

提供者只返回规范化数据，播放器负责队列、下载与播放。自定义 ID 的登录交互请在两个原生宿主分别核对。

## 宿主桥接（应用内部）

SwiftUI 经 [PluginService](../../swiftui/Sources/LyricsAdapter/PluginService.swift) 调用内置运行时。Windows 通过 [PluginGuest](../../winui3/Core/Plugins/PluginGuest.cs) 启动子进程，[guest.mjs](../../winui3/Plugins/guest.mjs) 负责清单、配置、调用和结果序列化。插件作者使用公共 SDK，避免依赖内部通信格式。

## 更新管理

清单可选 `update` 元数据，类型为 `PluginUpdateSource`。分发清单 `schemaVersion` 与运行时 API 分别演进。实际升级方式请看[插件分发](updates.md)。
