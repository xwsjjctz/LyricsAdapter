<div align="center">

<img src="assets/app-icon/icon.png" width="96" height="96" alt="LyricsAdapter icon">

# LyricsAdapter

**Browse by cover. Follow every line.**

A desktop music player for macOS and Windows. Play your local collection offline, stream from cloud folders, or bring in playlists through music source plugins.

[Download](https://github.com/xwsjjctz/LyricsAdapter/releases) · [Focus Mode](#lyrics-and-focus-mode) · [Music sources](#online-music-and-playlists) · [Shortcuts](#appearance-and-shortcuts) · [简体中文](README.md)

</div>

![The macOS poster wall with album artwork and a floating playback bar](docs/images/wall.webp)

## Get started

Choose an installer from [GitHub Releases](https://github.com/xwsjjctz/LyricsAdapter/releases). The table describes the current release configuration. Check the release notes for the files available in each version. Screenshots show the native macOS app.

| Platform | Installation | System integration |
| --- | --- | --- |
| macOS 15 or later · Apple Silicon | Open the `.dmg` and drag the app to Applications | SwiftUI and AppKit, menu bar lyrics and playback controls |
| Windows · x64 | Run the `.exe` installer | Electron, taskbar lyrics and hover controls |
| Android · Preview | Visit [LyricsAdapter-Android](https://github.com/xwsjjctz/LyricsAdapter-Android) | Separate project and releases |

Windows SmartScreen may display a warning. Check the download source before proceeding. On macOS, in-app updates depend on how the build was signed and configured. Check **Settings → General** for the update method available in your build.

1. **Import music.** Drop MP3, FLAC or M4A files or a folder into the window. To select files, press `⌘I` on Mac or `Ctrl+I` on Windows. Folder imports include subfolders.
2. **Play a track.** Click a cover or a row in the list. The floating bar lets you skip tracks, seek, adjust volume, and switch between sequential playback, shuffle, and repeat one.
3. **Follow the lyrics.** Press `⌘Enter` or `Ctrl+Enter` to enter Focus Mode. Click a timed line to jump to that part of the song.

Local playback requires no account. When you reopen the app, it restores your last local playback position and starts paused.

M4A supports embedded covers and word timing in enhanced LRC. Native macOS plays AAC and ALAC directly. Electron plays AAC directly and decodes ALAC into a temporary file on demand, so the first play may take a moment. It uses the system decoder on macOS and requires FFmpeg on PATH on Windows and Linux.

<details>
<summary>Moving from Electron to SwiftUI on Mac</summary>

When creating its library, the native app first looks for a previous SwiftUI session. If none exists, it attempts a read-only import of local track references, selected preferences, and playback position from `~/.la/state.sqlite3`. Music files stay where they are.

The native app keeps its own data in `~/Library/Application Support/LyricsAdapterSwiftUI/`. Subsequent library changes stay separate. Check your plugins, music service sign-ins, and cloud authorizations in the native app. See the [macOS guide](native/swiftui/README.md) for details.

</details>

## Lyrics and Focus Mode

In landscape, the cover and track details sit on the left. Lyrics extend to the bottom of the window on the right. Move the pointer to bring back the playback bar. It hides after a few moments of inactivity. The background picks up colors from the current cover.

![Landscape Focus Mode with synchronized lyrics, artwork, and glass playback controls](docs/images/focus.webp)

- **Follow the song.** LRC provides line timing. Word timing in formats such as QRC and YRC lets the player highlight individual words. Scroll ahead to read upcoming lines.
- **Adjust the display.** In the experimental section of Settings, adjust font size, line spacing, background blur, and opacity, or enable the flowing background.
- **Keep lyrics in view.** On macOS, lyrics appear in the menu bar. On Windows, they appear in the taskbar. Hover over them to reveal playback controls.

<details>
<summary>Missing or out-of-sync lyrics?</summary>

Check for embedded lyrics first. If you have an LRC file, give it the same base name as your audio file and put both in the same folder. For example, pair `Coastline.flac` with `Coastline.lrc`. Plain text alone gives the player no precise timing information.

The native macOS app also looks for matching TTML, plain-text QRC, and YRC files. See the [native lyrics guide](native/swiftui/README.md#歌词和数据) for supported formats and lookup order.

The Electron app checks embedded lyrics and matching LRC files first. When automatic matching is enabled, it can look up missing lyrics through enabled music sources and [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db). Matches are saved in the library and leave the audio files untouched. You can turn matching off from the command palette’s **Features** tab.

</details>

## Library and playback

### Switch between the poster wall and list

Press `⌘L` on macOS or `Ctrl+L` on Windows to switch between the poster wall and list view. You can also choose either view under **Features** in the command palette.

The list has a sidebar for libraries and playlists, with columns for title, artist, album, and duration. A blue row marks the current track. If you scroll away, use the locate button to return to it.

![The library sidebar and track list with the current track highlighted](docs/images/list.webp)

You can browse another playlist while the current queue keeps playing. Right-click a local track to edit its details or select multiple songs. **Removing a track from your library leaves the file on disk.** The native macOS editor exports a copy with your changes. The Electron editor writes changes back to the audio file.

### Portrait layout

Narrow the window to move the artist and album under each title. On macOS, **Window → Portrait** switches to a 385 × 800 window. Choose **Landscape** to return to a wide layout. In portrait Focus Mode, the cover moves to the top. Move the pointer near the bottom to reveal playback controls.

| Poster wall | Track list | Focus Mode |
| :---: | :---: | :---: |
| ![Portrait poster wall](docs/images/portrait-wall.webp) | ![Portrait track list](docs/images/portrait-list.webp) | ![Portrait Focus Mode](docs/images/portrait-focus.webp) |

### Command palette

Open the palette with `⌘K` or `Ctrl+K`. Press `Tab` to switch modes, `↑` or `↓` to select a result, and `Enter` to confirm.

| Library | Features |
| :---: | :---: |
| ![Library search and playlists](docs/images/palette.webp) | ![Available commands](docs/images/commands.webp) |
| Find songs, artists, albums, and playlists. Chinese names support pinyin and initials. | Change views, manage playlists, import a folder, or switch themes. |

### Switch libraries and playlists

Hold `⌘` or `Ctrl` and press the backtick key (`` ` ``) repeatedly. Release the modifier to confirm. Hold `Shift` as well to cycle backward, or press `Esc` to cancel.

To simplify the sidebar, open **Command palette → Features → Manage Playlist Visibility**. Click any playlist to toggle between **Shown** and **Hidden**. The panel stays open so you can change several at once. You can restore hidden playlists here at any time. Your playlists on the original service stay intact.

![Playlist visibility controls with an eye icon and status for each entry](docs/images/playlists.webp)

## Online music and playlists

1. In **Settings → Plugins**, install **QQ Music** or **NetEase Cloud Music** from the official catalog, or choose a trusted local `.laplugin` file. Check that the plugin is enabled.
2. Sign in through the plugin using its QR code or the Cookie verification form. Sources with playlist support will list your personal playlists in the library. If one is missing, check your sign-in status and **Manage Playlist Visibility**.
3. Search in the **Library** tab of the command palette. Click a result to play it, use `+` to add it to online history, or right-click to see download options. Access to search, playback, and downloads depends on the service and your account.

![Installed plugins, sign-in options, and enable switches on macOS](docs/images/settings.webp)

<details>
<summary>Downloads, translation, and plugin development</summary>

Depending on the source, downloads may be available at 128 kbps, 320 kbps, or lossless FLAC quality. On native macOS, choose where to save the file when downloading. In Electron, select a download folder in **Settings → General**. Completed downloads join the local library.

Electron supports translation plugins in Focus Mode. Configure a supported service, then click **Translate** to display a translation alongside the lyrics.

Music sources are maintained separately in [LyricsAdapter-Music-Plugins](https://github.com/xwsjjctz/LyricsAdapter-Music-Plugins). See the [plugin API](docs/plugins/README.md) and [music source development guide](docs/music-source-plugins.md).

</details>

## Cloud library

Open the cloud library section of Settings and choose the service that holds your music. Once the scan finishes, open the source by name from the library or command palette. You can configure multiple sources.

| Source | Setup |
| --- | --- |
| 123Pan / WebDAV | Enter the HTTPS directory URL, account, and app password, then connect and scan. A preset URL is available for 123Pan. |
| Google Drive | Enter the OAuth Client ID and, if required, the Client Secret. Save the settings, authorize in the browser, then choose a music folder or enter its ID and scan. |

You can search loaded cloud tracks through the command palette. Streaming requires a network connection.

## Appearance and shortcuts

Switch between light and dark themes from **Features** in the command palette. Use **Settings → General** to select a language or check for updates. The default shortcuts are listed below.

| Action | Shortcut |
| --- | --- |
| Play/pause | `Space` |
| Previous/next track | `⌘ / Ctrl` + `← / →` |
| Back/forward 5 seconds | `← / →` |
| Back/forward 30 seconds | `⌥ / Alt` + `← / →` |
| Volume down/up | `↓ / ↑` |
| Volume down/up 10% | `⌥ / Alt` + `↓ / ↑` |
| Mute/unmute | `M` |
| Change playback mode | `Tab` |
| Enter/exit Focus Mode | `⌘ / Ctrl` + `Enter` |
| Switch library view | `⌘ / Ctrl` + `L` |
| Command palette | `⌘ / Ctrl` + `K` |
| Switch playlist | `⌘ / Ctrl` + `` ` `` |
| Search music | `⌘ / Ctrl` + `F` |
| Import files | `⌘ / Ctrl` + `I` |
| Open Settings | `⌘ / Ctrl` + `,` |

In **Settings → Shortcuts**, click a binding to change it. Press `Esc` to cancel, or `Backspace` or `Delete` to clear it. You can also restore the defaults.

## Development

Run the following commands from the repository root with Node.js 24.19.0 or a later 24.x version. For both native clients, `:dev` builds and launches the app in Debug mode without Vite. After editing code, quit the app and rerun the command. By default, `:build` creates a Release build without launching the app.

### Native macOS

Use macOS 15 or later with Swift 6.1 or later and matching Xcode command line tools.

```sh
npm run swift:dev
npm run swift:build
```

`swift:build` creates `native/swiftui/LyricsAdapter.app` for Apple Silicon. See the [SwiftUI build guide](native/swiftui/README.md).

### Native Windows

Use Windows x64 with the .NET 10 SDK, Windows SDK 10.0.26100.0 (including FXC), uv and MSVC x64 tools. Run `npm ci` before the first launch.

```powershell
npm run winui:dev
npm run winui:build
```

`winui:build` writes files under `native/winui3/bin/x64/Release/` and prints the executable path. With PowerShell 7 installed, run `npm run winui:pack` to create the LZMS-compressed installer and automatic update files in `native/winui3/.artifacts/publish/installer/`.

Use `npm run winui:dev -- -Preview` to preview the UI without saving library or settings changes. See the [WinUI build guide](native/winui3/README.md) for more options.

### Electron

The development app shares `~/.la` with an installed Electron copy. See [debugging and isolated data](docs/DEBUGGING.md) for ways to keep profiles separate.

```sh
npm ci
npm run electron:dev
```

Use `npm run check:electron` to check, test and build the Electron app, or `npm run test:electron` for Vitest alone.

### Native checks and tests

`npm run check` builds and tests the native app for your platform. `npm test` runs only the native suite. macOS runs SwiftUI and Windows runs WinUI 3. PR checks cover both. See the [contributing guide](CONTRIBUTING.md).

## License and credits

The project uses [GPLv3](LICENSE). The app icon uses [CC BY 4.0](assets/app-icon/LICENSE). See the [third-party notices](docs/THIRD_PARTY_NOTICES.md) and [native macOS notices](native/swiftui/NOTICES.md) for component and design credits. Thanks to [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db) and its contributors for word-synced lyrics. See the [privacy policy](PRIVACY.md) for data handling details.
