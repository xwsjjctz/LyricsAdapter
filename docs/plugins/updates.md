# 插件分发与升级

## 原生应用

SwiftUI 和 WinUI 3 支持官方插件目录和本地 `.laplugin`。检查宿主与清单兼容范围，先保留可信的旧包。安装新版时核对来源、插件 ID、版本、权限和摘要，安装后再次确认启用状态并发起实际请求。Windows 官方目录会过滤已安装项目，替换已安装插件可选择本地包。

下载或校验失败时，检查文件是否完整、清单与入口的哈希是否一致。仅接收可信作者的代码。不要通过修改宿主记录绕过安装检查。卸载可能删除配置或缓存，恢复时先核对[数据目录](../architecture/persistence-current-state.md)。

以下是 SDK 工具支持的分发格式。官方目录请看 [catalog.v2.json](../music-source-plugins.md#官方目录-v2)。原生界面尚未提供任意第三方来源的绑定与自动更新功能。旧客户端的来源绑定和确认步骤可查阅 [Electron 归档](../archive/electron/plugins/updates.md)。

## 可选来源声明

在 `manifest.json` 中可提供 GitHub 来源提示。

```json
{
  "update": {
    "kind": "github",
    "repository": "your-name/your-plugins",
    "channel": "stable"
  }
}
```

或使用自行发布的 HTTPS 清单：

```json
{
  "update": {
    "kind": "manifest",
    "url": "https://example.com/plugins.update.json",
    "channel": "stable"
  }
}
```

`update` 表达初始来源提示。运行时 API、插件版本与分发清单 `schemaVersion` 各自独立。

## 更新清单格式

```json
{
  "schemaVersion": 1,
  "plugins": [
    {
      "id": "example-translation",
      "releases": [
        {
          "version": "1.1.0",
          "url": "https://github.com/your-name/your-plugins/releases/download/v1.1.0/example-translation.laplugin",
          "sha256": "安装包完整字节的64位小写SHA-256",
          "manifest": "替换为该安装包内完整的manifest对象",
          "notes": "本次更新说明"
        }
      ]
    }
  ]
}
```

上面的 `sha256` 和 `manifest` 为解释用占位，实际发布请使用下述工具生成。`manifest.id`、`manifest.version` 必须与对应条目一致。`notes` 是纯文本，最长 16,384 个字符。HTTPS 清单的下载 URL 可以相对清单地址；GitHub 来源的清单和安装包必须属于所绑定仓库的 Releases 路径。凭据和 URL fragment 不允许出现在更新 URL 中。

清单最多 512 KiB、100 个插件，每个插件最多 100 个版本；安装包最多 24 MiB。宿主按 SemVer 排序，仅安装比已安装版本更新的版本，忽略 build metadata 对优先级的影响。稳定频道排除预发布，预发布频道包含稳定版及预发布。新版 API 不兼容时跳过；如果历史中有兼容的更高版本，会提供该版本，否则显示不兼容原因。

建议在最新清单中保留历史版本条目，以便旧宿主获取最后一个兼容版本。不要只提供最新版后就删除仍需支持的旧安装包。

## 生成和发布

在主项目中先构建包，再生成分发清单：

```bash
npm run plugins:package -- examples/plugins/lyric-translation dist-plugins
npm run plugins:feed -- dist-plugins --base-url https://github.com/your-name/your-plugins/releases/download/v1.0.0/ --out dist-plugins/plugins.update.json
```

`plugins:feed` 也接受单个 `.laplugin`，可用 `--notes release-notes.txt` 添加纯文本说明。若输出清单已存在，会保留历史条目并替换相同插件的相同版本。生成器只读取安装包数据，不执行代码。

分发时把 `.laplugin` 和 `plugins.update.json` 放到同一可信 HTTPS 目录或对应 GitHub Release。检查生成的 URL、文件名和完整包摘要。保留历史条目和仍需支持的旧包。若包内容变更，更新版本与摘要后重新生成。第三方来源的用户可以下载可信包，在原生应用内手动安装。
