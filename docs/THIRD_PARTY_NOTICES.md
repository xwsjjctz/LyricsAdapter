# Third-Party Notices

This file records third-party source and design acknowledgements for
LyricsAdapter. It supplements, and does not replace, the project-wide
[GNU General Public License version 3](../LICENSE).

## Material Symbols

LyricsAdapter bundles a subset of Google's Material Symbols Rounded icon font from the
[`material-symbols` npm package](https://github.com/marella/material-symbols).
LyricsAdapter removes unused glyphs and ligatures with `scripts/native/subsetMaterialSymbols.py`.
The font and package are distributed under the Apache License, Version 2.0.

The complete upstream license is preserved in
[`assets/player/licenses/material-symbols-LICENSE.txt`](../assets/player/licenses/material-symbols-LICENSE.txt)
and ships with WinUI 3 at `Assets/material-symbols-LICENSE.txt` and the
legacy renderer at `dist/licenses/material-symbols-LICENSE.txt`.

## FluentFlyout

The visual proportions and interaction design of LyricsAdapter's Windows
taskbar-adjacent lyrics overlay are adapted from FluentFlyout's taskbar widget.

- Upstream project: [unchihugo/FluentFlyout](https://github.com/unchihugo/FluentFlyout)
- Reviewed upstream branch: `master`
- Reviewed upstream revision:
  [`cc1afce4b89aace919759195f56e8aedee58e4f2`](https://github.com/unchihugo/FluentFlyout/commit/cc1afce4b89aace919759195f56e8aedee58e4f2)
- Upstream source license: [GPL-3.0-or-later](https://github.com/unchihugo/FluentFlyout/blob/cc1afce4b89aace919759195f56e8aedee58e4f2/LICENSE)
- Upstream source notice: `Copyright (c) 2024-2026 The FluentFlyout Authors`
- Additional upstream repository notice: `Copyright (C) 2025 Hugo Li`
- LyricsAdapter modification/adaptation date: 2026-09-01

Relevant upstream source reviewed at that revision:

- [`FluentFlyoutWPF/Controls/TaskbarWidgetControl.xaml`](https://github.com/unchihugo/FluentFlyout/blob/cc1afce4b89aace919759195f56e8aedee58e4f2/FluentFlyoutWPF/Controls/TaskbarWidgetControl.xaml)
- [`FluentFlyoutWPF/Controls/TaskbarWidgetControl.xaml.cs`](https://github.com/unchihugo/FluentFlyout/blob/cc1afce4b89aace919759195f56e8aedee58e4f2/FluentFlyoutWPF/Controls/TaskbarWidgetControl.xaml.cs)

The adapted design details include the compact 40-pixel surface, rounded
corners, inset top highlight, cover-art placement, lyric text hierarchy,
light/dark hover transitions, and compact media controls. LyricsAdapter renders
those ideas with an independently implemented Win32 companion process. No
FluentFlyout binary, branding asset, or source file is included.

LyricsAdapter also follows the same general class of taskbar-hosting mechanisms
demonstrated by FluentFlyout: parenting a layered window with the Win32 `SetParent`
API and applying a window region for the hosted surface. The window lifecycle,
IPC protocol, placement logic, karaoke rendering, theme handling, and controls
were independently implemented for this repository.

The acknowledgement applies principally to these LyricsAdapter implementation
targets and their later revisions:

- `legacy/electron/electron/services/system-lyrics/windowsTaskbarLyricsService.ts`
- `legacy/electron/electron/services/system-lyrics/systemLyricsCoordinator.ts`
- `legacy/electron/electron/native/windowsTaskbarHost.ts`
- `winui3/Playback/TaskbarLyrics.cs`
- `winui3/windows-taskbar-host/`

Both WinUI 3 and the legacy Electron client coordinate playback with the
same Win32 taskbar host over a private newline-delimited JSON stdio channel. It does not use FluentFlyout
binaries or branding. FluentFlyout is licensed under GPL-3.0-or-later, and
LyricsAdapter is distributed under GPL version 3; the adapted design and
mechanism references are therefore kept under compatible GPL terms. Existing
upstream copyright and license notices must be preserved in copied or derived
source.

No FluentFlyout name, logo, screenshots, icons, or other branding assets are
incorporated into LyricsAdapter by this acknowledgement.

## AMLL TTML DB

When a local song has no lyrics, the legacy Electron client can look them up in
[AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db), a community
collection of word-by-word lyrics. The collection's own contributions are
shared under CC0 1.0; data that originates elsewhere keeps its provider's
terms. No lyrics from it are bundled with the app: the index and the lyric
files of matched songs are downloaded at run time.

## Corresponding Source

The complete preferred form for modifying LyricsAdapter is maintained in the
[LyricsAdapter source repository](https://github.com/xwsjjctz/LyricsAdapter),
including the native clients, legacy Electron service, stdio bridge, and C++ Win32 and fallback WPF host sources. For
a distributed binary, use the source revision or source
archive associated with that release. If the matching source cannot be located,
open an issue in the source repository.

This notice does not replace any license or attribution files required by
third-party libraries that are separately packaged with LyricsAdapter.
