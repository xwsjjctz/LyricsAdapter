# 开发第一个插件

## 环境和 SDK

使用主项目 `package.json` 指定的 Node 版本，目前为 `>=24.19.0 <25`。在主项目根目录执行：

```bash
npm ci
npm run plugins:check
npm run plugins:package
```

`plugins:check` 检查公共契约、生成 SDK，并在独立 NodeNext 项目中验证包的类型和运行时导入；`plugins:package` 将 [示例目录](../../examples/plugins/lyric-translation/manifest.json) 打包为 `dist-plugins/example-translation.laplugin`。开发启动不依赖这些命令，未安装任何插件也能启动。

1. 启动完整的 `npm run winui:dev` 或 `npm run swift:dev`。在「设置 → 插件」选择本地安装，核对包名与版本后启用。Windows 的 `-Preview` 跳过插件。
2. Windows 选中带有自写测试歌词的歌曲，从设置的「歌词翻译」选择示例提供者和目标语言，点击「翻译当前歌词」，检查行 ID 对齐与恢复原文。示例按行返回文本，无需外部服务。
3. macOS 可验证清单、安装、启用和配置。当前播放器没有发起翻译的界面，端到端音乐功能请使用[音乐源示例与契约](../development/music-plugin-development.md)。

示例是契约演示，没有真实翻译效果。接入翻译服务时，将服务的 HTTPS origin 写入 `permissions.network`（或提供 `format: "endpoint"` 配置让用户填写地址），在 `translate` 中通过 `context.network.fetchText` 调用服务，并将请求的 `signal` 传入。密钥使用 `format: "secret"` 配置或 `context.secrets`，不要放在普通配置字段或普通存储中。可重新获取的译文写入 `context.cache`，注意[两端缓存生命周期](README.md#宿主支持范围)。完整的真实服务示例见 [大语言模型歌词翻译插件](../../examples/plugins/llm-translation/README.md)，打包命令：

```bash
npm run plugins:package -- examples/plugins/llm-translation
```

## 在独立仓库使用

SDK 包已具备可打包结构，目前尚未发布到 npm。先在主项目生成 tarball：

```bash
npm run plugin-sdk:build
npm pack ./packages/plugin-sdk --pack-destination /tmp
```

在插件仓库安装 `/tmp/lyrics-adapter-plugin-sdk-1.4.0.tgz` 作为开发依赖，然后导入公共类型：

```ts
import type { PluginContext, LyricsTranslationProvider } from '@lyrics-adapter/plugin-sdk';

export function activate(context: PluginContext) {
  const provider: LyricsTranslationProvider = {
    async translate({ document, targetLanguage }, { signal }) {
      signal.throwIfAborted();
      return {
        documentId: document.id,
        documentRevision: document.revision,
        targetLanguage,
        lines: document.lines.map(line => ({ lineId: line.id, text: line.text })),
      };
    },
  };
  context.extensions.register('lyrics.translation', 'default', provider);
}
```

公共 SDK 只导出契约和版本常量，不包含 React、Electron 或主应用的服务。清单可以直接复制示例，修改 `id`、名称、版本和扩展声明。把依赖打包成一个自包含的 `index.cjs`，外部 Node 依赖不会随安装器自动安装。SDK 运行时常量如果被使用，也应由打包工具打进插件。

主项目提供通用打包工具，输入目录必须含 `manifest.json`、`index.ts`：

```bash
node /absolute/path/LyricsAdapter/scripts/plugins/packagePlugin.mjs /absolute/path/my-plugin /absolute/path/output
```

打包工具不执行插件代码，也不等于完整兼容性检查；安装器检查清单和校验和，首次调用扩展时检查 `activate` 和提供者注册。建议为插件增加独立类型检查、提供者契约测试和宿主安装测试。

## 包与文件

`.laplugin` 是 UTF-8 JSON：

```json
{
  "manifest": { "manifestVersion": 1, "id": "example-translation", "name": "Example", "version": "1.0.0", "main": "index.cjs", "coreApi": "^1.0.0", "extensionApis": { "lyrics.translation": "^1.0.0" }, "contributes": { "providers": [{ "type": "lyrics.translation", "id": "default", "name": "Example" }] } },
  "code": "exports.activate = context => { /* register declared providers */ };",
  "sha256": "SHA-256 of the exact UTF-8 code string"
}
```

整个包最多 24 MiB，入口最多 20 MiB，清单文件最多 64 KiB；只安装清单和单个入口。入口必须是本地 `.cjs` 文件名，不支持子路径、归档解压、符号链接或安装脚本。

通过本地包安装新版本时，核对 ID、来源、版本和启用状态，重新发起调用。预先保存可信旧包，避免以卸载重装的方式调试仍有个人配置的插件。

官方在线目录见[音乐源插件](../music-source-plugins.md#官方目录-v2)。制作独立更新清单见[插件分发](updates.md)。
