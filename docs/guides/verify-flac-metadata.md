# 验证 FLAC 文件中的标签

播放器显示的标题可能来自索引或文件名。检查导出的文件本身，才能确认元数据已经写入副本。

1. 用可供测试的 FLAC 样本，先记录原件的标题、歌手、专辑、封面和歌词字段。
2. 在原生播放器中编辑歌曲信息，选择一个尚不存在的新文件导出。检查原件与副本各自的路径。
3. 使用已安装的 `metaflac` 或 `ffprobe` 读取副本。将示例文件名换成真实路径，也可在图形化标签编辑器中打开两份文件。

```sh
metaflac --list --block-type=VORBIS_COMMENT "copy.flac"
metaflac --list --block-type=PICTURE "copy.flac"
ffprobe -v quiet -print_format json -show_format -show_streams "copy.flac"
```

逐项核对 `TITLE`、`ARTIST`、`ALBUM`。封面、歌词和其他已有字段应保留，原件应未改变。用新的播放器会话重新载入副本，排除旧索引和封面缓存的影响。下载文件是否带有歌词或封面取决于实际内容，缺少字段时记录来源、格式和导出前后的差异。

相关实现见 [SwiftUI FLAC 编辑](../../swiftui/Sources/LyricsAdapter/FLACTagEdit.swift) 和 [WinUI 元数据](../../winui3/Core/Metadata.cs)。旧版的下载问题见[历史记录](../archive/electron/guides/verify-flac-metadata.md)。
